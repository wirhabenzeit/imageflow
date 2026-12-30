import Foundation

/// What a book folder holds, as read at one time.
package struct BookDisk: Sendable {
    var documents: [String: Data] = [:]
    var resources: [String: FileStamp] = [:]
    /// When the folder itself was modified.
    var modified: Date?

    /// Reads the folder. Files that change meanwhile start it over; a missing manifest is not an error here.
    /// `aside`: a file that a save which was cut off has moved aside counts as if it were in its place. For who may not put it back.
    static func read(_ folder: URL, aside: Bool = false) throws -> BookDisk {
        for attempt in 1... {
            do { return try readOnce(folder.path, aside) } catch {
                let posix = error as NSError
                let moving = posix.domain == NSPOSIXErrorDomain && [ENOENT, ENOTDIR, EINTR, EAGAIN].contains(Int32(posix.code))
                guard moving, attempt < 5 else {
                    if let error = error as? BookError { throw error }
                    throw BookError.unreadable(file: folder.lastPathComponent, reason: posix.localizedDescription)
                }
                usleep(20_000)
            }
        }
        fatalError("unreachable")
    }

    private static func readOnce(_ root: String, _ aside: Bool) throws -> BookDisk {
        var disk = BookDisk()
        disk.modified = try BookFiles.modified(root)
        let before = try manifestStamps(root)
        for name in BookPath.manifests { disk.documents[name] = try manifest(name, in: root) }
        try walk(root, BookPath.texts) { path, info in
            if try BookFiles.isRegular(info) && info.st_size <= BookPath.maximumSize(path) && BookFiles.allows(root + "/" + path, R_OK) {
                disk.documents[path] = try BookFiles.read(root + "/" + path, maximum: BookPath.maximumSize(path))
            } else {
                disk.resources[path] = FileStamp(info)
            }
        }
        for folder in BookPath.resourceFolders {
            try walk(root, folder) { path, info in
                disk.resources[path] = FileStamp(try BookFiles.answer { try BookFiles.info(root + "/" + path, following: true) } ?? info)
            }
        }
        if aside {
            for (name, path) in try asides(root, disk.documents[BookPath.project]) {
                guard let path, disk.documents[path] == nil, disk.resources[path] == nil else { continue }
                disk.documents[path] = try BookFiles.read(root + "/" + name, maximum: BookPath.maximumSize(path))
            }
        }
        // The two manifests are of one moment.
        guard try manifestStamps(root) == before else { throw BookFiles.failure("Reading", root, EAGAIN) }
        return disk
    }

    /// The files that are aside, by name, and where each belongs, if that can be told.
    static func asides(_ root: String, _ project: Data?) throws -> [(name: String, path: String?)] {
        let names = try BookFiles.names(in: root).filter(BookPath.isAside).sorted()
        guard !names.isEmpty else { return [] }
        let known = BookPath.manifests.sorted() + BookFormat.texts(project)
        return names.map { ($0, BookPath.path(ofAside: $0, known: known)) }
    }

    private static func manifestStamps(_ root: String) throws -> [String: FileStamp] {
        var stamps: [String: FileStamp] = [:]
        for name in BookPath.manifests {
            stamps[name] = try BookFiles.infoIfPresent(root + "/" + name, following: true).map(FileStamp.init)
        }
        return stamps
    }

    /// A manifest's bytes, nil when it is not there. Like Electron, it may be a link to a file inside the book.
    package static func manifest(_ name: String, in root: String) throws -> Data? {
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
        for name in try BookFiles.entries(of: root + "/" + folder) where !BookPath.ignores(name) {
            let path = folder + "/" + name
            let info = try BookFiles.info(root + "/" + path)
            if BookFiles.isDirectory(info) { try walk(root, path, found) } else { try found(path, info) }
        }
    }
}
