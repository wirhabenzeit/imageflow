import CryptoKit
import Foundation

extension FileStamp {
    init(_ info: stat) {
        self.init(inode: info.st_ino, size: info.st_size, modified: nanoseconds(info.st_mtimespec), changed: nanoseconds(info.st_ctimespec))
    }
}

package func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }

/// The POSIX calls of the store. Everything here blocks, so it runs on `offMain`'s queue.
package enum BookFiles {
    package static func failure(_ call: String, _ path: String, _ code: Int32 = errno) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: "\(call) \((path as NSString).lastPathComponent): \(String(cString: strerror(code)))",
        ])
    }

    package static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && (error.code == Int(ENOENT) || error.code == Int(ENOTDIR))
    }

    // MARK: - Calls that did not come through

    enum Call: Sendable { case open, look, read, write, flush, rename, remove, list, lock }

    /// Tests fail a call here: what is returned is its error, and the system is not asked.
    @TaskLocal static var fault: (@Sendable (Call, String) -> Int32?)?

    /// Errors that say nothing of the file: neither that it is gone nor what it holds. Whoever takes an error for an answer asks this first.
    static func isTransient(_ code: Int32) -> Bool { code == EINTR || code == EAGAIN }
    static func isTransient(_ error: Error) -> Bool {
        if error is Unsure { return true }
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return isTransient(Int32(truncatingIfNeeded: error.code)) }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { isTransient($0) } ?? false
    }

    /// nil for an error, but not for one that says nothing.
    package static func answer<T>(_ body: () throws -> T) throws -> T? {
        do { return try body() } catch where isTransient(error) { throw error } catch { return nil }
    }

    /// The waits between tries double from half a millisecond: a quarter of a second in all. What takes longer is for the next save.
    private static let tries = 10
    private static func wait(after attempt: Int) { usleep(500 << useconds_t(attempt)) }

    /// Makes a call of the system, again while it is interrupted or the file is busy. When false, `errno` says why. `isDone` finds
    /// that a call which may not be made twice was carried out all the same.
    static func call(_ kind: Call, _ path: String, _ body: () -> Bool, isDone: () -> Bool = { false }) -> Bool {
        var attempt = 0
        while true {
            var code: Int32 = 0
            let given = fault?(kind, path)
            if let given { code = given } else {
                if body() { return true }
                code = errno
            }
            if isTransient(code) {
                if isDone() { return true }
                if attempt + 1 < tries {
                    // What a test makes up does not pass with time.
                    if given == nil { wait(after: attempt) }
                    attempt += 1
                    continue
                }
            }
            errno = code
            return false
        }
    }

    /// A rename was interrupted, and nothing can be found out about the files: it may have been made or not.
    struct Unsure: LocalizedError {
        let cause: Error
        var errorDescription: String? { cause.localizedDescription }
    }

    /// 0, or the error, after which nothing was renamed. `flags` as for `renamex_np`; with `RENAME_SWAP` nobody else may touch `source`.
    /// Throws only `Unsure`.
    package static func move(_ source: String, _ target: String, _ flags: UInt32 = 0) throws -> Int32 {
        let file = Result { try infoIfPresent(source)?.st_ino }
        var doubt: Unsure?
        // Made twice, an exchange would undo itself, and another rename would not find its file.
        let isDone = { () -> Bool in
            do {
                let moved = try file.get()
                if try moved != nil && infoIfPresent(target)?.st_ino == moved { return true }
                // Another program may have replaced the target since. An exchange also shows in the source, which is the store's own.
                return try flags & UInt32(RENAME_SWAP) != 0 && infoIfPresent(source)?.st_ino != moved
            } catch {
                doubt = Unsure(cause: error)
                return true
            }
        }
        let isMoved = call(.rename, target, { (flags == 0 ? rename(source, target) : renamex_np(source, target, flags)) == 0 }, isDone: isDone)
        let code = errno
        if let doubt { throw doubt }
        return isMoved ? 0 : code
    }

    /// True also when nothing was there.
    @discardableResult
    package static func remove(_ path: String) -> Bool { call(.remove, path) { unlink(path) == 0 } || errno == ENOENT }

    static func opened(_ path: String, _ flags: Int32, mode: mode_t = 0, _ what: String = "Opening") throws -> Int32 {
        var file: Int32 = -1
        guard call(.open, path, { file = open(path, flags | O_CLOEXEC, mode); return file >= 0 }) else { throw failure(what, path) }
        return file
    }

    /// Makes a folder, unless there is one.
    package static func makeFolder(_ path: String, mode: mode_t) throws {
        guard call(.write, path, { mkdir(path, mode) == 0 }) || errno == EEXIST else { throw failure("Creating", path) }
    }

    /// Makes a folder where nothing is.
    static func makeNewFolder(_ path: String, mode: mode_t) throws {
        guard call(.write, path, { mkdir(path, mode) == 0 }) else { throw failure("Creating", path) }
    }

    package static func info(of file: Int32, _ path: String) throws -> stat {
        var info = stat()
        guard call(.look, path, { fstat(file, &info) == 0 }) else { throw failure("Reading", path) }
        return info
    }

    /// Whether this process may do so with what is at `path`.
    package static func allows(_ path: String, _ mode: Int32) throws -> Bool {
        if call(.look, path, { access(path, mode) == 0 }) { return true }
        if isTransient(errno) { throw failure("Reading", path) }
        return false
    }

    // MARK: - Looking

    package static func info(_ path: String, following: Bool = false) throws -> stat {
        var info = stat()
        guard call(.look, path, { (following ? stat(path, &info) : lstat(path, &info)) == 0 }) else { throw failure("Reading", path) }
        return info
    }

    /// nil when nothing is there.
    package static func infoIfPresent(_ path: String, following: Bool = false) throws -> stat? {
        do { return try info(path, following: following) } catch where isMissing(error) { return nil }
    }

    /// When a file or folder was modified, as `FileManager` says it.
    static func modified(_ path: String) throws -> Date {
        let time = try info(path, following: true).st_mtimespec
        return Date(timeIntervalSinceReferenceDate: Double(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + 1.0e-9 * Double(time.tv_nsec))
    }

    package static func isRegular(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFREG }
    package static func isDirectory(_ info: stat) -> Bool { info.st_mode & S_IFMT == S_IFDIR }

    static func realPath(_ path: String) throws -> String {
        var found: UnsafeMutablePointer<CChar>?
        guard call(.look, path, { found = realpath(path, nil); return found != nil }), let resolved = found else { throw failure("Finding", path) }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A regular file's bytes, never through a link, at most `maximum`, and only if nobody wrote to it meanwhile. One that was replaced or
    /// written to while it was read is read again, a few times; then the error is EAGAIN.
    /// `exactName`: a file whose name differs in case is not this one, also where the volume finds it.
    package static func read(_ path: String, maximum: Int, exactName: Bool = false) throws -> Data {
        try whole(path) {
            let file = try opened(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            defer { Darwin.close(file) }
            if exactName, let actual = try place(of: file, path) {
                let (its, asked) = ((actual as NSString).lastPathComponent, (path as NSString).lastPathComponent)
                if its != asked {
                    if BookPath.folded(its) == BookPath.folded(asked) { throw failure("Opening", path, ENOENT) }
                    // It was renamed since it was opened, as by a program that makes a backup, and what has its name now is read. Or it has two names.
                    guard try infoIfPresent(path)?.st_ino == info(of: file, path).st_ino else { return nil }
                }
            }
            return try readOnce(file, path, maximum: maximum)
        }
    }

    /// The same of an open file.
    package static func read(_ file: Int32, _ path: String, maximum: Int) throws -> Data {
        try whole(path) { try readOnce(file, path, maximum: maximum) }
    }

    /// `body` returns nil when the file changed under it.
    private static func whole(_ path: String, _ body: () throws -> Data?) throws -> Data {
        for attempt in 0..<tries {
            if attempt > 0 { wait(after: attempt - 1) }
            if let bytes = try body() { return bytes }
        }
        throw failure("Reading", path, EAGAIN)
    }

    /// What a C function wrote into a buffer: up to the zero that ends it.
    static func text(_ buffer: [CChar]) -> String { String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) }

    /// Where an open file is now; nil if the volume cannot say.
    static func place(of file: Int32, _ path: String) throws -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if call(.look, path, { fcntl(file, F_GETPATH, &buffer) == 0 }) { return text(buffer) }
        if isTransient(errno) { throw failure("Finding", path) }
        return nil
    }

    /// Fills `bytes` from `start` on. Returns how much there was.
    static func fill(_ bytes: inout Data, from file: Int32, at start: off_t = 0, _ path: String) throws -> Int {
        var count = 0
        while count < bytes.count {
            var got = 0
            let isRead = call(.read, path) {
                got = bytes.withUnsafeMutableBytes { pread(file, $0.baseAddress! + count, $0.count - count, start + off_t(count)) }
                return got >= 0
            }
            guard isRead else { throw failure("Reading", path) }
            if got == 0 { break }
            count += got
        }
        return count
    }

    /// nil when the file changed meanwhile. That another file took its name is enough, as the system notes that in the file, too.
    private static func readOnce(_ file: Int32, _ path: String, maximum: Int) throws -> Data? {
        let before = try info(of: file, path)
        guard isRegular(before) else { throw failure("Reading", path, EFTYPE) }
        guard before.st_size <= maximum else { throw failure("Reading", path, EFBIG) }
        var bytes = Data(count: Int(before.st_size))
        let count = try fill(&bytes, from: file, path)
        let after = try info(of: file, path)
        return count == bytes.count && FileStamp(after) == FileStamp(before) ? bytes : nil
    }

    /// Writes a new file and waits until the disk has it.
    package static func writeDurably(_ bytes: Data, to path: String, mode: mode_t = 0o600) throws {
        let file = try opened(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode: mode, "Creating")
        defer { Darwin.close(file) }
        do {
            try write(bytes, to: file, path)
            guard call(.write, path, { fchmod(file, mode) == 0 }) else { throw failure("Writing", path) }
            try sync(file, path)
        } catch {
            remove(path)
            throw error
        }
    }

    /// Writes a new file and leaves it to the system when the disk gets it.
    static func writeNew(_ bytes: Data, to path: String) throws {
        let file = try opened(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode: 0o600, "Creating")
        defer { Darwin.close(file) }
        try write(bytes, to: file, path)
    }

    /// Replaces a file of the state folder, or a derived one. After a power loss it is the old one or the new one, not necessarily the new.
    /// `isDue` is asked right before; when it says no, nothing is replaced and this returns false.
    @discardableResult
    package static func replace(_ path: String, with bytes: Data, staged: String? = nil, mode: mode_t = 0o600, if isDue: () throws -> Bool = { true }) throws -> Bool {
        let staged = staged ?? path + "." + newName() + ".tmp"
        let file = try opened(staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode: mode, "Creating")
        defer { Darwin.close(file) }
        do {
            try write(bytes, to: file, staged)
            try flush(file, F_BARRIERFSYNC, staged)
            guard try isDue() else {
                remove(staged)
                return false
            }
            let code = try move(staged, path)
            guard code == 0 else { throw failure("Replacing", path, code) }
            return true
        } catch {
            remove(staged)
            throw error
        }
    }

    static func write(_ bytes: Data, to file: Int32, _ path: String) throws {
        var count = 0
        while count < bytes.count {
            var written = 0
            let isWritten = call(.write, path) {
                written = bytes.withUnsafeBytes { Darwin.write(file, $0.baseAddress! + count, $0.count - count) }
                return written > 0
            }
            guard isWritten else { throw failure("Writing", path) }
            count += written
        }
    }

    /// F_FULLFSYNC reaches the disk itself; volumes without it (some network shares) get what fsync gives.
    static func sync(_ file: Int32, _ path: String) throws { try flush(file, F_FULLFSYNC, path) }

    private static func flush(_ file: Int32, _ command: Int32, _ path: String) throws {
        if call(.flush, path, { DiskFlush.isLeftOut || fcntl(file, command) == 0 }) { return }
        // One that was interrupted is no reason to be content with less.
        guard !isTransient(errno), call(.flush, path, { fsync(file) == 0 }) else { throw failure("Writing", path) }
    }

    /// Has the disk take a file that somebody wrote.
    static func syncFile(_ path: String) throws {
        flushed?(path)
        let file = try opened(path, O_RDONLY | O_NONBLOCK)
        defer { Darwin.close(file) }
        try sync(file, path)
    }

    /// Tests see here which folders are flushed, and when, and which files after they were written.
    @TaskLocal static var flushed: (@Sendable (String) -> Void)?

    package static func syncDirectory(_ path: String) throws {
        flushed?(path)
        let folder = try opened(path, O_RDONLY | O_DIRECTORY)
        defer { Darwin.close(folder) }
        try sync(folder, path)
    }

    /// Throws when a save of the book in `folder` could not write. A file's own permissions do not matter, as it is replaced.
    package static func checkWritable(_ folder: String) throws {
        for name in ["", BookPath.project, BookPath.photos, BookPath.texts] {
            let path = name.isEmpty ? folder : folder + "/" + name
            guard let info = try infoIfPresent(path) else { continue }
            let isLocked = info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0
            if try isLocked || isDirectory(info) && !allows(path, W_OK) {
                throw BookError.notWritable((path as NSString).lastPathComponent)
            }
        }
    }

    /// Throws `notWritable`, with the path in the book, when the file at `path` could not be replaced, removed or, where there is none, made: it or the folder it is in is
    /// locked in Finder, or has no permission for it. Changes nothing.
    static func checkReplaceable(_ path: String, in folder: String) throws {
        func isLocked(_ info: stat) -> Bool { info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND) != 0 }
        if let info = try infoIfPresent(folder + "/" + path) {
            // Of a link it would tell of the file it leads to.
            let isLink = info.st_mode & S_IFMT == S_IFLNK
            if try isLocked(info) || !isLink && !allows(folder + "/" + path, _DELETE_OK) { throw BookError.notWritable(path) }
        }
        for parent in BookPath.folders(of: path).reversed() {
            guard let info = try infoIfPresent(folder + "/" + parent) else { continue }
            if try isLocked(info) || isDirectory(info) && !allows(folder + "/" + parent, W_OK | X_OK) { throw BookError.notWritable(parent) }
            return
        }
    }
    /// The system refused, and will again until somebody changes a permission or unlocks something.
    static func isForbidden(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSPOSIXErrorDomain && [EPERM, EACCES, EROFS].contains(Int32(truncatingIfNeeded: error.code))
    }

    package static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// Empty for a folder that is not there.
    package static func names(in folder: String) throws -> [String] {
        guard try infoIfPresent(folder, following: true) != nil else { return [] }
        return try entries(of: folder)
    }

    /// The names in a folder, in no order. An error in the middle is not its end: what comes after would count as gone.
    package static func entries(of folder: String) throws -> [String] {
        var list: UnsafeMutablePointer<DIR>?
        guard call(.open, folder, { list = opendir(folder); return list != nil }), let stream = list else { throw failure("Reading", folder) }
        defer { closedir(stream) }
        var found: [String] = []
        while true {
            var entry: UnsafeMutablePointer<dirent>?
            let isRead = call(.list, folder) {
                errno = 0
                entry = readdir(stream)
                return entry != nil || errno == 0
            }
            guard isRead else { throw failure("Reading", folder) }
            guard let item = entry else { return found }
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(item.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { found.append(name) }
        }
    }

    static func newName() -> String { UUID().uuidString.lowercased() }
}

