import Foundation
import os

/// The open book folder itself, whatever its path becomes: a rename or a move on the same volume keeps the inode, and
/// the system says where it is now.
final class FolderHandle: @unchecked Sendable {
    private let file: OSAllocatedUnfairLock<Int32>
    private let device: dev_t
    private let inode: UInt64

    init(_ folder: URL) throws {
        // O_EVTONLY does not keep the volume from being ejected.
        let fd = try BookFiles.opened(folder.path, O_EVTONLY | O_DIRECTORY)
        let info: stat
        do { info = try BookFiles.info(of: fd, folder.path) } catch {
            Darwin.close(fd)
            throw error
        }
        file = OSAllocatedUnfairLock(initialState: fd)
        (device, inode) = (info.st_dev, info.st_ino)
    }

    func close() {
        let fd = file.withLock { fd -> Int32 in
            let old = fd
            fd = -1
            return old
        }
        if fd >= 0 { Darwin.close(fd) }
    }

    deinit { close() }

    /// `missing` only when it is; not when the system could not say.
    func currentURL() throws -> URL {
        let fd = file.withLock { $0 }
        guard fd >= 0 else { throw BookError.missing }
        guard let path = try BookFiles.place(of: fd, "the book") else { throw BookError.missing }
        guard let info = try BookFiles.answer({ try BookFiles.info(path) }), info.st_dev == device, info.st_ino == inode else { throw BookError.missing }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}

/// Where state of this Mac is kept, outside the books.
public struct BookLocations: Sendable {
    /// The store's own: one folder per book, named by its `bookId`.
    public var books: URL
    /// What the app before this one left of the books. nil where there is nothing of it, as for a disposable copy.
    package var former: (any FormerApp)?

    public init(books: URL) { self.books = books }
    package init(books: URL, former: (any FormerApp)?) { (self.books, self.former) = (books, former) }
}

/// One folder of state for one book.
package struct StateFolder: Sendable, Equatable {
    let url: URL
    package var path: String { url.path }
    var name: String { url.lastPathComponent }

    /// nil when there is none.
    package init?(existing url: URL) throws {
        guard let info = try BookFiles.infoIfPresent(url.path) else { return nil }
        guard BookFiles.isDirectory(info) else { throw BookFiles.failure("Opening", url.path, ENOTDIR) }
        self.url = url
    }

    package func bytes(_ name: String) throws -> Data? {
        do { return try BookFiles.read(path + "/" + name, maximum: 256 << 20) } catch where BookFiles.isMissing(error) { return nil }
    }
}

/// A lock the kernel holds and drops when the process ends, however it ends, so there is no stale lock to judge.
package final class FileLock: @unchecked Sendable {
    private let file: Int32

    /// `patience` is how long to wait for another holder.
    init(_ path: String, patience: TimeInterval = 0, otherwise: BookError = .alreadyOpen) throws {
        file = try BookFiles.opened(path, O_RDWR | O_CREAT | O_NOFOLLOW, mode: 0o600)
        let end = Date().addingTimeInterval(patience)
        while true {
            // Here EWOULDBLOCK, which is EAGAIN, is an answer: somebody else has it.
            var isHeld = false
            let isAnswered = BookFiles.call(.lock, path) {
                if flock(file, LOCK_EX | LOCK_NB) == 0 { isHeld = false; return true }
                isHeld = errno == EWOULDBLOCK
                return isHeld
            }
            let code = errno
            if isAnswered && !isHeld { return }
            if isAnswered && Date() < end { usleep(20_000); continue }
            // `deinit` closes the file. A second time could close one that another thread has just opened.
            throw isAnswered ? otherwise : BookFiles.failure("Locking", path, code)
        }
    }

    /// One writer per book on this Mac.
    package static func writer(_ state: StateFolder) throws -> FileLock { try FileLock(state.path + "/writer.lock") }

    deinit { Darwin.close(file) }
}
