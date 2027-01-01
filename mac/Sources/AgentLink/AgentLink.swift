import Foundation
import ImageFlowBookCore

/// A helper's end of the connection to the app. It reads the connection file again for every call, so that turning access off and on, or starting the app again,
/// needs nothing of the agent.
public actor AgentLink {
    private final class Connection: Sendable {
        let file: ConnectionFile, channel: LineChannel
        init(_ file: ConnectionFile, _ channel: LineChannel) { (self.file, self.channel) = (file, channel) }
    }
    private let path: String, version: String, limits: AgentLimits
    public private(set) var tools: ServedTools
    /// The app serves other tools than the ones that were listed so far.
    private let onTools: @Sendable () async -> Void
    /// There is a new connection: files of the app beside the helper may be new too.
    private let onConnection: @Sendable () async -> Void

    private var connection: Connection?
    private var connecting: Task<Void, any Error>?
    /// Takes what the app sends. It does not keep the link, which closes the connection when nobody has it any more.
    private var reading: Task<Void, Never>?
    private var waiting: [String: CheckedContinuation<Record, any Error>] = [:]
    /// The answer to `hello`, which has no id.
    private static let greeting = ""

    public init(connectionFile path: String, version: String, tools: ServedTools, limits: AgentLimits = AgentLimits(),
                onTools: @escaping @Sendable () async -> Void = {}, onConnection: @escaping @Sendable () async -> Void = {}) {
        (self.path, self.version, self.tools, self.limits, self.onTools, self.onConnection) = (path, version, tools, limits, onTools, onConnection)
    }
    deinit {
        reading?.cancel()
        connection?.channel.close()
    }

    /// `client`: the name of the agent's program, which the app shows.
    public func connect(as client: String) async throws {
        let file: ConnectionFile
        do { file = try ConnectionFile.read(path) } catch { close(); throw error }
        if let connection, connection.file == file, let connecting { return try await connecting.value }
        close()
        guard let socket = UnixSocket.connect(to: file.socket) else {
            throw LinkError("CONNECTION_UNAVAILABLE", "ImageFlow is not accepting agents. Open ImageFlow and turn on agent access again.")
        }
        let channel = LineChannel(socket, longestLine: limits.responseBytes, longestReply: limits.requestBytes, stall: limits.stall), new = Connection(file, channel)
        let (lines, source) = AsyncStream<[UInt8]?>.makeStream()
        channel.start(line: { source.yield($0); return true }, broken: { source.yield(nil) }, closed: { source.finish() })
        connection = new
        reading = Task { [weak self] in
            for await line in lines { await self?.take(line, from: new) }
            await self?.end(new, LinkError.closed)
        }
        let task = Task { try await self.greet(new, as: client) }
        connecting = task
        try await task.value
    }
    private func greet(_ new: Connection, as client: String) async throws {
        let name = String(client.unicodeScalars.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        let hello = LinkText.bytes([("type", LinkText.text("hello")), ("token", LinkText.text(new.file.token)), ("name", LinkText.text(name.isEmpty ? "MCP client" : name))])
        do { _ = try await ask(new, Self.greeting, hello, within: limits.handshake) } catch let problem as LinkError {
            end(new, problem)
            throw problem.code == LinkError.timedOut.code ? LinkError("CONNECTION_TIMEOUT", "ImageFlow did not accept the local connection.") : problem
        }
        // Which version this is, and which tools the app serves: before the first call, which so names its tool as the app does.
        let arguments: Value = .record(Record([("bridge", LinkText.text(version)), ("formerNames", .bool(true))]))
        do {
            let catalog = try await call(new, ServedTools.catalogCall, arguments, within: limits.handshake)
            if tools.adopt(catalog) { await onTools() }
        } catch let problem as LinkError where problem.code == "INVALID_TOOL_ARGUMENTS" { _ = tools.adopt(nil) } catch {}
        await onConnection()
    }

    /// Calls a tool by a name it has now or had in a beta.
    public func call(_ tool: String, _ arguments: Value, as client: String) async throws -> Record {
        try await connect(as: client)
        guard let connection else { throw LinkError.closed }
        return try await call(connection, tools.nameForApp(tool), arguments, within: limits.call)
    }
    private func call(_ connection: Connection, _ tool: String, _ arguments: Value, within limit: TimeInterval) async throws -> Record {
        let id = UUID().uuidString.lowercased()
        let message = LinkText.bytes([("type", LinkText.text("call")), ("id", LinkText.text(id)), ("name", LinkText.text(tool)), ("args", arguments)])
        return try await ask(connection, id, message, within: limit)
    }

    /// Sends a message and waits for its answer. The app is told when nobody waits any more.
    private func ask(_ connection: Connection, _ id: String, _ message: [UInt8], within limit: TimeInterval) async throws -> Record {
        let timer = Task {
            try await Task.sleep(for: .seconds(limit))
            self.giveUp(id, of: connection, .timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard self.connection === connection else { return continuation.resume(throwing: LinkError.closed) }
                waiting[id] = continuation
                do { try connection.channel.send(message) } catch { waiting.removeValue(forKey: id)?.resume(throwing: error) }
            }
        } onCancel: { Task { await self.giveUp(id, of: connection, .cancelled) } }
    }
    private func giveUp(_ id: String, of connection: Connection, _ problem: LinkError) {
        guard self.connection === connection, let continuation = waiting.removeValue(forKey: id) else { return }
        if id != Self.greeting {
            do { try connection.channel.send(LinkText.bytes([("type", LinkText.text("cancel")), ("id", LinkText.text(id))])) } catch { connection.channel.close() }
        }
        continuation.resume(throwing: problem)
    }

    private func take(_ line: [UInt8]?, from connection: Connection) {
        guard self.connection === connection else { return }
        guard let line else { return end(connection, .tooLarge) }
        let unreadable = LinkError("INVALID_RESPONSE", "ImageFlow returned an invalid connection message.")
        guard let message = (try? JSONParser.parse(line, replacingHalfCharacters: true))?.object else { return end(connection, unreadable) }
        let id = message.string("id")
        switch message.string("type") {
        case "ready": waiting.removeValue(forKey: Self.greeting)?.resume(returning: Record())
        case "result":
            guard let id, let result = message.object("result") else { return end(connection, unreadable) }
            waiting.removeValue(forKey: id)?.resume(returning: Record(result))
        case "error":
            guard let error = message.object("error"), let code = error.string("code"), let text = error.string("message") else { return end(connection, unreadable) }
            let problem = LinkError(ToolReply.code(code), text)
            guard let id else { return end(connection, problem) }
            waiting.removeValue(forKey: id)?.resume(throwing: problem)
        default: end(connection, unreadable)
        }
    }
    private func end(_ connection: Connection, _ problem: LinkError) {
        connection.channel.close()
        guard self.connection === connection else { return }
        reading?.cancel()
        (self.connection, connecting, reading) = (nil, nil, nil)
        let left = waiting.values
        waiting = [:]
        for continuation in left { continuation.resume(throwing: problem) }
    }
    public func close() { if let connection { end(connection, .closed) } }
}