extension TaskLocal {
    /// `withValue`, for the app's own code. Where Swift 6.3, which builds the releases, optimizes `withValue` for a value that is a closure, it gives the runtime no type for it, and the app crashes
    /// (`swift_task_localValuePush`). So this one is not optimized, nor made anew for each type. Tests may call `withValue`: they are not optimized.
    @_optimize(none)
    func carrying<R>(_ value: Value, _ work: () throws -> R) rethrows -> R { try withValue(value, operation: work) }
}

/// Runs blocking file work away from the main thread and from Swift's own small pool of threads.
public func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    let (flushed, fault) = (BookFiles.flushed, BookFiles.fault)
    return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(with: Result {
                try BookFiles.$flushed.carrying(flushed) { try BookFiles.$fault.carrying(fault) { try work() } }
            })
        }
    }
}

/// The file presenter that stands for the open book in the app: its `NSDocument`. The system does not ask it to save, or
/// tell it of a change, for what the store itself does.
///
/// `@unchecked`: an `NSFilePresenter` is none that Swift knows to be safe. It is only handed to `NSFileCoordinator`, which reads it on any thread.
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
    ///
    /// `@unchecked`: an `NSFileCoordinator` is for one thread, except for `cancel`, the only thing that is called of these.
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
        var isEnded: Bool { lock.withLock { ended } }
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
        // Given up because the book closes, which says nothing about other programs.
        throw waits.isEnded ? BookError.closed : .busy
    }
}
