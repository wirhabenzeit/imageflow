import Foundation
import ImageFlowAgents
import ImageFlowBookCore

/// One attached helper, usually one session of an agent.
public struct AgentClient: Equatable, Sendable {
    public let name: String
    /// Groups what the session does.
    public let session: String
}

/// The app's end of the agent connection: listens at a socket of its own, says in the connection file where, takes calls from helpers that show its token,
/// checks their arguments and hands them on. What is too long is refused before it is read, and what takes too long is given up.
///
/// Who can reach it: the socket is in a folder only this user can enter, the process at the other end has to be this user's, and it has to know the token, which is
/// new each time and only in the connection file.
///
/// The actor runs on a queue of its own, on which the system calls the socket's source. The threads of the connections, and whoever stops it, wait for their turn on that queue.
public actor AgentListener {
    /// Does a call. A `LinkError` it throws is the answer as it is; results with `error` count as failed calls.
    public typealias Answer = @Sendable (AgentCall, AgentClient) async throws -> AgentValue

    private struct Attached: Sendable {
        let id = UUID(), channel: LineChannel
        /// nil until it has shown the token.
        var client: AgentClient?
        /// The version of ImageFlow the helper is from. It says so with its first call; one from an early beta never does.
        var version: String?
        /// Those that have not been answered.
        var calls: [String: Running] = [:]
        init(_ channel: LineChannel) { self.channel = channel }
    }
    /// `number`: of two calls that had the same id, one after the other, each has its own.
    private struct Running: Sendable { let number: Int, task: Task<Void, Never> }

    private let path: String, file: ConnectionFile, folder: SocketFolder, lock: ListenerLock?
    private let contract: AgentContract, version: String?, limits: AgentLimits
    private let onClients: @Sendable ([AgentClient]) -> Void
    private let answer: Answer
    private let listening: DispatchSourceRead
    private let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var attached: [Attached] = []
    private var running = 0, begun = 0
    private var isStopped = false

    /// Listens from now on. `path`: where the connection file goes. Fails with CONNECTION_ALREADY_ENABLED while another app listens by that file; what an app that crashed
    /// left there is replaced. `onClients` is called on a queue of the listener, which it must not wait for.
    public init(connectionFile path: String, contract: AgentContract, version: String? = nil, limits: AgentLimits = AgentLimits(),
                onClients: @escaping @Sendable ([AgentClient]) -> Void = { _ in }, answer: @escaping Answer) throws {
        (self.path, self.contract, self.version, self.limits, self.onClients, self.answer) = (path, contract, version, limits, onClients, answer)
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let isRunning = LinkError("CONNECTION_ALREADY_ENABLED", "Another ImageFlow that is running already accepts agents.")
        switch ListenerLock.take(for: path) {
        case .held(let held): lock = held
        case .byAnother: throw isRunning
        case .unavailable: lock = nil
        }
        let socket: Int32
        do {
            if let previous = ConnectionFile.found(at: path) {
                let left = SocketFolder(leftBy: previous)
                // With the lock, what an app like this one left is from one that is gone. The Electron app has no lock, and refuses while it is busy.
                let patience: TimeInterval = lock != nil && left != nil ? 0 : 1
                if try UnixSocket.isListening(at: previous.socket, patience: patience) { throw isRunning }
                left?.remove()
            }
            folder = try SocketFolder()
        } catch { lock?.release(); throw error }
        file = ConnectionFile(socket: folder.socket, token: ConnectionFile.newToken())
        do { socket = try UnixSocket.listen(at: folder.socket) } catch { folder.remove(); lock?.release(); throw error }
        do { try file.write(to: path) } catch { Darwin.close(socket); folder.remove(); lock?.release(); throw error }
        queue = DispatchSerialQueue(label: "ch.wirhabenzeit.imageflow.agents")
        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        listening = source
        source.setCancelHandler { Darwin.close(socket) }
        source.setEventHandler { [weak self] in
            while let accepted = UnixSocket.accept(socket) {
                guard let self else { Darwin.close(accepted); continue }
                self.assumeIsolated { $0.attach(accepted) }
            }
        }
        source.activate()
    }
    deinit { if !isStopped { Self.close(listening, file, path, folder, lock, attached, onClients) } }

    /// Closes every connection, ends the calls and removes the connection file, before it returns.
    public nonisolated func stop() { now { $0.end() } }
    private func end() {
        guard !isStopped else { return }
        isStopped = true
        Self.close(listening, file, path, folder, lock, attached, onClients)
        attached = []
    }
    private static func close(_ listening: any DispatchSourceRead, _ file: ConnectionFile, _ path: String, _ folder: SocketFolder, _ lock: ListenerLock?, _ attached: [Attached],
                              _ onClients: ([AgentClient]) -> Void) {
        listening.cancel()
        file.remove(from: path)
        folder.remove()
        lock?.release()
        for one in attached { one.channel.close(); giveUp(one) }
        if attached.contains(where: { $0.client != nil }) { onClients([]) }
    }

    /// For those who cannot wait as a task does.
    private nonisolated func now<Answer: Sendable>(_ work: (isolated AgentListener) -> Answer) -> Answer { queue.sync { assumeIsolated(work) } }

    // MARK: - Connections

    private func attach(_ socket: Int32) {
        guard !isStopped, attached.count < limits.clients else { Darwin.close(socket); return }
        let channel = LineChannel(socket, longestLine: limits.greetingBytes, longestReply: limits.responseBytes, stall: limits.stall), one = Attached(channel), id = one.id
        attached.append(one)
        queue.asyncAfter(deadline: .now() + limits.handshake) { [weak self] in self?.assumeIsolated { $0.expectClient(id) } }
        channel.start(line: { [weak self] line in
            // Read here, where a long one holds up nobody else.
            let request = Result { try LinkRequest(line) }
            return self?.now { $0.take(request, from: id) } ?? false
        }, broken: { [weak self] in
            self?.now { $0.refuse(id, .tooLarge) }
        }, closed: { [weak self] in
            guard let self else { return }
            Task { await self.detach(id) }
        })
    }
    private func place(of id: UUID) -> Int? { attached.firstIndex { $0.id == id } }
    private func expectClient(_ id: UUID) { if let at = place(of: id), attached[at].client == nil { attached[at].channel.close() } }
    private func detach(_ id: UUID) {
        guard let at = place(of: id) else { return }
        let one = attached.remove(at: at)
        Self.giveUp(one)
        if one.client != nil { onClients(attached.compactMap(\.client)) }
    }
    private static func giveUp(_ one: Attached) { for call in one.calls.values { call.task.cancel() } }
    /// Says why, and closes the connection.
    private func refuse(_ id: UUID, _ problem: LinkError) { if let at = place(of: id) { refuse(attached[at], problem) } }
    private func refuse(_ one: Attached, _ problem: LinkError) {
        try? one.channel.send(LinkText.failure(nil, problem))
        one.channel.end()
    }

    // MARK: - Messages

    /// Says whether to go on reading.
    private func take(_ request: Result<LinkRequest, any Error>, from client: UUID) -> Bool {
        guard !isStopped, let at = place(of: client) else { return false }
        let one = attached[at]
        guard one.client != nil else { return greet(request, at) }
        switch request {
        case .failure(let problem): refuse(one, problem as? LinkError ?? LinkRequest.invalid); return false
        case .success(.hello): refuse(one, LinkRequest.invalid); return false
        case .success(.cancel(let id)): finish(id, of: client, with: .cancelled)
        case .success(.refused(let id, let problem)): if isFree(id, one) { fail(id, of: one, problem) }
        case .success(.call(let id, let name, let arguments)): if isFree(id, one) { call(id, name, arguments, at) }
        }
        return true
    }
    private func greet(_ request: Result<LinkRequest, any Error>, _ at: Int) -> Bool {
        let one = attached[at]
        guard case .success(.hello(let token, let name)) = request, Self.isSame(token, file.token) else {
            refuse(one, LinkError("CONNECTION_UNAUTHORIZED", "This ImageFlow connection is no longer authorized. In ImageFlow, turn agent access off and on again."))
            return false
        }
        attached[at].client = AgentClient(name: name, session: one.id.uuidString.lowercased())
        one.channel.longestLine = limits.requestBytes
        try? one.channel.send(LinkText.ready)
        onClients(attached.compactMap(\.client))
        return true
    }
    /// Takes as long wherever they differ.
    private static func isSame(_ given: String, _ token: String) -> Bool {
        let given = Array(given.utf8), token = Array(token.utf8)
        return given.count == token.count && timingsafe_bcmp(given, token, token.count) == 0
    }

    private func isFree(_ id: String, _ one: Attached) -> Bool {
        if one.calls[id] != nil { fail(id, of: one, LinkError("DUPLICATE_REQUEST", "This request is already running.")); return false }
        guard one.calls.count >= limits.callsPerClient else { return true }
        let most = String(limits.callsPerClient)
        fail(id, of: one, LinkError("CONNECTION_BUSY", "At most " + most + " ImageFlow requests run at once per connection, and " + most + " are running. Wait for one to finish, then send this request again."))
        return false
    }
    private func fail(_ id: String, of one: Attached, _ problem: LinkError) { try? one.channel.send(LinkText.failure(id, problem)) }

    private func call(_ id: String, _ name: String, _ arguments: JSON?, _ at: Int) {
        let one = attached[at]
        if name == ServedTools.catalogCall {
            attached[at].version = arguments?.object?.string("bridge").map { String($0.prefix(60)) }
            let resolvesNames = arguments?.object?["formerNames"]?.bool == true
            do { try one.channel.send(LinkText.result(id, ServedTools.catalog(contract, withFormerNames: !resolvesNames))) } catch { fail(id, of: one, .tooLarge) }
            return
        }
        let call: AgentCall
        do { call = try contract.call(name, arguments) } catch {
            let isEmpty = arguments?.object?.isEmpty ?? true, isKnown = AgentTool(rawValue: contract.formerNames[name] ?? name) != nil
            let hint = notice(for: one) ?? (isEmpty && isKnown ? Self.droppedArguments : nil)
            let message = (error as? ArgumentError)?.message ?? "Invalid tool arguments."
            return fail(id, of: one, LinkError("INVALID_TOOL_ARGUMENTS", [message, hint].compactMap { $0 }.joined(separator: "\n")))
        }
        guard running < limits.runningCalls else {
            return fail(id, of: one, LinkError("AUTHORING_QUEUE_FULL", "ImageFlow’s agent work queue is full. Wait for an earlier request to finish, then retry."))
        }
        let client = one.client!, from = one.id, number = begun, notice = Self.startsConversation(call) ? notice(for: one) : nil
        begun += 1
        running += 1
        attached[at].calls[id] = Running(number: number, task: Task { [weak self, answer] in
            let reply = await Self.reply(to: id, notice) { try await answer(call, client) }
            await self?.answered(id, number, of: from, with: reply)
        })
        queue.asyncAfter(deadline: .now() + limits.call) { [weak self] in self?.assumeIsolated { $0.timeIsUp(id, number, of: from) } }
    }
    /// The call, unless it was given up meanwhile: its id may be in use again.
    private func isRunning(_ id: String, _ number: Int, of client: UUID) -> Bool { place(of: client).map { attached[$0].calls[id]?.number == number } ?? false }
    private func timeIsUp(_ id: String, _ number: Int, of client: UUID) { if isRunning(id, number, of: client) { finish(id, of: client, with: .timedOut) } }
    private func answered(_ id: String, _ number: Int, of client: UUID, with reply: [UInt8]) {
        running -= 1
        guard isRunning(id, number, of: client), let at = place(of: client) else { return }
        attached[at].calls[id] = nil
        do { try attached[at].channel.send(reply) } catch { fail(id, of: attached[at], .tooLarge) }
    }
    private static func reply(to id: String, _ notice: String?, _ answer: () async throws -> AgentValue) async -> [UInt8] {
        do {
            let value = try await answer().value
            guard var result = value.record else { throw LinkError("APP_CALL_FAILED", "ImageFlow could not complete the request.") }
            // Not beside an error.
            if let notice, result["error"] == nil {
                let own = result["notice"]?.text?.text
                result.set("notice", LinkText.text([notice, own].compactMap { $0 }.joined(separator: " ")))
            }
            return LinkText.result(id, .record(result))
        } catch is CancellationError { return LinkText.failure(id, .cancelled) } catch let problem as LinkError { return LinkText.failure(id, problem) } catch {
            return LinkText.failure(id, LinkError("APP_CALL_FAILED", error.localizedDescription))
        }
    }
    private func finish(_ id: String, of client: UUID, with problem: LinkError) {
        guard let at = place(of: client), let call = attached[at].calls.removeValue(forKey: id) else { return }
        call.task.cancel()
        fail(id, of: attached[at], problem)
    }

    // MARK: - Helpers of another version

    private static let droppedArguments = "If you did send arguments, your client dropped them because it holds an older list of ImageFlow's tools: start a new conversation, or reconnect the ImageFlow server."
    /// Said where a conversation starts, and not with every reply.
    private static func startsConversation(_ call: AgentCall) -> Bool {
        switch call {
        case .listBooks, .getAuthoringContext: return true
        default: return false
        }
    }
    private func notice(for one: Attached) -> String? {
        guard let version, one.version != version else { return nil }
        let other = one.version.map { "ImageFlow " + $0 } ?? "an earlier version of ImageFlow"
        return "This conversation's ImageFlow connection was started by " + other + ", and ImageFlow " + version
            + " is running now. Its tools and their parameters may be listed as they were then; start a new conversation, or reconnect the ImageFlow server, to get the current ones."
    }
}
