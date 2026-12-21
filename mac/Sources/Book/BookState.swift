import Foundation

/// The open book folder itself, whatever its path becomes: a rename or a move on the same volume keeps the inode, and
/// the system says where it is now.
final class FolderHandle: @unchecked Sendable {
    private let file: Int32
    private let device: dev_t
    private let inode: UInt64

    init(_ folder: URL) throws {
        // O_EVTONLY does not keep the volume from being ejected.
        file = open(folder.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
        guard file >= 0 else { throw BookFiles.failure("Opening", folder.path) }
        var info = stat()
        guard fstat(file, &info) == 0 else {
            let error = BookFiles.failure("Opening", folder.path)
            Darwin.close(file)
            throw error
        }
        (device, inode) = (info.st_dev, info.st_ino)
    }

    deinit { Darwin.close(file) }

    func currentURL() throws -> URL {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) == 0 else { throw BookError.missing }
        let path = String(cString: buffer)
        guard let info = try? BookFiles.info(path), info.st_dev == device, info.st_ino == inode else { throw BookError.missing }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// The book's folder of machine-local state: `<root>/<book key>`, the same one Electron uses (`persistence` in its
/// Application Support folder), so that a save either app left unfinished is found by the other.
struct StateFolder: Sendable {
    let url: URL

    /// The book's identity on this Mac, as `sourceBookKey` (desktop/source-identity.ts) writes it: volume, inode and birth
    /// time. Electron asks `df` and `diskutil` for the volume's UUID.
    static func key(of folder: URL) throws -> String {
        let info = try BookFiles.info(folder.path, following: true)
        let uuid = try? folder.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        let volume = uuid.map { "volume-" + $0.lowercased() } ?? String(UInt64(bitPattern: Int64(info.st_dev)))
        return "\(volume)-\(info.st_ino)-\(nanoseconds(info.st_birthtimespec))"
    }

    /// nil when there is none and `creating` is false.
    init?(root: URL, book: URL, creating: Bool) throws {
        if creating {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        url = root.appendingPathComponent(try Self.key(of: book), isDirectory: true)
        if creating && mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw BookFiles.failure("Creating", url.path) }
        guard let info = try BookFiles.infoIfPresent(url.path) else { return nil }
        guard BookFiles.isDirectory(info) else { throw BookFiles.failure("Opening", url.path, ENOTDIR) }
    }

    /// Whether Electron began a sync pull that it has not finished (`pull` in sync/sync.json, desktop/sync-pull.ts).
    func hasUnfinishedSync() throws -> Bool {
        let path = url.appendingPathComponent("sync/sync.json").path
        let bytes: Data
        do { bytes = try BookFiles.read(path, maximum: 64 << 20) } catch where BookFiles.isMissing(error) { return false }
        // Electron does not open a book whose record it cannot read either.
        guard let record = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
            throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.")
        }
        return record["pull"] != nil
    }
}

/// One writer per book on this Mac. The kernel holds the lock and drops it when the process ends, however it ends, so
/// there is no stale lock to judge. It is Electron's lock no more: the two apps never have the same book open at once.
final class WriterLock: @unchecked Sendable {
    private let file: Int32

    init(_ state: StateFolder) throws {
        let path = state.url.appendingPathComponent("native-writer.lock").path
        file = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw BookFiles.failure("Opening", path) }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            Darwin.close(file)
            throw code == EWOULDBLOCK ? BookError.alreadyOpen : BookFiles.failure("Locking", path, code)
        }
    }

    deinit { Darwin.close(file) }
}
