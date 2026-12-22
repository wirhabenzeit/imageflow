import CryptoKit
import Foundation

extension FileStamp {
    init(_ info: stat) {
        self.init(inode: info.st_ino, size: info.st_size, modified: nanoseconds(info.st_mtimespec), changed: nanoseconds(info.st_ctimespec))
    }
}

func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }

/// The POSIX calls of the store. Everything here blocks, so it runs on `offMain`'s queue.
enum BookFiles {
    static func failure(_ call: String, _ path: String, _ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: "\(call) \((path as NSString).lastPathComponent): \(String(cString: strerror(code)))",
        ])
    }

    static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && (error.code == Int(ENOENT) || error.code == Int(ENOTDIR))
    }

    static func info(_ path: String, following: Bool = false) throws -> stat {
        var info = stat()
        guard (following ? stat(path, &info) : lstat(path, &info)) == 0 else { throw failure("Reading", path) }
        return info
    }

    /// nil when nothing is there.
    static func infoIfPresent(_ path: String, following: Bool = false) throws -> stat? {
        do { return try info(path, following: following) } catch where isMissing(error) { return nil }
    }

    static func isRegular(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFREG }
    static func isDirectory(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFDIR }

    static func realPath(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else { throw failure("Finding", path) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A regular file's bytes, never through a link, at most `maximum`, and only if nobody wrote to it meanwhile.
    /// `exactName`: a file whose name differs in case is not this one, also where the volume finds it.
    static func read(_ path: String, maximum: Int, exactName: Bool = false) throws -> Data {
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw failure("Opening", path) }
        defer { Darwin.close(file) }
        if exactName {
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(file, F_GETPATH, &buffer) == 0,
               (String(cString: buffer) as NSString).lastPathComponent != (path as NSString).lastPathComponent { throw failure("Opening", path, ENOENT) }
        }
        return try read(file, path, maximum: maximum)
    }

    /// The same of an open file.
    static func read(_ file: Int32, _ path: String, maximum: Int) throws -> Data {
        var before = stat()
        guard fstat(file, &before) == 0 else { throw failure("Reading", path) }
        guard isRegular(before) else { throw failure("Reading", path, EFTYPE) }
        guard before.st_size <= maximum else { throw failure("Reading", path, EFBIG) }
        var bytes = Data(count: Int(before.st_size))
        var count = 0
        while count < bytes.count {
            let read = bytes.withUnsafeMutableBytes { pread(file, $0.baseAddress! + count, $0.count - count, off_t(count)) }
            if read < 0 && errno == EINTR { continue }
            guard read >= 0 else { throw failure("Reading", path) }
            if read == 0 { break }
            count += read
        }
        var after = stat()
        guard fstat(file, &after) == 0 else { throw failure("Reading", path) }
        guard count == bytes.count, FileStamp(after) == FileStamp(before) else { throw failure("Reading", path, EAGAIN) }
        return bytes
    }

    /// Writes a new file and waits until the disk has it.
    static func writeDurably(_ bytes: Data, to path: String, mode: mode_t = 0o600) throws {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard file >= 0 else { throw failure("Creating", path) }
        defer { Darwin.close(file) }
        do {
            try write(bytes, to: file, path)
            guard fchmod(file, mode) == 0 else { throw failure("Writing", path) }
            try sync(file, path)
        } catch {
            unlink(path)
            throw error
        }
    }

    /// Replaces a file of the state folder. After a power loss it is the old one or the new one, not necessarily the new.
    static func replace(_ path: String, with bytes: Data) throws {
        let staged = path + "." + newName() + ".tmp"
        let file = open(staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw failure("Creating", staged) }
        defer { Darwin.close(file) }
        do {
            try write(bytes, to: file, staged)
            guard fcntl(file, F_BARRIERFSYNC) == 0 || fsync(file) == 0 else { throw failure("Writing", staged) }
            guard rename(staged, path) == 0 else { throw failure("Replacing", path) }
        } catch {
            unlink(staged)
            throw error
        }
    }

    static func write(_ bytes: Data, to file: Int32, _ path: String) throws {
        var count = 0
        while count < bytes.count {
            let written = bytes.withUnsafeBytes { Darwin.write(file, $0.baseAddress! + count, $0.count - count) }
            if written < 0 && errno == EINTR { continue }
            guard written > 0 else { throw failure("Writing", path) }
            count += written
        }
    }

    /// F_FULLFSYNC reaches the disk itself; volumes without it (some network shares) get what fsync gives.
    static func sync(_ file: Int32, _ path: String) throws {
        if fcntl(file, F_FULLFSYNC) == 0 { return }
        guard fsync(file) == 0 else { throw failure("Writing", path) }
    }

    /// Has the disk take a file that somebody wrote.
    static func syncFile(_ path: String) throws {
        flushed?(path)
        let file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw failure("Opening", path) }
        defer { Darwin.close(file) }
        try sync(file, path)
    }

    /// Tests see here which folders are flushed, and when, and which files after they were written.
    @TaskLocal static var flushed: (@Sendable (String) -> Void)?

    static func syncDirectory(_ path: String) throws {
        flushed?(path)
        let folder = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw failure("Opening", path) }
        defer { Darwin.close(folder) }
        try sync(folder, path)
    }

    /// Throws when a save of the book in `folder` could not write. A file's own permissions do not matter, as it is replaced.
    static func checkWritable(_ folder: String) throws {
        for name in ["", BookPath.project, BookPath.photos, BookPath.texts] {
            let path = name.isEmpty ? folder : folder + "/" + name
            guard let info = try infoIfPresent(path) else { continue }
            if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0 || isDirectory(info) && access(path, W_OK) != 0 {
                throw BookError.notWritable((path as NSString).lastPathComponent)
            }
        }
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Empty for a folder that is not there.
    static func names(in folder: String) throws -> [String] {
        guard try infoIfPresent(folder, following: true) != nil else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: folder)
    }

    static func newName() -> String { UUID().uuidString.lowercased() }
}

