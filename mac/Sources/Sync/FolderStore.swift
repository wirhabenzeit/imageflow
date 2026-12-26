import Foundation

/// The store over a plain folder: `FolderStore` of desktop/sync-store-folder.ts, and the same folder for both. For tests,
/// development and perhaps an external drive; not for a folder that a sync service manages.
///
/// A key is a path below the root.
/// - An object is written to a hidden temporary file beside it and then linked into place, so a reader never sees part of
///   one and an object that is there is never replaced.
/// - Files are cloned where the volume can, so originals in a folder on the book's volume take no space.
/// - Hidden files (temporary files, what a sync service leaves) are not objects and are never listed.
///
/// It works on the thread that calls it, and a file copy that runs is not interrupted: a cancelled one is thrown away.
public struct FolderStore: SyncStore {
    /// The file system calls that a test replaces: a volume without hard links, a folder removed at the wrong moment.
    struct IO: Sendable {
        /// 0, or the `errno`.
        var link: @Sendable (_ from: String, _ to: String) -> Int32 = { Darwin.link($0, $1) == 0 ? 0 : errno }
        var makeFolder: @Sendable (String) throws -> Void = { try FileManager.default.createDirectory(atPath: $0, withIntermediateDirectories: true) }
    }
    public let root: URL
    private let rootPath: String
    var io = IO()
    public var features: SyncStoreFeatures { [.copies] }

    private let isExpected: Bool

    /// `isExpected`: the folder is there, or its disk is not connected. It is never made then, and everything fails while it is away: an empty folder in its place would be another remote.
    public init(root: URL, isExpected: Bool = false) { (self.root, rootPath, self.isExpected) = (root, root.standardizedFileURL.path, isExpected) }

    private func checkRoot() throws {
        guard isExpected, !Self.isFolder(rootPath) else { return }
        throw SyncStoreError(.unavailable, "The sync folder “\(root.lastPathComponent)” is not available. Connect its drive, or choose it again in Settings → Sync.")
    }

