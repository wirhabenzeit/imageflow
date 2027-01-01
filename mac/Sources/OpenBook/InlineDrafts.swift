import CryptoKit
import Foundation

/// One backup of the text typed into a field of a sheet.
public struct InlineDraft: Codable, Equatable, Sendable {
    /// The opening of the editor in which it was typed.
    public var session: String
    public var text: String
    /// The text that the field had then.
    public var before: String
    /// Milliseconds since 1970.
    public var at: Double

    public init(session: String, text: String, before: String, at: Double) { (self.session, self.text, self.before, self.at) = (session, text, before, at) }

    /// A text as a notice shows it, quoted and shortened; the whole of it stays in the store or goes to the pasteboard.
    public static func shown(_ text: String, limit: Int = 160) -> String {
        "“" + (text.count > limit ? String(text.prefix(limit)) + "…" : text) + "”"
    }
}

/// The backups of one book, as its file has them: the newest few of each field, by the name the page gives the field (`textField` of src/inline-text.ts). `BookDrafts` decides what goes in.
public struct InlineDraftStore: Equatable, Sendable {
    static let perField = 3
    static let fields = 40
    static let maximumAge: Double = 30 * 24 * 60 * 60 * 1000

    /// Newest first.
    public private(set) var drafts: [String: [InlineDraft]] = [:]

    public init() {}

    /// Anything unreadable is nothing.
    public init(json: Data?, now: Double = Date().timeIntervalSince1970 * 1000) {
        guard let json, let parsed = try? JSONDecoder().decode([String: [LenientDraft]].self, from: json) else { return }
        for (field, list) in parsed {
            let valid = list.compactMap(\.draft).filter { now - $0.at < Self.maximumAge }
            if !valid.isEmpty { drafts[field] = Array(valid.prefix(Self.perField)) }
        }
        prune()
    }

    public var isEmpty: Bool { drafts.isEmpty }

    /// The keys are sorted so the same drafts always give the same file.
    public var json: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(drafts)) ?? Data("{}".utf8)
    }

    /// In place of the one that its session had.
    mutating func put(_ draft: InlineDraft, in field: String) {
        drafts[field] = Array(([draft] + (drafts[field] ?? []).filter { $0.session != draft.session }).prefix(Self.perField))
        prune()
    }
    mutating func remove(from field: String, where isGone: (InlineDraft) -> Bool) {
        drafts[field]?.removeAll(where: isGone)
        if drafts[field]?.isEmpty == true { drafts[field] = nil }
    }

    private mutating func prune() {
        guard drafts.count > Self.fields else { return }
        let newest = drafts.sorted { ($0.value.first?.at ?? 0) > ($1.value.first?.at ?? 0) }.prefix(Self.fields)
        drafts = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
    }

    /// One that cannot be read is dropped, and the others are kept.
    private struct LenientDraft: Decodable {
        let draft: InlineDraft?
        init(from decoder: Decoder) throws { draft = try? InlineDraft(from: decoder) }
    }

    // MARK: A file

    public static func load(from url: URL) -> InlineDraftStore { InlineDraftStore(json: try? Data(contentsOf: url)) }

    /// Written whole and moved into place, readable by the user alone: a reader never sees half a file.
    public func save(to url: URL) throws {
        // The last draft gone: the file goes with it.
        if isEmpty {
            do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
            return
        }
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let temporary = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: json, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        if rename(temporary.path, url.path) != 0 {
            let problem = POSIXError(.init(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: temporary)
            throw problem
        }
    }

    // MARK: Where a book's file is

    /// The folder that holds one file of backups per book, so two running apps never write the same file. A test run (`IMAGEFLOW_TEST_CONTROL`) keeps it under its own work folder, never in
    /// the account's Application Support.
    public static func folder(environment: [String: String], work: URL, support: URL, bundleIdentifier: String?, inPlace: Bool = true) -> URL {
        if let path = environment["IMAGEFLOW_DRAFT_STORE"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        // A temporary copy's backups die with its work folder: they would never be offered again.
        if environment["IMAGEFLOW_TEST_CONTROL"] == "1" || !inPlace { return work.appendingPathComponent("inline-drafts", isDirectory: true) }
        return support.appendingPathComponent(bundleIdentifier ?? "ImageFlow", isDirectory: true).appendingPathComponent("inline-drafts", isDirectory: true)
    }

    /// Removes the files nothing was saved to for as long as a draft is kept.
    public static func removeExpired(in folder: URL, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "json" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, now.timeIntervalSince(modified) * 1000 > maximumAge { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// One book's file. `bookKey` is the book's own (`PageBook.viewKey`), so a renamed or moved book keeps its drafts and another one at its old place never gets them.
    public static func file(in folder: URL, bookKey: String) -> URL {
        let name = SHA256.hash(data: Data(bookKey.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        return folder.appendingPathComponent(String(name) + ".json")
    }
}
