import Foundation
import ImageFlowConcurrency

/// A book that is made from nothing but what is given here: New Book.
public struct NewBook: Sendable {
    /// The manifests and texts. `project.json` needs no `bookId`; it gets one.
    public var documents: [String: Data]
    /// What else the folder begins with, by path: the template, and what goes with it for whoever edits that.
    public var files: [String: Data]
    /// The sites that its template declares, if it may reach them without the user being asked, as a template of ImageFlow may; nil for one that is to ask.
    public var trusted: [String]?
    public var templateHash: String?

    public init(documents: [String: Data], files: [String: Data], trusted: [String]? = nil, templateHash: String? = nil) {
        (self.documents, self.files, self.trusted, self.templateHash) = (documents, files, trusted, templateHash)
    }

    /// Made in a hidden folder beside its place, as a copy is, so there is the whole book or none. Throws if something is at `url` already.
    public func write(to url: URL, locations: BookLocations) async throws {
        try await offMain {
            var copy = BookCopy(source: nil, documents: documents)
            copy.fill = { folder in
                for name in BookPath.resourceFolders + [BookPath.texts] { try BookFiles.makeFolder(folder + "/" + name, mode: 0o755) }
                for (path, bytes) in files.sorted(by: { $0.key < $1.key }) {
                    guard path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw BookError.invalidChange("\(path) is no path in a book.") }
                    let file = folder + "/" + path
                    try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    // Not waited for one by one, as the files of a copy are not: there can be hundreds, and the documents are.
                    let opened = try BookFiles.opened(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode: 0o644, "Creating")
                    defer { Darwin.close(opened) }
                    try BookFiles.write(bytes, to: opened, file)
                }
            }
            try copy.write(to: url, allowed: BookAllowances(approvals: trusted.map { TemplateTrust.adding($0, hash: templateHash, to: nil) }), locations)
        }
    }
}
