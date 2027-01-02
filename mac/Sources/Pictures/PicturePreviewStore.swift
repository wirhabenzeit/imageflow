import Foundation

/// The previews of pictures whose original is not a file on this Mac, and the sync proxies (`<userData>/Cache/proxies/<digest>-preview-v1.(jpg|png)`).
///
/// **They are data and no cache, whatever the folder is called** (docs/decisions/0021). For a picture whose library, disk or other Mac is away, with sync off, the preview here is all that
/// this Mac has: a book is laid out and shown with it, and nothing can make it again. So they stay in Application Support, where the system clears nothing. Only `prune` removes some, over
/// 1 GB, those that were not used for longest, and never one of an open book. Their names are also those of the sync format (`RemoteRecords`).
///
/// A digest names a preview, it does not check one (`PictureDigest`): of a file photo it is the original's.
final class PicturePreviewStore: Sendable {
    /// Applied when an app starts.
    static let maximumStoreBytes = 1024 * 1024 * 1024
    /// Far more than a preview has.
    static let maximumPreviewBytes = 16 * 1024 * 1024

    struct Failure: LocalizedError { let errorDescription: String?; init(_ text: String) { errorDescription = text } }

    let folder: URL

    /// Where the store is in the app's data folder.
    static func folder(userData: URL) -> URL { userData.appendingPathComponent("Cache/proxies", isDirectory: true) }

    init(folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder.realPath ?? folder
        Self.excludeFromBackup(self.folder)
    }

    /// No backup has them: each use changes their dates (`path`), so up to 1 GB would be copied again and again, and after a restore they come again with the library or the storage they are
    /// from. A volume that cannot keep the mark is no failure.
    private static func excludeFromBackup(_ folder: URL) {
        var folder = folder
        guard (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup != true else { return }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func file(_ digest: String, _ type: String) -> URL { folder.appendingPathComponent(digest + "-preview-v1." + type) }

    /// Stores a preview under this digest, atomically, in place of an earlier one. Anything but a whole JPEG or PNG is refused.
    @discardableResult
    func put(_ digest: String, _ bytes: Data) throws -> URL {
        guard PictureHash.isDigest(digest) else { throw Failure("A preview needs a SHA-256 digest.") }
        guard bytes.count <= Self.maximumPreviewBytes else { throw Failure("A preview must be at most 16 MB.") }
        let type: String
        switch PicturePreview.type(of: bytes) {
        case .jpeg?: type = "jpg"
        case .png?: type = "png"
        case nil: throw Failure("A preview must be a still JPEG or PNG image.")
        }
        // Its pixels too: a truncated download never stands in for a picture.
        guard PicturePreview.isWhole(bytes) else { throw Failure("The preview is not a whole image.") }
        let staging = folder.appendingPathComponent(".proxy-" + UUID().uuidString.lowercased() + ".tmp")
        let path = file(digest, type)
        do {
            try bytes.write(to: staging, options: .withoutOverwriting)
            chmod(staging.path, 0o644)
            guard rename(staging.path, path.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch { unlink(staging.path); throw error }
        // One preview per digest.
        unlink(file(digest, type == "jpg" ? "png" : "jpg").path)
        return path
    }

    /// The preview of this digest, marked as used, or nil. A symbolic link is never followed.
    func path(_ digest: String) -> URL? {
        guard PictureHash.isDigest(digest) else { return nil }
        for type in ["jpg", "png"] {
            let path = file(digest, type)
            guard FileStamp(path)?.isFile == true else { continue }
            // Now, for both times: `prune` evicts first what nobody looked at.
            utimensat(AT_FDCWD, path.path, nil, AT_SYMLINK_NOFOLLOW)
            return path
        }
        return nil
    }

    func bytes(_ digest: String) -> Data? { path(digest).flatMap { try? Data(contentsOf: $0) } }

    /// Removes the least recently used previews until at most `maximumBytes` remain, and files a crash left half-written.
    /// Those of the digests that `isKept` names stay, and do not count.
    func prune(maximumBytes: Int = maximumStoreBytes, keeping isKept: (_ digest: String) -> Bool = { _ in false }) {
        let day = Date().addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        PictureCacheFolder.prune(folder, maximumBytes: maximumBytes, abandoned: { $0.hasPrefix(".proxy-") && $0.hasSuffix(".tmp") }, before: day) { name in
            let parts = name.components(separatedBy: "-preview-v1.")
            return parts.count == 2 && PictureHash.isDigest(parts[0]) && (parts[1] == "jpg" || parts[1] == "png") && !isKept(parts[0])
        }
    }
}

extension URL {
    /// As Node's `realpath`: Foundation's own leaves `/private` out, and rendition keys hold the path.
    var realPath: URL? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return URL(fileURLWithFileSystemRepresentation: real, isDirectory: false, relativeTo: nil)
    }
}

/// `lstat` of a file, as the desktop app's stamps read it.
struct FileStamp: Equatable, Sendable {
    let inode: UInt64
    let size: Int64
    let modified: Int64
    let changed: Int64
    let used: Double
    let isFile: Bool
    /// 0 where the volume does not say.
    let created: Int64

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }
    init(_ info: stat) {
        func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }
        inode = info.st_ino; size = info.st_size
        modified = nanoseconds(info.st_mtimespec); changed = nanoseconds(info.st_ctimespec)
        used = Double(max(nanoseconds(info.st_atimespec), modified)) / 1e9
        isFile = info.st_mode & S_IFMT == S_IFREG
        created = max(0, nanoseconds(info.st_birthtimespec))
    }

    /// As the Electron app writes it: without the device number, which a restart may change.
    var text: String { "\(inode):\(size):\(modified):\(changed)" }
}

enum PictureCacheFolder {
    /// Evicts by last use down to `maximumBytes`. Files that are neither `ours` nor `abandoned` stay as they are.
    static func prune(_ folder: URL, maximumBytes: Int, abandoned: (String) -> Bool, before day: Double, evict: (URL) -> Void = { unlink($0.path) }, ours: (String) -> Bool) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var files: [(path: String, size: Int, used: Double)] = []
        for name in names {
            let url = folder.appendingPathComponent(name)
            guard abandoned(name) || ours(name), let stamp = FileStamp(url), stamp.isFile else { continue }
            if abandoned(name) { if Double(stamp.modified) / 1e9 < day { unlink(url.path) } }
            else { files.append((url.path, Int(stamp.size), stamp.used)) }
        }
        var bytes = files.reduce(0) { $0 + $1.size }
        guard bytes > maximumBytes else { return }
        for file in files.sorted(by: { $0.used < $1.used }) {
            if bytes <= maximumBytes { break }
            // A book may have been opened since the list was made.
            guard ours(URL(fileURLWithPath: file.path).lastPathComponent) else { bytes -= file.size; continue }
            evict(URL(fileURLWithPath: file.path))
            bytes -= file.size
        }
    }

    /// Before a file gets a name by which it is trusted: a power loss then leaves all of it or none. F_FULLFSYNC reaches the disk itself; some network volumes have only fsync.
    static func sync(_ file: URL) throws {
        let handle = open(file.path, O_RDONLY | O_CLOEXEC)
        guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(handle) }
        guard fcntl(handle, F_FULLFSYNC) == 0 || fsync(handle) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
