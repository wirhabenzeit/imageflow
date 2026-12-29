import Darwin
import Foundation

/// The system calls of a Unix socket.
enum UnixSocket {
    /// `sun_path` without its end mark.
    static let longestPath = 103

    static func failure(_ what: String) -> LinkError {
        LinkError("CONNECTION_FAILED", "ImageFlow could not " + what + ": " + String(cString: strerror(errno)))
    }

    private static func withAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        precondition(path.utf8.count <= longestPath)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, size) } }
    }

    private static func make() throws -> Int32 {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw failure("make a socket") }
        prepare(socket)
        return socket
    }
    /// The programs the app starts do not get it, and writing to one that is gone is an error and no signal.
    static func prepare(_ socket: Int32) {
        _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func listen(at path: String) throws -> Int32 {
        let socket = try make()
        guard withAddress(path, { bind(socket, $0, $1) }) == 0, chmod(path, 0o600) == 0, Darwin.listen(socket, 16) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else {
            let problem = failure("listen for agents")
            close(socket)
            throw problem
        }
        return socket
    }
    /// nil when nobody waits, or who does is another user.
    static func accept(_ listening: Int32) -> Int32? {
        let socket = Darwin.accept(listening, nil, nil)
        guard socket >= 0 else { return nil }
        prepare(socket)
        // It has the listening socket's flags.
        guard fcntl(socket, F_SETFL, 0) == 0, isOwn(socket) else { close(socket); return nil }
        return socket
    }
    /// Writing fails once the other end has taken nothing for `seconds`.
    static func limitWrites(_ socket: Int32, _ seconds: TimeInterval) {
        var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32(seconds.truncatingRemainder(dividingBy: 1) * 1_000_000))
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    private enum Reached {
        case connected(Int32)
        /// There is no socket, or it is another user's.
        case nobody
        /// Nobody listens, or whoever does is too busy to take one more.
        case refused
        /// Which says nothing about who listens.
        case failed(LinkError)
    }
    private static func reach(_ path: String) -> Reached {
        let socket: Int32
        do { socket = try make() } catch { return .failed(error as? LinkError ?? .closed) }
        guard withAddress(path, { Darwin.connect(socket, $0, $1) }) == 0 else {
            let reason = errno, problem = failure("tell whether another ImageFlow accepts agents")
            close(socket)
            return reason == ENOENT ? .nobody : reason == ECONNREFUSED ? .refused : .failed(problem)
        }
        guard isOwn(socket) else { close(socket); return .nobody }
        return .connected(socket)
    }
    /// nil when nobody listens there, or who does is another user.
    static func connect(to path: String) -> Int32? {
        if case .connected(let socket) = reach(path) { return socket }
        return nil
    }
    /// Whether an app of this user listens there. One that refuses is asked again for as long as `patience`. Throws when it cannot be told.
    static func isListening(at path: String, patience: TimeInterval) throws -> Bool {
        let end = Date() + patience
        while true {
            switch reach(path) {
            case .connected(let socket): close(socket); return true
            case .nobody: return false
            case .failed(let problem): throw problem
            case .refused:
                guard Date() < end else { return false }
                usleep(50_000)
            }
        }
    }
    /// Whether the process at the other end runs as this user.
    private static func isOwn(_ socket: Int32) -> Bool {
        var user = uid_t(), group = gid_t()
        return getpeereid(socket, &user, &group) == 0 && user == geteuid()
    }
}

/// Held by the app that listens by a connection file, for as long as it does; macOS lets go of it when the app ends in any way. The file beside the connection
/// file stays: whoever removed it could leave two apps with a lock each. The Electron app does not know of it.
struct ListenerLock {
    private let file: Int32
    enum Taken { case held(ListenerLock), byAnother, unavailable }

    /// `unavailable`: the disk has no locks, or the file cannot be opened.
    static func take(for connectionFile: String) -> Taken {
        let file = open(connectionFile + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard file >= 0 else { return .unavailable }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            let isTaken = errno == EWOULDBLOCK
            close(file)
            return isTaken ? .byAnother : .unavailable
        }
        return .held(ListenerLock(file: file))
    }
    /// Once.
    func release() { close(file) }
}

/// The folder of a listener's socket: new for each, with a name nobody can guess, and open to this user only.
struct SocketFolder {
    let path: String
    var socket: String { path + "/s" }
    private static let prefix = "if-mcp-"

    /// The user's own temporary folder, which others cannot enter. Not `TMPDIR`: what a caller sets there may be too long for a socket or not private.
    private static let parent: String = {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let folder = length > 0 && length <= buffer.count ? text(buffer) : "/tmp"
        return canonical(folder) ?? "/private/tmp"
    }()
    /// What a C function wrote into a buffer: up to the zero that ends it.
    private static func text(_ buffer: [CChar]) -> String { String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self) }
    private static func canonical(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    init() throws {
        func make(in parent: String) -> String? {
            var template = Array((parent + "/" + Self.prefix + "XXXXXXXX").utf8CString)
            return mkdtemp(&template) == nil ? nil : Self.text(template)
        }
        let name = "/" + Self.prefix + "XXXXXXXX/s"
        let isShort = Self.parent.utf8.count + name.utf8.count <= UnixSocket.longestPath
        // In /private/tmp the folder is this user's and mode 0700 too, and others can neither rename nor remove it.
        guard let path = make(in: isShort ? Self.parent : "/private/tmp") else { throw UnixSocket.failure("make a folder for the agent connection") }
        self.path = path
    }
    /// The folder an app that crashed left, by the socket its connection file names. nil for any place where a listener does not make one.
    init?(leftBy file: ConnectionFile) {
        guard file.socket.hasSuffix("/s") else { return nil }
        let folder = String(file.socket.dropLast(2)), name = (folder as NSString).lastPathComponent
        guard folder == Self.parent + "/" + name, name.hasPrefix(Self.prefix) else { return nil }
        path = folder
    }
    /// Only the socket, and the folder if that was all.
    func remove() {
        unlink(socket)
        rmdir(path)
    }
}
