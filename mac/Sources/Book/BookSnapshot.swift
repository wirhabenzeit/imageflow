import Foundation

/// Names a published state of an open book. A new one for every published state, also when Undo returns to bytes that
/// were there before. It is the store's own and says nothing about the content; the lower-case UUID is what the render
/// URLs accept (`/render/<revision>`, NavigationRule and HiddenPageRules).
public struct BookRevision: Hashable, Sendable {
    public let id: String
    /// From a string the page or a command carried back.
    public init(id: String) { self.id = id }
    static func next() -> BookRevision { BookRevision(id: BookFiles.newName()) }
}

/// A book at one revision: a value that later edits do not touch.
///
/// `documents` are the files the rules may change, as bytes: `project.json`, `photos.json` and the texts in the book.
/// `resources` are the other files the book is made of, which stay on disk: `template/`, `photos/`, `files/`. Paths are
/// relative to the book, with `/`.
public struct BookSnapshot: Sendable {
    public let revision: BookRevision
    public let folder: URL
    public let documents: [String: Data]
    public let resources: [String: FileStamp]

    public var project: Data { documents[BookPath.project] ?? Data() }
    public var photos: Data { documents[BookPath.photos] ?? Data() }
    public func url(of path: String) -> URL { folder.appendingPathComponent(path) }
}

enum BookPath {
    static let project = "project.json"
    static let photos = "photos.json"
    static let manifests: Set<String> = [project, photos]
    static let texts = "texts"
    static let resourceFolders = ["template", "photos", "files"]
    /// The limits of desktop/persistence.ts and desktop/revisions.ts: Electron reads nothing larger.
    static func maximumSize(_ path: String) -> Int { manifests.contains(path) ? 16 << 20 : 5 << 20 }

    /// `ignoredName` in desktop/revisions.ts: what is in a book folder without being part of the book. Besides, `._name`,
    /// in which macOS keeps the attributes of a file on volumes that have none (exFAT, some network shares).
    static func ignores(_ name: String) -> Bool {
        name.hasPrefix("._") || [".DS_Store", ".imageflow", ".imageflow-sdk", ".git", "node_modules"].contains(name) || name.hasPrefix(stagingPrefix)
            || name.hasSuffix(".tmp") || name.hasSuffix("~") || [".swo", ".swp", ".swx"].contains { name.hasSuffix($0) }
    }

