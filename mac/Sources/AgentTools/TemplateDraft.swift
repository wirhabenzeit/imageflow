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
    private static let limit = TemplateSnapshot.Limit(files: 512, bytes: 8 << 20)

    init(_ path: String, in book: BookSnapshot) throws {
        let folder = book.folder.appendingPathComponent(path, isDirectory: true)
        var info = stat()
        guard let actual = RealPath.of(folder.path), let root = RealPath.of(book.folder.path), stat(actual, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw Self.invalid("There is no folder \(path) in the book folder.")
        }
        guard actual.hasPrefix(root + "/inbox/") else { throw AgentFailure("PATH_NOT_ALLOWED", "The path points outside the book folder it must be in.") }
        let found: TemplateSnapshot
        do { found = try TemplateSnapshot(folder: URL(fileURLWithPath: actual, isDirectory: true), limit: Self.limit) } catch is TemplateSnapshot.TooLarge {
            throw Self.invalid("\(path) has more than 512 files or 8 MiB. Put only the files there that are changed or new.")
        } catch { throw Self.invalid("The draft's files could not be read. " + error.localizedDescription) }
        if let link = found.links.keys.min() { throw Self.invalid("\(path)/\(link) is a symbolic link. A template must contain its files.") }
        guard let first = found.paths.min() else { throw Self.invalid("\(path) has no template files.") }
        if found.paths.allSatisfy({ $0.hasPrefix("template/") }) {
            throw Self.invalid("Lay the files out as inside template/: \(path)/\(first.dropFirst("template/".count)) instead of \(path)/\(first).")
        }
        // What the template's packages are is for `rebuild_dependencies` to say.
        if let file = found.paths.filter({ $0.lowercased().hasPrefix("vendor/") || $0.lowercased() == "vendor" }).min() {
            throw Self.invalid("\(path)/\(file) belongs to the saved bundle of the template's packages, which a draft cannot change. Leave vendor/ out; to change packages, edit template/package.json and call rebuild_dependencies.")
        }
        try Self.checkNames(of: found.paths, in: book.resources.keys.filter { $0.hasPrefix("template/") }.map { String($0.dropFirst("template/".count)) }, path)
        let isReplaced = { (file: String) in book.resources["template/" + file] != nil }
        (self.folder, files) = (path, found.files)
        (replaced, added) = (found.paths.filter(isReplaced).sorted(), found.paths.filter { !isReplaced($0) }.sorted())
    }
    /// A file or folder of the draft whose name differs from one of the template, or of the draft itself, only in upper and lower case, or that is a file in one and a folder in the other.
    /// A Mac's disk takes the two for one and an import finds either, so it would not be certain which of them is drawn.
    private static func checkNames(of draft: [String], in template: [String], _ folder: String) throws {
        var known: [String: (name: String, isFolder: Bool)] = [:]
        for (path, isDraft) in template.map({ ($0, false) }) + draft.sorted().map({ ($0, true) }) {
            let parts = path.split(separator: "/")
            for count in 1...max(parts.count, 1) {
                let name = parts.prefix(count).joined(separator: "/"), isFolder = count < parts.count
                guard let other = known[name.lowercased()] else { known[name.lowercased()] = (name, isFolder); continue }
                guard isDraft, other.name != name || other.isFolder != isFolder else { continue }
                if other.name == name { throw invalid("\(folder)/\(name) is a \(isFolder ? "folder" : "file"), and the template has a \(isFolder ? "file" : "folder") of that name.") }
                throw invalid("\(folder)/\(name) differs from \(other.name) only in upper and lower case. Name it \(other.name), or give it another name.")
            }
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
