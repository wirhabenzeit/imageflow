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

/// Where state of this Mac is kept, outside the books.
public struct BookLocations: Sendable {
    /// The store's own: one folder per book, named by its `bookId`.
    public var books: URL
    /// Electron's `persistence` folder, for the state and the unfinished saves it left. nil where there is none, as for a
    /// disposable copy.
    public var electronState: URL?
    /// Electron's `source-access` folder: which linked originals, folders and sites the user allowed each book.
    public var electronApprovals: URL?

    public init(books: URL, electronState: URL? = nil, electronApprovals: URL? = nil) {
        (self.books, self.electronState, self.electronApprovals) = (books, electronState, electronApprovals)
    }
}

/// One folder of state for one book.
struct StateFolder: Sendable, Equatable {
    let url: URL
    var path: String { url.path }

    /// nil when there is none.
    init?(existing url: URL) throws {
        guard let info = try BookFiles.infoIfPresent(url.path) else { return nil }
        guard BookFiles.isDirectory(info) else { throw BookFiles.failure("Opening", url.path, ENOTDIR) }
        self.url = url
    }

    func bytes(_ name: String) throws -> Data? {
        do { return try BookFiles.read(path + "/" + name, maximum: 256 << 20) } catch where BookFiles.isMissing(error) { return nil }
    }

    /// Electron's record of the book's sync (`sync/sync.json`, desktop/sync-pull.ts).
    struct Sync {
        /// A pull was begun and not finished: the book on disk is half one version and half another.
        let unfinished: Bool
        /// The book synced before, and as which `bookId`, if the record says.
        let synced: Bool
        let id: String?
    }

    func sync() throws -> Sync? {
        guard let bytes = try bytes("sync/sync.json") else { return nil }
        // Electron does not open a book whose record it cannot read either.
        guard let record = JSONObject(bytes) else {
            throw BookError.unreadable(file: "sync.json", reason: "This book’s sync record is damaged.")
        }
        return Sync(unfinished: record.has("pull"), synced: record.has("lastSynced"),
                    id: record.object("lastSynced")?.string("bookId")?.lowercased())
    }
}

/// A lock the kernel holds and drops when the process ends, however it ends, so there is no stale lock to judge.
final class FileLock: @unchecked Sendable {
    private let file: Int32

    /// `patience` is how long to wait for another holder.
    init(_ path: String, patience: TimeInterval = 0, otherwise: BookError = .alreadyOpen) throws {
        file = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw BookFiles.failure("Opening", path) }
        let end = Date().addingTimeInterval(patience)
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            if code == EWOULDBLOCK && Date() < end { usleep(20_000); continue }
            Darwin.close(file)
            throw code == EWOULDBLOCK ? otherwise : BookFiles.failure("Locking", path, code)
        }
    }

    /// One writer per book on this Mac.
    static func writer(_ state: StateFolder) throws -> FileLock { try FileLock(state.path + "/writer.lock") }

    deinit { Darwin.close(file) }
}