    /// A file the rules may write: a manifest, or a file under `texts/`.
    static func isDocument(_ path: String) -> Bool {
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
    static func staging() -> String { stagingPrefix + BookFiles.newName() + ".tmp" }
    /// For a staging file that may hold what another program wrote: also ignored everywhere, but never removed.
    static func kept() -> String { stagingPrefix + "kept-" + BookFiles.newName() + ".tmp" }
    static func isStaging(_ name: String) -> Bool {
        name.range(of: #"^\.imageflow-write-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.tmp$"#, options: .regularExpression) != nil
    }
}

/// The little the store must know about the manifests: that they are JSON of a book, in a format this app reads, the
/// book's id, and which sources it lists. What else is in them is for the rules (`BookRules.validate`).
enum BookFormat {
    /// `bookFormatVersion` in src/project.ts.
    static let newest = 7

    static func check(_ documents: [String: Data]) throws {
        for name in [BookPath.project, BookPath.photos] where documents[name] == nil {
            throw BookError.notABook("Missing book file: \(name).")
        }
        let project = try object(documents, BookPath.project)
        // First, so that the message is only the request to update.
        if let version = project.integer("schemaVersion"), version > newest { throw BookError.newerFormat(version) }
        guard let version = project.integer("schemaVersion"), version >= 1, project.string("title") != nil,
              project.object("template") != nil, project.isArray("spreads") else {
            throw BookError.unreadable(file: BookPath.project, reason: "It does not hold a book.")
        }
        guard !project.has("bookId") || id(of: documents[BookPath.project]) != nil else {
            throw BookError.unreadable(file: BookPath.project, reason: "Its book ID is not valid.")
        }
        _ = try object(documents, BookPath.photos)
    }

    private static func object(_ documents: [String: Data], _ name: String) throws -> JSONObject {
        let bytes = documents[name]!
        if let object = JSONObject(bytes) { return object }
        let array = JSONObject(Data("{\"a\":".utf8) + bytes + Data("}".utf8)) != nil
        throw BookError.unreadable(file: name, reason: array ? "It does not hold a book." : "It contains invalid JSON.")
    }

    /// The `bookId` in a `project.json`, in lower case; nil when it has none, or none that is a UUID.
    static func id(of project: Data?) -> String? {
        guard let text = project.flatMap(JSONObject.init)?.string("bookId"), text.utf8.count == 36, UUID(uuidString: text) != nil else { return nil }
        return text.lowercased()
    }

    /// `project` with this `bookId`, every other byte as it was. Bytes that hold no object are returned as they are.
    static func with(id: String, _ project: Data) -> Data {
        guard Self.id(of: project) != id, let object = JSONObject(project) else { return project }
        return object.setting("bookId", to: id, after: "title")
    }

    /// The photos and files the book lists.
    static func sources(_ documents: [String: Data]) -> Set<String> {
        let photos = documents[BookPath.photos].flatMap(JSONObject.init)?.members ?? []
        let files = documents[BookPath.project].flatMap(JSONObject.init)?.object("files")?.members ?? []
        return Set(photos.map { "photo:" + $0.key } + files.map { "file:" + $0.key })
    }
}

/// What a book folder holds, as read at one time.
struct BookDisk: Sendable {
    var documents: [String: Data] = [:]
    var resources: [String: FileStamp] = [:]

    /// Reads the folder. Files that change meanwhile start it over; a missing manifest is not an error here.
    static func read(_ folder: URL) throws -> BookDisk {
        for attempt in 1... {
            do { return try readOnce(folder.path) } catch {
                let posix = error as NSError
                let moving = posix.domain == NSPOSIXErrorDomain && [ENOENT, ENOTDIR, EAGAIN].contains(Int32(posix.code))
                guard moving, attempt < 5 else {
                    if let error = error as? BookError { throw error }
                    throw BookError.unreadable(file: folder.lastPathComponent, reason: posix.localizedDescription)
                }
                usleep(20_000)
            }
        }
        fatalError("unreachable")
    }

    private static func readOnce(_ root: String) throws -> BookDisk {
        var disk = BookDisk()
        let before = try manifestStamps(root)
        for name in BookPath.manifests { disk.documents[name] = try manifest(name, in: root) }
        try walk(root, BookPath.texts) { path, info in
            if BookFiles.isRegular(info) && info.st_size <= BookPath.maximumSize(path) && access(root + "/" + path, R_OK) == 0 {
                disk.documents[path] = try BookFiles.read(root + "/" + path, maximum: BookPath.maximumSize(path))
            } else {
                disk.resources[path] = FileStamp(info)
            }
        }
        for folder in BookPath.resourceFolders {
            try walk(root, folder) { path, info in
                disk.resources[path] = FileStamp((try? BookFiles.info(root + "/" + path, following: true)) ?? info)
            }
        }
        // The two manifests are of one moment.
        guard try manifestStamps(root) == before else { throw BookFiles.failure("Reading", root, EAGAIN) }
        return disk
    }

    private static func manifestStamps(_ root: String) throws -> [String: FileStamp] {
        var stamps: [String: FileStamp] = [:]
        for name in BookPath.manifests {
            stamps[name] = try BookFiles.infoIfPresent(root + "/" + name, following: true).map(FileStamp.init)
        }
        return stamps
    }

    /// A manifest's bytes, nil when it is not there. Like Electron, it may be a link to a file inside the book.
    static func manifest(_ name: String, in root: String) throws -> Data? {
        guard try BookFiles.infoIfPresent(root + "/" + name) != nil else { return nil }
        let actual = try BookFiles.realPath(root + "/" + name)
        guard actual.hasPrefix(try BookFiles.realPath(root) + "/") else {
            throw BookError.unreadable(file: name, reason: "It points outside the book folder.")
        }
        return try BookFiles.read(actual, maximum: BookPath.maximumSize(name))
    }

    /// Every file under `folder`, without following links to folders.
    private static func walk(_ root: String, _ folder: String, _ found: (String, stat) throws -> Void) throws {
        guard let info = try BookFiles.infoIfPresent(root + "/" + folder), BookFiles.isDirectory(info) else { return }
        guard let names = opendir(root + "/" + folder) else { throw BookFiles.failure("Reading", folder) }
        defer { closedir(names) }
        while let entry = readdir(names) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || BookPath.ignores(name) { continue }
            let path = folder + "/" + name
            let info = try BookFiles.info(root + "/" + path)
            if BookFiles.isDirectory(info) { try walk(root, path, found) } else { try found(path, info) }
        }
    }
}
