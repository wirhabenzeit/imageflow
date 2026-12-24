import Darwin
import Foundation
import ImageFlowBookCore

/// `mcp-connection.json`, by which a helper finds the running app: the socket, and the token of this run of it. The format and the place are
/// the Electron app's, so helpers of either app find either. It is there only while agent access is on, and only its owner can read it.
public struct ConnectionFile: Equatable, Sendable {
    public let socket: String
    /// 32 random bytes in hexadecimal.
    public let token: String

    static func newToken() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<32).map { _ in
            let byte = UInt8.random(in: .min ... .max, using: &random)
            return String(format: "%02x", byte)
        }.joined()
    }

    /// For a helper, which sends the token to whoever listens at the socket: only from a private file of this user.
    public static func read(_ path: String) throws -> ConnectionFile {
        let unavailable = LinkError("CONNECTION_UNAVAILABLE", "ImageFlow is not accepting agents: it is not running, or agent access is off. Open ImageFlow and turn on Agent access in Settings → Agents.")
        guard let (status, bytes) = contents(path) else { throw unavailable }
        guard status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid(), status.st_mode & 0o077 == 0, let bytes else {
            throw LinkError("CONNECTION_DESCRIPTOR_INVALID", "The ImageFlow connection file must be a private regular file. In ImageFlow, turn agent access off and on again.")
        }
        guard let file = ConnectionFile(bytes) else { throw unavailable }
        return file
    }
    /// Whatever its permissions are, for the app, which only looks whether another one is listening.
    static func found(at path: String) -> ConnectionFile? { contents(path)?.bytes.flatMap(ConnectionFile.init) }

    init(socket: String, token: String) { (self.socket, self.token) = (socket, token) }
    init?(_ bytes: [UInt8]) {
        guard let object = try? JSONParser.parse(bytes).object, object.count == 2, let socket = object.string("socket"), let token = object.string("token") else { return nil }
        guard socket.hasPrefix("/"), socket.utf8.count <= UnixSocket.longestPath, !socket.utf8.contains(0) else { return nil }
        let digits = Set("0123456789abcdef".utf8)
        guard token.utf8.count == 64, token.utf8.allSatisfy(digits.contains) else { return nil }
        self.init(socket: socket, token: token)
    }
    var bytes: [UInt8] {
        let record: Record = Record([("socket", .text(ExactString(socket))), ("token", .text(ExactString(token)))])
        return JSONText.compact(.record(record)) + [UInt8(ascii: "\n")]
    }

    /// Puts it in the place of an older one, whole or not at all. A link at `path` is replaced and not followed.
    func write(to path: String) throws {
        let staging = path + "." + UUID().uuidString.lowercased()
        let file = open(staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw UnixSocket.failure("write the agent connection file") }
        let bytes = bytes
        let isWritten = bytes.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) } == bytes.count
        close(file)
        guard isWritten, rename(staging, path) == 0 else {
            let problem = UnixSocket.failure("write the agent connection file")
            unlink(staging)
            throw problem
        }
    }
    /// Removes the file if it is still this one, and not that of an app started since.
    func remove(from path: String) { if Self.found(at: path) == self { unlink(path) } }

    /// `bytes` is nil for what is no small file.
    private static func contents(_ path: String) -> (status: stat, bytes: [UInt8]?)? {
        // Without O_NONBLOCK a pipe in its place would hold up whoever reads.
        let file = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var status = stat()
        guard fstat(file, &status) == 0 else { return nil }
        guard status.st_mode & S_IFMT == S_IFREG, status.st_size <= 4096 else { return (status, nil) }
        var bytes = [UInt8](repeating: 0, count: 4097)
        let count = Darwin.read(file, &bytes, bytes.count)
        guard count >= 0, count <= 4096 else { return (status, nil) }
        return (status, Array(bytes[..<count]))
    }
}
