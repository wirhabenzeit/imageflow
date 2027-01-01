import Foundation
import Synchronization

/// The sites the user allowed every book made from one version of a library template (ADR 0006): `template-trust.json`, as desktop/template-trust.ts has it. Any change to the files of the template
/// gives it another hash, so a changed one asks again.
public final class LibraryTrust: Sendable {
    public let file: URL
    /// Held from reading the file until it is written, by whoever changes it. Who only reads it needs no turn: the file is always replaced whole.
    private let writing = Mutex(())
    public init(file: URL) { self.file = file }

    private func read() -> [String: [String: Any]] {
        guard let data = try? Data(contentsOf: file), let store = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], store["schema"] as? Int == 1 else { return [:] }
        return (store["templates"] as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: Any] }.filter { $0.key.count == 64 && $0.value["origins"] is [String] }
    }
    private func update(_ change: (inout [String: [String: Any]]) -> Void) throws {
        try writing.withLock { _ in
            var templates = read()
            change(&templates)
            let data = try JSONSerialization.data(withJSONObject: ["schema": 1, "templates": templates] as [String: Any], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
    }

    /// What the user allowed the template with this hash.
    public func allowed(_ hash: String) -> [String] { read()[hash]?["origins"] as? [String] ?? [] }
    /// Whether it may reach all of these. True for a template that declares none.
    public func allows(_ sites: [String], hash: String) -> Bool { sites.isEmpty || Set(sites).isSubset(of: allowed(hash)) }
    /// The sites that a book made from this template may reach without the user being asked again: all that it declares, or nil where they are to be asked. An imported one is not trusted for having
    /// the ID of one of the app's. `isOwn`: its files are those of one that ImageFlow ships or has shipped.
    public func sites(of template: LibraryTemplate, isOwn: Bool) -> [String]? {
        template.isBuiltIn || isOwn || allows(template.network, hash: template.hash) ? template.network : nil
    }
    /// The sites that a picture of this template is drawn with, for one that lacks a picture. nil where none can be drawn, or not yet: without its sites it would lack something.
    public func sitesToDraw(_ template: LibraryTemplate, isOwn: Bool) -> [String]? {
        template.picture == nil && template.unavailable == nil && template.openingSpreads > 0 ? sites(of: template, isOwn: isOwn) : nil
    }
    public func allow(_ sites: [String], hash: String, id: String, version: String) throws {
        try update { $0[hash] = ["origins": Set(sites).sorted(), "id": id, "version": version, "allowedAt": LibraryTime.text(Date())] }
    }
    public func revoke(_ hash: String) throws { try update { $0[hash] = nil } }
}

/// As `Date.toISOString()` writes it.
public enum LibraryTime {
    public static func text(_ date: Date) -> String { date.formatted(.iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true).timeSeparator(.colon)) }
    public static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: .iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true).timeSeparator(.colon))) ?? (try? Date(text, strategy: .iso8601))
    }
}
