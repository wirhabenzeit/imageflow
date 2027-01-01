import CryptoKit
import Foundation
import ImageFlowAgents
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowLibrary
import ImageFlowTemplateCompiler
import Synchronization

/// The tools for the template library (desktop/library-tools.ts): agents list it, read what is in it, and save the template of an open book into it. They answer with results where the Templates
/// window asks the user, and never allow a template its sites. What a call names is looked up among what the library has: no argument becomes a path.
public struct LibraryTools: Sendable {
    private let library: TemplateLibrary, trust: LibraryTrust
    /// Whether these are the files of a template that ImageFlow ships or has shipped.
    private let isOwn: @Sendable (_ hash: String) -> Bool
    public init(_ library: TemplateLibrary, _ trust: LibraryTrust, isOwn: @escaping @Sendable (_ hash: String) -> Bool) { (self.library, self.trust, self.isOwn) = (library, trust, isOwn) }

    // MARK: list_library_templates

    /// Without paths on this Mac and pictures.
    public func list() async -> ListLibraryTemplatesResult { ListLibraryTemplatesResult(templates: await library.templates().map(entry)) }

    private func entry(_ template: LibraryTemplate) -> ListLibraryTemplatesResult.Template {
        let packages = template.packages.map { ListLibraryTemplatesResult.Template.Package(name: $0.name, version: $0.version, license: $0.license) }
        var allowed: ListLibraryTemplatesResult.Template.NetworkTrust?
        if !template.network.isEmpty { allowed = template.isBuiltIn || isOwn(template.hash) ? .builtIn : trust.allows(template.network, hash: template.hash) ? .allowed : nil }
        return ListLibraryTemplatesResult.Template(
            id: template.id, version: template.version, label: template.label, source: template.isBuiltIn ? .builtIn : .imported, hash: template.hash, formats: template.formats, layouts: template.layouts,
            openingSpreads: Double(template.openingSpreads), description: template.description, replacesBuiltIn: template.replacesBuiltIn ? true : nil, importedAt: template.importedAt.map(LibraryTime.text),
            shape: template.shape.flatMap(ListLibraryTemplatesResult.Template.Shape.init), packages: packages.isEmpty ? nil : packages, network: template.network.isEmpty ? nil : template.network,
            networkTrust: allowed, unavailable: template.unavailable)
    }
    private static func version(_ template: LibraryTemplate) -> AgentTemplateVersion {
        AgentTemplateVersion(id: template.id, version: template.version, hash: template.hash, source: template.isBuiltIn ? .builtIn : .imported)
    }

    // MARK: read_library_template

    /// Generated: compared and listed as one.
    private static let generated = ["vendor/", "fonts/"], readable = [".ts", ".tsx", ".css", ".json", ".md", ".js", ".mjs", ".txt", ".svg"]
    /// In UTF-16, as everywhere in the contract.
    private static let longest = 32_000

    /// `book`: the folder of the one that is named in the call.
    public func read(_ asked: ReadLibraryTemplateArguments, book: URL?) async throws -> ReadLibraryTemplateResult {
        let all = await library.templates()
        guard let listed = all.first(where: { $0.id == asked.template }) else {
            throw AgentFailure("TEMPLATE_NOT_FOUND", "The library has no template \(asked.template). Templates: " + all.map(\.id).joined(separator: ", ") + ".")
        }
        if let problem = listed.unavailable { throw AgentFailure("TEMPLATE_UNAVAILABLE", problem) }
        let found: (template: LibraryTemplate, files: [String: Data])
        do {
            guard let now = try await library.files(of: asked.template) else { throw TemplateProblem("This template is no longer in the library.") }
            found = now
        } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        try Task.checkCancellation()
        // Electron takes an empty path for none.
        if let path = asked.path, !path.isEmpty { return try Self.file(path, of: found.template, found.files) }
        let own = try book.map(Self.template)
        return ReadLibraryTemplateResult(template: Self.version(found.template), files: Self.compare(found.files, with: own), changelog: found.files["CHANGELOG.md"] == nil ? nil : "CHANGELOG.md",
                                         more: own == nil ? [:] : ["compared": AgentValue(.text("template/ of the book"))])
    }

