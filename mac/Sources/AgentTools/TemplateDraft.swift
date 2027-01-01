import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowTemplateCompiler

/// Changed and new files of a template that an agent has put into a folder of the book's `inbox/`, for one check. They are laid out as in `template/` and stand in for its files there,
/// while the book and its template stay as they are.
struct TemplateDraft: Sendable {
    /// As the agent named it, such as `inbox/draft`.
    let folder: String
    /// By their path in the template.
    let files: [String: Data]
    private let replaced: [String], added: [String]
    private static let maximumFiles = 512, maximumSize = 8 << 20

    init(_ path: String, in book: BookSnapshot) throws {
        let folder = book.folder.appendingPathComponent(path, isDirectory: true)
        var info = stat()
        guard let actual = RealPath.of(folder.path), let root = RealPath.of(book.folder.path), stat(actual, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw Self.invalid("There is no folder \(path) in the book folder.")
        }
        guard actual.hasPrefix(root + "/inbox/") else { throw AgentFailure("PATH_NOT_ALLOWED", "The path points outside the book folder it must be in.") }
        try Self.checkSize(of: URL(fileURLWithPath: actual, isDirectory: true), named: path)
        let found: TemplateSnapshot
        do { found = try TemplateSnapshot(folder: URL(fileURLWithPath: actual, isDirectory: true)) } catch { throw Self.invalid("The draft's files could not be read. " + error.localizedDescription) }
        if let link = found.links.keys.min() { throw Self.invalid("\(path)/\(link) is a symbolic link. A template must contain its files.") }
        guard let first = found.paths.min() else { throw Self.invalid("\(path) has no template files.") }
        if found.paths.allSatisfy({ $0.hasPrefix("template/") }) {
            throw Self.invalid("Lay the files out as inside template/: \(path)/\(first.dropFirst("template/".count)) instead of \(path)/\(first).")
        }
        let isReplaced = { (file: String) in book.resources["template/" + file] != nil }
        (self.folder, files) = (path, found.files)
        (replaced, added) = (found.paths.filter(isReplaced).sorted(), found.paths.filter { !isReplaced($0) }.sorted())
    }
    /// Before anything is read: the folder may be a large one by mistake.
    private static func checkSize(of folder: URL, named path: String) throws {
        var count = 0, size = 0
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: .skipsHiddenFiles)
        while let file = files?.nextObject() as? URL {
            if file.lastPathComponent == "node_modules" { files?.skipDescendants() }
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            (count, size) = (count + 1, size + (values.fileSize ?? 0))
            if count > maximumFiles || size > maximumSize { throw invalid("\(path) has more than \(maximumFiles) files or 8 MiB. Put only the files there that are changed or new.") }
        }
    }
    private static func invalid(_ message: String) -> AgentFailure { AgentFailure("INVALID_TEMPLATE_DRAFT", message) }

    var report: CheckBookResult.Draft.Template { .init(folder: folder, replaced: replaced, added: added) }

    // MARK: Findings

    /// A finding in one of these files is there, and not in the file of the book that has the same name.
    func placing(_ findings: [AgentDiagnostic]) -> [AgentDiagnostic] {
        findings.map { finding in
            var finding = finding
            if let path = finding.location?.path { finding.location?.path = place(path) }
            return finding
        }
    }
    func placing(_ fixtures: AgentMap<AgentValue>) -> AgentMap<AgentValue> {
        AgentMap(fixtures.entries.map { entry in
            guard entry.key == "diagnostics", let findings = entry.value.value.list else { return (entry.key.text, entry.value) }
            return (entry.key.text, AgentValue(.list(findings.map { finding in
                guard let fields = finding.record, let path = fields["location"]?.record?["path"]?.text else { return finding }
                return .record(fields.setting(["location", "path"], .text(ExactString(place(path.text)))))
            })))
        })
    }
    private func place(_ path: String) -> String {
        let inTemplate = path.hasPrefix("template/") ? String(path.dropFirst("template/".count)) : ""
        return files[inTemplate] == nil ? path : folder + "/" + inTemplate
    }
}