    public func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String?, progress: StoreProgress?) async throws -> StorePut {
        let destination = try path(key)
        try Task.checkCancellation()
        // Looked at first, so a large original that is there already is not copied to find that out.
        if Self.object(at: destination) != nil { return .existed }
        do {
            return try await again { try await write(key, to: destination, source, sha256, progress) }
        } catch {
            // A put that stored nothing leaves no folder behind: a book deleted meanwhile keeps only its tombstone.
            prune(Self.parent(destination))
            throw error
        }
    }
    private func write(_ key: String, to destination: String, _ source: StoreSource, _ sha256: String?, _ progress: StoreProgress?) async throws -> StorePut {
        try io.makeFolder(Self.parent(destination))
        let staging = Self.temporary(beside: destination)
        defer { unlink(staging) }
        switch source {
        case .bytes(let bytes): try Self.create(staging, bytes)
        case .file(let file): try Self.clone(file.path, to: staging)
        }
        // What becomes the object is the copy taken now, so that is what is checked.
        if let sha256, try await SyncDigest.of(file: URL(fileURLWithPath: staging)) != sha256 {
            throw SyncStoreError(.digestMismatch, "An object does not have the SHA-256 it was stored with: \(key)")
        }
        try Task.checkCancellation()
        // A hard link never replaces a file. A volume without them gets a rename after a look, which only a second writer
        // of the same key at the same moment could race.
        switch io.link(staging, destination) {
        case 0: break
        case EEXIST: return .existed
        case EPERM, ENOTSUP, EOPNOTSUPP, EXDEV, EMLINK, EINVAL, ENOSYS:
            var info = stat()
            if lstat(destination, &info) == 0 { return .existed }
            if rename(staging, destination) != 0 { throw Self.failure(destination) }
        case let code: throw Self.failure(destination, code)
        }
        let size = Self.object(at: destination)?.size ?? 0
        progress?(size, size)
        return .created
    }

    public func get(_ key: String, progress: StoreProgress?) async throws -> Data? {
        let path = try path(key)
        try Task.checkCancellation()
        // A key that other keys lie under is a folder here, and no object.
        guard let size = Self.object(at: path)?.size else { return nil }
        let file = open(path, O_RDONLY)
        if file < 0 { if Self.isMissing(errno) { return nil }; throw Self.failure(path) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var bytes = Data(capacity: size)
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty {
            try Task.checkCancellation()
            bytes.append(piece)
        }
        progress?(bytes.count, bytes.count)
        return bytes
    }

    public func download(_ key: String, to file: URL, progress: StoreProgress?) async throws -> Bool {
        let source = try path(key)
        try Task.checkCancellation()
        if Self.object(at: source) == nil { return false }
        let staging = Self.temporary(beside: file.path)
        defer { unlink(staging) }
        do { try Self.clone(source, to: staging) } catch where Self.object(at: source) == nil { return false }
        try Task.checkCancellation()
        let size = Self.object(at: staging)?.size ?? 0
        if rename(staging, file.path) != 0 { throw Self.failure(file.path) }
        progress?(size, size)
        return true
    }

    public func head(_ key: String) async throws -> StoreObject? {
        let path = try path(key)
        try Task.checkCancellation()
        return Self.object(at: path)
    }

    public func list(_ prefix: String) async throws -> [StoreEntry] {
        try StoreKey.requirePrefix(prefix)
        var entries: [StoreEntry] = []
        // Below the folder that the prefix lies in.
        var folders = [String(prefix[..<(prefix.lastIndex(of: "/").map(prefix.index(after:)) ?? prefix.startIndex)])]
        while let folder = folders.popLast() {
            try Task.checkCancellation()
            for name in try names(in: folder) {
                let key = folder + name, path = rootPath + "/" + key
                // One that went away since the folder was read is not there.
                guard StoreKey.isValid(key) else { continue }
                if Self.isFolder(path) {
                    if StoreKey.has(key + "/", prefix: prefix) { folders.append(key + "/") }
                } else if StoreKey.has(key, prefix: prefix), let object = Self.object(at: path) {
                    entries.append(StoreEntry(key: key, size: object.size, lastModified: object.lastModified))
                }
            }
        }
        return entries.sorted { StoreKey.precedes($0.key, $1.key) }
    }

    public func listPrefixes(_ prefix: String) async throws -> [String] {
        try StoreKey.requirePrefix(prefix)
        try Task.checkCancellation()
        let folder = String(prefix[..<(prefix.lastIndex(of: "/").map(prefix.index(after:)) ?? prefix.startIndex)])
        return try names(in: folder).map { folder + $0 }.filter { key in
            // A folder left empty (by a put that failed, or a sync service) holds no object and is no prefix.
            try StoreKey.has(key + "/", prefix: prefix) && StoreKey.isValid(key) && Self.isFolder(rootPath + "/" + key) && holdsObject(key + "/")
        }.map { $0 + "/" }.sorted(by: StoreKey.precedes)
    }

    public func copy(_ source: String, to target: String, sha256: String?) async throws -> Bool {
        let from = try path(source), to = try path(target)
        try Task.checkCancellation()
        return try await again {
            if Self.object(at: from) == nil { return false }
            try io.makeFolder(Self.parent(to))
            let staging = Self.temporary(beside: to)
            defer { unlink(staging) }
            try Self.clone(from, to: staging)
            // The copy taken now is what becomes the object, as in `putIfAbsent`.
            if let sha256, try await SyncDigest.of(file: URL(fileURLWithPath: staging)) != sha256 { return false }
            if rename(staging, to) != 0 { throw Self.failure(to) }
            return true
        }
    }

    public func delete(_ keys: [String]) async throws {
        let paths = try keys.map(path)
        for path in paths {
            try Task.checkCancellation()
            if unlink(path) != 0, !Self.isMissing(errno) { throw Self.failure(path) }
            prune(Self.parent(path))
        }
    }

    // MARK: Files

    private func path(_ key: String) throws -> String {
        try checkRoot()
        return rootPath + "/" + (try StoreKey.require(key))
    }
    private static func parent(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
    private static func temporary(beside path: String) -> String { parent(path) + "/.sync-" + UUID().uuidString.lowercased() + ".tmp" }
    private static func isMissing(_ code: Int32) -> Bool { [ENOENT, ENOTDIR, EISDIR].contains(code) }

    private static func object(at path: String) -> StoreObject? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let time = info.st_mtimespec
        return StoreObject(size: Int(info.st_size), lastModified: Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9))
    }
    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
    /// What is in a folder (a prefix that ends in `/`, or empty); nothing if it is not there. A folder that cannot be read is an error, since a
    /// listing without it would say that its objects are gone.
    private func names(in folder: String) throws -> [String] {
        try checkRoot()
        let path = rootPath + "/" + folder
        guard let stream = opendir(path) else {
            if Self.isMissing(errno) { return [] }
            throw Self.failure(path)
        }
        defer { closedir(stream) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) } }
            if !name.hasPrefix(".") { names.append(name) }
            errno = 0
        }
        if errno != 0 { throw Self.failure(path) }
        return names
    }
    private func holdsObject(_ folder: String) throws -> Bool {
        try names(in: folder).contains { name in
            let path = rootPath + "/" + folder + name
            return try Self.isFolder(path) ? holdsObject(folder + name + "/") : Self.object(at: path) != nil
        }
    }

    /// Only in the unit tests, as `DiskFlush` in the book's module, which a store does not know.
    #if DEBUG
    private static let leavesOutFlushes = NSClassFromString("XCTestCase") != nil && ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] != "1"
    #else
    private static let leavesOutFlushes = false
    #endif

    private static func create(_ path: String, _ bytes: Data) throws {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        if file < 0 { throw failure(path) }
        defer { close(file) }
        try bytes.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let count = Darwin.write(file, buffer.baseAddress! + done, buffer.count - done)
                if count < 0 { if errno == EINTR { continue }; throw failure(path) }
                done += count
            }
        }
        // To the disk itself, where the volume can.
        if !Self.leavesOutFlushes, fcntl(file, F_FULLFSYNC) != 0, fsync(file) != 0 { throw failure(path) }
    }
    /// A clone keeps the times of its source; the time of an object is when it was stored.
    private static func clone(_ source: String, to path: String) throws {
        // `COPYFILE_CLONE` copies the bytes where the volume cannot clone, and refuses a `path` that is there.
        if copyfile(source, path, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
            let code = errno
            unlink(path)
            throw failure(source, code)
        }
        if utimes(path, nil) != 0 { throw failure(path) }
    }
    private static func failure(_ path: String, _ code: Int32 = errno) -> SyncStoreError {
        let reason = String(cString: strerror(code))
        return [ENOSPC, EDQUOT].contains(code) ? SyncStoreError(.full, "The sync folder is full.") : SyncStoreError(.failed(code: "errno \(code)"), "\(reason): \(path)")
    }

    /// Runs a write once more when its folder went away under it: a `delete` that empties a folder removes it, perhaps between
    /// this write making the folder and using it.
    private func again<T>(_ write: () async throws -> T) async throws -> T {
        do { return try await write() } catch let error as SyncStoreError where error.kind == .failed(code: "errno \(ENOENT)") { return try await write() }
    }
    /// Removes `folder` and the folders above it while they are empty, so a deleted book leaves no prefix behind.
    private func prune(_ folder: String) {
        var folder = folder
        while folder.hasPrefix(rootPath + "/"), rmdir(folder) == 0 { folder = Self.parent(folder) }
    }
}
