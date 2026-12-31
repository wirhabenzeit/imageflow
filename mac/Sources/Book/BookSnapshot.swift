import Foundation
import ImageFlowBookCore

/// Names a published state of an open book. A new one for every published state, also when Undo returns to bytes that
/// were there before. It is the store's own and says nothing about the content; the lower-case UUID is what the render
/// URLs accept (`/render/<revision>`, NavigationRule and HiddenPageRules).
public struct BookRevision: Hashable, Sendable {
    public let id: String
    /// From a string the page or a command carried back.
    public init(id: String) { self.id = id }
    static func next() -> BookRevision { BookRevision(id: UUID().uuidString.lowercased()) }
}

/// A book at one revision: a value that later edits do not touch.
///
/// `documents` are the files the rules may change, as bytes: `project.json`, `photos.json` and the texts in the book.
/// `resources` are the other files the book is made of, which stay on disk: `template/`, `photos/`, `files/`. Paths are
/// relative to the book, with `/`.
public struct BookSnapshot: Sendable {
    public let revision: BookRevision
    public let folder: URL
    /// The id the book has here (`BookSession.bookID`), which `project.json` may lack until the first edit. nil when the book is
    /// open read-only.
    public let bookID: String?
    public let documents: [String: Data]
    public let resources: [String: FileStamp]
    /// The book that the two manifests are.
    public let held: HeldBook

    /// `held`: books that may be this one. The first with the same manifests is taken, and without one the manifests are read when somebody asks for the book.
    public init(revision: BookRevision, folder: URL, bookID: String? = nil, documents: [String: Data], resources: [String: FileStamp] = [:], held: [HeldBook?] = []) {
        (self.revision, self.folder, self.bookID, self.documents, self.resources) = (revision, folder, bookID, documents, resources)
        let project = documents[BookPath.project] ?? Data(), photos = documents[BookPath.photos] ?? Data()
        self.held = held.lazy.compactMap { $0 }.first { $0.isOf(project: project, photos: photos) } ?? HeldBook(project: project, photos: photos)
    }
    /// The same book with other files.
    public func with(documents: [String: Data], resources: [String: FileStamp]? = nil) -> BookSnapshot {
        BookSnapshot(revision: revision, folder: folder, bookID: bookID, documents: documents, resources: resources ?? self.resources, held: [held])
    }
    /// The book as `change` would leave it, which is a state of no session, under the revision of this one.
    public func applying(_ change: BookChange) -> BookSnapshot {
        BookSnapshot(revision: revision, folder: folder, bookID: bookID, documents: change.edits.applied(to: documents), resources: resources, held: [change.held, held])
    }

    public var project: Data { held.project }
    public var photos: Data { held.photos }
    /// Tells what the book is made of from what another one is: the same for the book that Undo returns to, unlike `revision`. The files in
    /// `resources` count as they were last seen. Of what is outside the folder it says nothing.
    public var contents: String {
        var documents = documents
        // A book without an id gets one with its first save.
        if let bookID { documents[BookPath.project] = BookFormat.with(id: bookID, project) }
        let files = documents.map { "\($0.key)\0\(BookFiles.digest($0.value))" }
            + resources.map { "\($0.key)\0\($0.value.inode) \($0.value.size) \($0.value.modified) \($0.value.changed)" }
        return BookFiles.digest(Data(files.sorted().joined(separator: "\0\0").utf8))
    }
    public func url(of path: String) -> URL { folder.appendingPathComponent(path) }
}

/// A file as last seen, to tell whether it changed. Not its device number, which macOS may change after a restart.
public struct FileStamp: Hashable, Sendable {
    public let inode: UInt64
    public let size: Int64
    public let modified: Int64
    let changed: Int64
}

