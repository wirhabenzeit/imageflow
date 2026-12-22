import Foundation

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
