import CryptoKit
import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowTemplateCompiler

/// `get_authoring_context`: what an agent has to know before it edits a template (desktop/authoring-service.ts).
struct AuthoringContext: Sendable {
    let asked: GetAuthoringContextArguments, reference: AgentReference

    /// Whether only what ImageFlow ships is asked for, which needs nothing of the book: `isReferenceCall`.
    var isAboutReference: Bool {
        guard asked.includeTemplate != true, asked.includeSource?.isEmpty != false else { return false }
        return asked.docs?.isEmpty == false || (asked.includeExamples.map { $0 != .bool(false) } ?? false)
    }
    func result(root: String) throws -> GetAuthoringContextResult {
        let docs = try reference.docs(asked.docs), examples = try reference.examples(asked.includeExamples)
        return GetAuthoringContextResult(project: asked.project, root: root, guide: try reference.read().guide, examples: examples.filter { $0.source != nil }, docs: docs)
    }

    /// `findings` of the reading, and what could not be read for the answer.
    func result(_ reading: BookReading) throws -> GetAuthoringContextResult {
        var result = try result(root: reading.book.folder.path), findings = reading.findings, sources: [(String, GetAuthoringContextResult.Source)] = []
        let folder = reading.book.folder
        for path in asked.includeSource ?? [] where !sources.contains(where: { $0.0 == path }) {
            try Task.checkCancellation()
            do { sources.append((path, try Self.source(path, of: reading.book))) } catch { findings.append(BookReading.unavailable(path, error)) }
        }
        (result.revision, result.checks, result.templateIdentity, result.sources) = (.value(reading.revision), reading.checks, reading.identity, AgentMap(sources))
        // Who asks for sources has the rest from the first call.
        if asked.includeTemplate == true || asked.includeSource?.isEmpty != false {
            let summary = try reference.read()
            result.template = reading.inspection.declarations.map { AgentMap($0) }
            do { result.templateFiles = try Self.templateFiles(folder) } catch {
                result.templateFiles = []
                findings.append(BookReading.unavailable("template", error))
            }
            (result.topics, result.capabilities, result.examples) = (summary.topics, AgentMap(summary.capabilities), try reference.examples(asked.includeExamples))
        }
        result.diagnostics = findings
        return result
    }

    static func sdk(_ state: AuthoringSDK.State) -> AgentValue {
        var said: [(ExactString, Value)] = [("snapshot", .text(ExactString(state.rawValue)))]
        if state == .stale {
            said.append(("notice", .text("template/.imageflow-sdk is from an earlier ImageFlow version and lacks newer API declarations, so editor tooling may flag code that renders fine. Type checks here use the installed SDK. Call rebuild_dependencies to refresh it.")))
        }
        return AgentValue(.record(Record.of(said)))
    }

    // MARK: Files

    private static let folders = ["template", "texts"]
    /// `contextSource`. A text is the one in the open book, which may not be on disk yet.
    private static func source(_ path: String, of book: BookSnapshot) throws -> GetAuthoringContextResult.Source {
        let bytes: Data
        if let text = book.documents[path], path.hasPrefix("texts/") {
            try checkType(path)
            bytes = text
        } else {
            let file = try contained(path, book.folder), values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            try checkType(file.path)
            guard values.isRegularFile == true else { throw AgentFailure("SOURCE_TYPE_NOT_SUPPORTED", "Context reads require regular source files.") }
            guard values.fileSize ?? 0 <= 512_000 else { throw AgentFailure("SOURCE_TOO_LARGE", "Read this source using your workspace tools; it exceeds 512 KB.") }
            bytes = try Data(contentsOf: file)
        }
        guard bytes.count <= 512_000 else { throw AgentFailure("SOURCE_TOO_LARGE", "Read this source using your workspace tools; it exceeds 512 KB.") }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return .init(text: beginning(String(decoding: bytes, as: UTF8.self)), sha256: digest, truncated: bytes.count > 32_000)
    }
    private static func checkType(_ path: String) throws {
        guard [".ts", ".tsx", ".css", ".json", ".md"].contains(where: path.hasSuffix) else {
            throw AgentFailure("SOURCE_TYPE_NOT_SUPPORTED", "Context reads support TS, TSX, CSS, JSON and Markdown files.")
        }
    }
    /// The first 32,000 UTF-16 units, without half a character at the end.
    private static func beginning(_ text: String) -> String {
        guard text.utf16.count > 32_000 else { return text }
        var units = Array(text.utf16.prefix(32_000))
        if let last = units.last, UTF16.isLeadSurrogate(last) { units.removeLast() }
        return String(decoding: units, as: UTF16.self)
    }
    /// Where the path leads, which has to be in one of the two folders of the book also when it is a link.
    private static func contained(_ path: String, _ book: URL) throws -> URL {
        guard folders.contains(where: { path.hasPrefix($0 + "/") }) else { throw AgentFailure("PATH_NOT_ALLOWED", "Use a relative path inside template/ or texts/.") }
        guard let actual = real(book.appendingPathComponent(path).path), let root = real(book.path) else { throw AgentFailure("SOURCE_NOT_FOUND", "The book has no file \(path).") }
        guard folders.contains(where: { actual.hasPrefix(root + "/" + $0 + "/") }) else { throw AgentFailure("PATH_NOT_ALLOWED", "The path points outside the book folder it must be in.") }
        return URL(fileURLWithPath: actual)
    }
    private static func real(_ path: String) -> String? { RealPath.of(path) }

    /// Folders that nobody edits file by file, listed as one entry each.
    private static let generated = ["template/vendor/", "template/.imageflow-sdk/", "template/fonts/"]
    /// `contextTemplateFiles`
    private static func templateFiles(_ book: URL) throws -> [String] {
        let folder = book.appendingPathComponent("template")
        guard let root = real(folder.path), let parent = real(book.path), root == parent + "/template" else {
            throw AgentFailure("PATH_NOT_ALLOWED", "The template folder points outside its expected location.")
        }
        var files: Set<ExactString> = []
        let all = FileManager.default.enumerator(atPath: root)
        while let name = all?.nextObject() as? String {
            guard all?.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            let path = "template/" + name
            files.insert(ExactString(generated.first { path.hasPrefix($0) } ?? path))
        }
        return Array(files.map(\.text).sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }.prefix(200))
    }
}