package enum BookPath {
    package static let project = "project.json"
    package static let photos = "photos.json"
    package static let manifests: Set<String> = [project, photos]
    static let texts = "texts"
    static let resourceFolders = ["template", "photos", "files"]
    /// The limits of desktop/persistence.ts and desktop/revisions.ts: Electron reads nothing larger.
    package static func maximumSize(_ path: String) -> Int { manifests.contains(path) ? 16 << 20 : 5 << 20 }

    /// `ignoredName` in desktop/revisions.ts: what is in a book folder without being part of the book. Besides, `._name`,
    /// in which macOS keeps the attributes of a file on volumes that have none (exFAT, some network shares).
    package static func ignores(_ name: String) -> Bool {
        name.hasPrefix("._") || name == PullSign.name || [".DS_Store", ".imageflow", ".imageflow-sdk", ".git", "node_modules"].contains(name) || name.hasPrefix(stagingPrefix)
            || name.hasSuffix(".tmp") || name.hasSuffix("~") || [".swo", ".swp", ".swx"].contains { name.hasSuffix($0) } || isBeingWritten(name)
    }
    /// `intro.md.sb-f135ea8b-DXAeQl`: what macOS writes beside a file that a program replaces in one step (`Data.write` with `.atomic`), there for a moment only.
    private static func isBeingWritten(_ name: String) -> Bool {
        let end = Array(name.utf8.suffix(19)), isHex = { (one: UInt8) in (48...57).contains(one) || (97...102).contains(one) }
        guard end.count == 19, name.utf8.count > 19, end.starts(with: ".sb-".utf8), end[12] == 45 else { return false }
        return end[4..<12].allSatisfy(isHex) && end[13...].allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }
    }

    /// A file the rules may write: a manifest, or a file under `texts/`.
    package static func isDocument(_ path: String) -> Bool {
        if manifests.contains(path) { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.count > 1 && parts[0] == texts && !path.contains("\0")
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !ignores($0) }
    }

    /// How a volume that ignores case and the composition of accents sees a name.
    static func folded(_ path: String) -> String { path.decomposedStringWithCanonicalMapping.lowercased() }
    /// The folders a path goes through: `texts`, `texts/a`.
    static func folders(of path: String) -> [String] {
        let parts = path.split(separator: "/")
        return (1..<max(parts.count, 1)).map { parts.prefix($0).joined(separator: "/") }
    }

    static let stagingPrefix = ".imageflow-write-"
    /// A short-lived file in the book root, on the volume of the file it becomes. Electron ignores the name, and removes
    /// what a crash left of it when it opens the book, as this store does.
    static func staging() -> String { stagingPrefix + UUID().uuidString.lowercased() + ".tmp" }
    /// For a staging file that may hold what another program wrote: also ignored everywhere, but never removed.
    package static func kept() -> String { stagingPrefix + "kept-" + UUID().uuidString.lowercased() + ".tmp" }
    /// Where the file at `path` is for the instant between its going and its successor's coming, on volumes that cannot exchange the two.
    /// Always the same, so that it is found after a crash, also on another Mac. Never swept.
    /// The path is in it, in Base64, unless that would be too long for a name.
    static func aside(_ path: String) -> String {
        let name = asidePrefix + String(BookFiles.digest(Data(path.utf8)).prefix(32))
        let code = Data(path.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return name + (code.utf8.count <= 180 ? "-" + code : "") + ".tmp"
    }
    private static let asidePrefix = stagingPrefix + "old-"
    static func isAside(_ name: String) -> Bool { name.hasPrefix(asidePrefix) && name.hasSuffix(".tmp") }
    /// Which file has this name while it is aside. Of a name without the path it must be one of `known`. nil when that cannot be told.
    static func path(ofAside name: String, known: [String]) -> String? {
        let parts = name.dropFirst(asidePrefix.count).dropLast(4)
        let code = parts.dropFirst(33).replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+")
        let path = Data(base64Encoded: code).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        // The digest in it says that it is right.
        if isDocument(path) && aside(path) == name { return path }
        return known.first { isDocument($0) && aside($0) == name }
    }
    static func isStaging(_ name: String) -> Bool {
        name.range(of: #"^\.imageflow-write-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.tmp$"#, options: .regularExpression) != nil
    }
}

/// The little the store must know about the manifests: that they are JSON of a book, in a format this app reads, the
/// book's id, and which sources it lists. What else is in them is for the rules (`BookRules.validate`).
package enum BookFormat {
    /// Whether a book says itself where on this Mac its linked files are.
    package static func isLegacy(_ documents: [String: Data]) -> Bool { version(documents).map { $0 <= LegacySchema.newestFormat } ?? false }
    /// `.imageflow/` in a book folder, where releases before 1.0 kept a lock, a journal and the history of saves. nil for a book in the newest format, which no such release opens: whatever is there
    /// then means nothing.
    package static func earlyFolder(in folder: String) -> String? {
        guard let project = try? BookDisk.manifest(BookPath.project, in: folder), let version = version([BookPath.project: project]), version > LegacySchema.newestFormat else { return folder + "/.imageflow" }
        return nil
    }
    package static func version(_ documents: [String: Data]) -> Int? { documents[BookPath.project].flatMap(JSONObject.init)?.integer("schemaVersion") }

    /// Says which format it is.
    @discardableResult
    static func check(_ documents: [String: Data]) throws -> Int {
        for name in [BookPath.project, BookPath.photos] where documents[name] == nil {
            throw BookError.notABook("Missing book file: \(name).")
        }
        let project = try object(documents, BookPath.project)
        // First, so that the message is only the request to update.
        if let version = project.integer("schemaVersion"), version > BookSchema.newestFormat { throw BookError.newerFormat(version) }
        guard let version = project.integer("schemaVersion"), version >= 1, project.string("title") != nil,
              project.object("template") != nil, project.isArray("spreads") else {
            throw BookError.unreadable(file: BookPath.project, reason: "It does not hold a book.")
        }
        guard !project.has("bookId") || id(of: documents[BookPath.project]) != nil else {
            throw BookError.unreadable(file: BookPath.project, reason: "Its book ID is not valid.")
        }
        _ = try object(documents, BookPath.photos)
        return version
    }

    private static func object(_ documents: [String: Data], _ name: String) throws -> JSONObject {
        let bytes = documents[name]!
        if let object = JSONObject(bytes) { return object }
        let array = JSONObject(Data("{\"a\":".utf8) + bytes + Data("}".utf8)) != nil
        throw BookError.unreadable(file: name, reason: array ? "It does not hold a book." : "It contains invalid JSON.")
    }

    /// The `bookId` in a `project.json`, in lower case; nil when it has none, or none that is a UUID.
    package static func id(of project: Data?) -> String? {
        guard let text = project.flatMap(JSONObject.init)?.string("bookId"), text.utf8.count == 36, UUID(uuidString: text) != nil else { return nil }
        return text.lowercased()
    }

    /// `project` with this `bookId`, every other byte as it was. Bytes that hold no object are returned as they are.
    static func with(id: String, _ project: Data) -> Data {
        guard Self.id(of: project) != id, let object = JSONObject(project) else { return project }
        return object.setting("bookId", to: id, after: "title")
    }

    /// The texts the book lists, by their paths.
    static func texts(_ project: Data?) -> [String] {
        guard let texts = project.flatMap(JSONObject.init)?.object("texts") else { return [] }
        return texts.members.compactMap { texts.string($0.key) }
    }

    /// Where the parameter files are that the book lists.
    static func files(_ project: Data?) -> [String] {
        guard let files = project.flatMap(JSONObject.init)?.object("files") else { return [] }
        return files.members.compactMap { files.string($0.key) ?? files.object($0.key)?.string("path") }
    }

    /// The photos and files the book lists.
    static func sources(_ documents: [String: Data]) -> Set<String> {
        let photos = documents[BookPath.photos].flatMap(JSONObject.init)?.members ?? []
        let files = documents[BookPath.project].flatMap(JSONObject.init)?.object("files")?.members ?? []
        return Set(photos.map { "photo:" + $0.key } + files.map { "file:" + $0.key })
    }
}