/// Runs blocking file work away from the main thread and from Swift's own small pool of threads.
func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let flushed = BookFiles.flushed
    return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result { try BookFiles.$flushed.withValue(flushed) { try work() } })
        }
    }
}

/// The file presenter that stands for the open book in the app: its `NSDocument`. The system does not ask it to save, or
/// tell it of a change, for what the store itself does.
public struct BookPresenter: @unchecked Sendable {
    fileprivate weak var presenter: (any NSFilePresenter)?
    public init(_ presenter: any NSFilePresenter) { self.presenter = presenter }
}

/// Reads and writes of the book folder take turns with programs that use file coordination: iCloud Drive and other file
/// providers, Finder, document apps. Programs that do not (git, an agent) are caught by comparing bytes.
struct Coordinated: Sendable {
    var presenter: BookPresenter?
    var patience: TimeInterval = 30
    let waits = Waits()

    /// Who waits for other programs now. A book that closes does not: `end` gives up each wait, and any that comes later. What
    /// already runs is not touched.
    final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [ObjectIdentifier: NSFileCoordinator] = [:]
        private var ended = false

        fileprivate func begin(_ coordinator: NSFileCoordinator) -> Bool {
            lock.withLock {
                if !ended { waiting[ObjectIdentifier(coordinator)] = coordinator }
                return !ended
            }
        }
        fileprivate func leave(_ coordinator: NSFileCoordinator) { lock.withLock { waiting[ObjectIdentifier(coordinator)] = nil } }
        var isAnyone: Bool { lock.withLock { !waiting.isEmpty } }
        func end() {
            let given = lock.withLock { () -> [NSFileCoordinator] in
                ended = true
                return Array(waiting.values)
            }
            for coordinator in given { coordinator.cancel() }
        }
    }

    func read<T>(_ folder: URL, _ body: (URL) throws -> T) throws -> T { try run(folder, writing: false, body) }
    func write<T>(_ folder: URL, _ body: (URL) throws -> T) throws -> T { try run(folder, writing: true, body) }

    private func run<T>(_ folder: URL, writing: Bool, _ body: (URL) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator(filePresenter: presenter?.presenter)
        guard waits.begin(coordinator) else { throw BookError.closed }
        defer { waits.leave(coordinator) }
        // Only ends the wait for other programs: `cancel` does nothing to a body that already runs.
        let giveUp = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: giveUp)
        defer { giveUp.cancel() }
        var problem: NSError?
        var result: Result<T, Error>?
        if writing {
            coordinator.coordinate(writingItemAt: folder, options: .forMerging, error: &problem) { url in
                waits.leave(coordinator)
                result = Result { try body(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: folder, options: .withoutChanges, error: &problem) { url in
                waits.leave(coordinator)
                result = Result { try body(url) }
            }
        }
        if let result { return try result.get() }
        if let problem, problem.domain != NSCocoaErrorDomain || problem.code != NSUserCancelledError { throw problem }
        throw BookError.busy
    }
}