    private static func file(_ path: String, of template: LibraryTemplate, _ files: [String: Data]) throws -> ReadLibraryTemplateResult {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else { throw AgentFailure("PATH_NOT_ALLOWED", "Use a path from the file list, relative to the template folder, such as index.tsx.") }
        guard readable.contains("." + (path as NSString).pathExtension.lowercased()) else { throw AgentFailure("SOURCE_TYPE_NOT_SUPPORTED", "Only text files can be read: " + readable.joined(separator: ", ") + ".") }
        guard let bytes = files[path] else { throw AgentFailure("SOURCE_NOT_FOUND", "The template has no file \(path). Call without path for its files.") }
        let text = String(decoding: bytes, as: UTF8.self), isLong = text.utf16.count > longest
        var start = text
        if isLong {
            var end = text.utf16.index(text.utf16.startIndex, offsetBy: longest)
            // Not in the middle of a character.
            if UTF16.isTrailSurrogate(text.utf16[end]) { end = text.utf16.index(before: end) }
            start = String(decoding: Array(text.utf16[..<end]), as: UTF16.self)
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return ReadLibraryTemplateResult(template: version(template), path: path, text: start, truncated: isLong, sha256: digest)
    }

    /// `own`: those of a book, nil for none.
    static func compare(_ library: [String: Data], with own: [String: Data]?) -> [ReadLibraryTemplateResult.File] {
        var listed: [String: (status: ReadLibraryTemplateResult.File.Status?, count: Int)] = [:]
        func add(_ path: String, _ status: ReadLibraryTemplateResult.File.Status?, _ count: Int) {
            let name = generated.first(where: path.hasPrefix) ?? path
            guard let before = listed[name] else { return listed[name] = (status, count) }
            listed[name] = (before.status == status ? status : .changed, before.count + count)
        }
        for (path, bytes) in library {
            guard let own else { add(path, nil, 1); continue }
            add(path, own[path] == nil ? .libraryOnly : own[path] == bytes ? .same : .changed, 1)
        }
        // The number is of the files in the library.
        for path in (own ?? [:]).keys where library[path] == nil { add(path, .bookOnly, 0) }
        return listed.sorted { $0.key.localizedCompare($1.key) == .orderedAscending }.map { path, entry in
            ReadLibraryTemplateResult.File(path: path, files: path.hasSuffix("/") ? Double(entry.count) : nil, status: entry.status)
        }
    }

    /// The files of the template of a book, which are in the book.
    private static func template(of book: URL) throws -> [String: Data] {
        let folder = try folder(of: book), snapshot: TemplateSnapshot
        do { snapshot = try TemplateSnapshot(folder: folder) } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        if let link = snapshot.links.keys.min() { throw AgentFailure("AUTHORING_FAILED", link + " is a symbolic link. Templates must contain their files.") }
        return snapshot.files
    }
    /// `templateFolder` of desktop/document-actions.ts: a link would lead out of the book.
    private static func folder(of book: URL) throws -> URL {
        let folder = book.appendingPathComponent("template", isDirectory: true)
        var info = stat()
        guard lstat(book.path + "/template", &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw AgentFailure("AUTHORING_FAILED", "The template must be a real directory inside the book.") }
        return folder
    }

    // MARK: save_template_to_library

    private struct Conflict {
        let reason: SaveTemplateToLibraryResult.Reason, notice: String
        init(_ reason: SaveTemplateToLibraryResult.Reason, _ current: LibraryTemplate, _ id: String) {
            self.reason = reason
            switch reason {
            case .replacedMeanwhile: notice = "replaceHash does not match the library entry with this ID, which may have changed. Call list_library_templates and decide again."
            case .builtIn: notice = "This ID belongs to a template that ships with ImageFlow. Give the template its own id, or pass replaceHash to hide the built-in template behind this one."
            case _ where current.id != id: notice = "The library has “\(current.id)” in the place of this template: their IDs differ only in upper and lower case. Give the template its own id, or pass replaceHash to replace that entry."
            case .changed where current.unavailable != nil: notice = "The library’s entry with this ID cannot be loaded at the moment, so it may be a later version. Pass replaceHash to replace it."
            case .changed: notice = "The library has other files under this ID and version. Raise version in the template declaration and save again, or pass replaceHash to replace the entry."
            case .older: notice = "The library has a later version of this template. Raise version, or pass replaceHash to replace the later version."
            }
        }
        /// Why the agent has to name the entry that would be replaced; nil for a new ID, and for a newer version of an imported one.
        static func of(_ asked: TemplateImport, _ replaceHash: String?) -> Conflict? {
            guard let current = asked.current else { return nil }
            if let replaceHash { return replaceHash == current.hash ? nil : Conflict(.replacedMeanwhile, current, asked.template.id) }
            if current.isBuiltIn { return Conflict(.builtIn, current, asked.template.id) }
            switch asked.kind {
            case .older: return Conflict(.older, current, asked.template.id)
            case .changed: return Conflict(.changed, current, asked.template.id)
            case .new, .newer, .same: return current.id == asked.template.id ? nil : Conflict(.changed, current, asked.template.id)
            }
        }
    }
    /// What was last asked: the library asks again if it has another version by then.
    private final class Decision: Sendable {
        private let asked = Mutex<(TemplateImport, Conflict?)?>(nil)
        var last: (template: TemplateImport, conflict: Conflict?)? { get { asked.withLock { $0 } } set { asked.withLock { $0 = newValue } } }
    }

    /// As an import of the template by the user: checked, put in place in one step, and what it replaces goes to the Trash.
    public func save(_ asked: SaveTemplateToLibraryArguments, book: URL) async throws -> SaveTemplateToLibraryResult {
        let folder = try Self.folder(of: book), decision = Decision()
        try Task.checkCancellation()
        let result = await library.add(folder) { asking in
            let conflict = Conflict.of(asking, asked.replaceHash)
            decision.last = (asking, conflict)
            return conflict == nil && !Task.isCancelled
        }
        if case .failed(let problem) = result.status {
            let details: AgentMap<AgentValue> = problem.details.isEmpty ? [:] : ["details": AgentValue(.list(problem.details.map { .text(ExactString($0)) }))]
            // One without an ID did not load.
            throw AgentFailure(result.id == nil ? "TEMPLATE_INVALID" : "LIBRARY_SAVE_FAILED", problem.message, details)
        }
        if result.status == .unchanged {
            guard let id = result.id, let current = await library.template(id) else { throw AgentFailure("LIBRARY_SAVE_FAILED", "The template was not saved to the library.") }
            return SaveTemplateToLibraryResult(status: .unchanged, template: Self.saved(current), notice: "The library already has this template with these files.")
        }
        // Once it is saved the agent hears so, also if it no longer waits.
        if result.status == .cancelled { try Task.checkCancellation() }
        guard let last = decision.last else { throw AgentFailure("LIBRARY_SAVE_FAILED", "The template was not saved to the library.") }
        let template = Self.saved(last.template.template), current = last.template.current.map(Self.version)
        if let conflict = last.conflict { return SaveTemplateToLibraryResult(status: .conflict, template: template, reason: conflict.reason, current: current, notice: conflict.notice) }
        guard result.isInLibrary else { throw AgentFailure("LIBRARY_SAVE_FAILED", "The template was not saved to the library.") }
        let asks = last.template.template.network.isEmpty ? nil : "Saving does not allow the sites this template declares: books made from it ask once, until the user allows them in Window → Templates."
        return SaveTemplateToLibraryResult(status: current == nil ? .saved : .replaced, template: template, replaced: current, notice: asks)
    }
    private static func saved(_ template: LibraryTemplate) -> SaveTemplateToLibraryResult.Template { .init(id: template.id, version: template.version, label: template.label, hash: template.hash) }
}
