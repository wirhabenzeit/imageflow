#if os(macOS)
import CryptoKit
import Foundation
import ImageFlowConcurrency
import Network
import Synchronization

// The loopback bridge to the ImageFlow plugin in Lightroom Classic (ADR 0011, section 5), as desktop/lightroom/bridge.ts
// serves it: the plugin can only make requests, so it is the client. It reads the port and token from a file only this
// user can read, says hello with its catalog, long-polls for jobs, posts their results, and posts photos that changed and
// photos the user sends. The protocol is the installed plugin's and does not change.
//
// What keeps others out: the listener is bound to 127.0.0.1, every request needs the token of this run and the exact
// host name (a web page that rebinds a name to 127.0.0.1 sends its own), there is no CORS, and bodies are bounded.

/// The connected plugin and the catalog it has open.
public struct LightroomPlugin: Equatable, Sendable {
    public var catalog: String
    public var catalogName: String?
    public var version: String
    public var lightroom: String?

    /// Whether the plugin is at least this version; false for a version that cannot be read.
    func isAtLeast(_ wanted: String) -> Bool {
        func parts(_ text: String) -> (numbers: [Int], release: Bool)? {
            let main = text.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            let numbers = main[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard numbers.count == 3, !numbers.contains(nil) else { return nil }
            return (numbers.compactMap { $0 }, main.count == 1)
        }
        guard let mine = parts(version), let other = parts(wanted) else { return false }
        return mine.numbers == other.numbers ? mine.release : other.numbers.lexicographicallyPrecedes(mine.numbers)
    }
}

/// The photos of File → Plug-in Extras → Send to ImageFlow.
public struct LightroomSent: Equatable, Sendable {
    public struct Photo: Equatable, Sendable { public var uuid: String; public var name: String? }
    public var catalog: String
    public var photos: [Photo]
}

public enum LightroomError: LocalizedError, Equatable {
    /// The plugin is not there, or went away before it answered.
    case offline(String)
    case timedOut
    /// The plugin said the job failed, or answered something unreadable.
    case failed(String)

    static let notConnected = LightroomError.offline("Lightroom Classic is not running, or the ImageFlow plugin is not connected.")
    public var errorDescription: String? {
        switch self {
        case .offline(let text), .failed(let text): return text
        case .timedOut: return "Lightroom Classic did not answer in time."
        }
    }
}

enum LightroomEvent: Equatable, Sendable {
    /// Connected, gone, or another catalog: `plugin` says which.
    case connection
    case changed([String])
    case sent(LightroomSent)
}

/// The actor runs on a queue of its own, on which the system calls it as well, and which its connections share. What others may read at any time is copied to `shownPlugin`.
actor LightroomListener {
    struct Options: Sendable {
        /// The file the plugin reads: `~/Library/Application Support/ImageFlow/lightroom-bridge.json` in the app.
        var file: URL
        /// This app's version, which the plugin may show.
        var version: String
        /// How long a poll without a job is held.
        var hold: TimeInterval = 25
        /// How long the plugin may be silent between polls.
        var grace: TimeInterval = 10
        /// How long after a poll broke off, as it may just poll again.
        var closeGrace: TimeInterval = 3
        /// How long a connection may be open without a request.
        var idle: TimeInterval = 10
        /// Before a listener that failed is started again; doubled each time, up to a minute.
        var restart: TimeInterval = 1
        var maximumBody = 4 * 1024 * 1024
        var tick: TimeInterval = 1
        /// The time the plugin's grace is measured with; a test has its own.
        var now: @Sendable () -> Date = { Date() }
    }

    private struct Job { let id: String; let type: String; let payload: [String: PictureJSON]; var session: String?; let done: (Result<PictureJSON, Error>) -> Void }
    private struct Poll { let id: UUID; let connection: LightroomConnectionHandler }

    private let options: Options
    private let queue = DispatchSerialQueue(label: "imageflow.lightroom")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    // Listeners are called here, in order, so that they may ask the listener again.
    private let events = DispatchQueue(label: "imageflow.lightroom.events")
    private var listener: NWListener?
    private var isWanted = false
    private var restarts = 0
    private var token = ""
    private var port: UInt16 = 0
    private var session: String?
    private var current: LightroomPlugin? { didSet { let now = current; shownPlugin.withLock { $0 = now } } }
    private var poll: Poll?
    private var deadline = Date.distantPast
    private var timer: Task<Void, Never>?
    private var waiting: [Job] = []
    private var taken: [String: Job] = [:]
    private var tracked: [UUID: Set<String>] = [:]
    private var watched: [String] = []
    private var connections: [ObjectIdentifier: LightroomConnectionHandler] = [:]
    private var subscribers: [UUID: @Sendable (LightroomEvent) -> Void] = [:]
    private let shownPlugin = Mutex<LightroomPlugin?>(nil)

    init(_ options: Options) { self.options = options }
    deinit { listener?.cancel(); timer?.cancel() }

    /// At once, for those who cannot wait as a task does.
    private nonisolated func now<Answer: Sendable>(_ work: (isolated LightroomListener) -> Answer) -> Answer { queue.sync { assumeIsolated(work) } }
    /// In the order in which it is called, which tasks do not keep.
    private nonisolated func later(_ work: @escaping @Sendable (isolated LightroomListener) -> Void) { queue.async { self.assumeIsolated(work) } }

    /// The connected plugin, or nil.
    nonisolated var plugin: LightroomPlugin? { shownPlugin.withLock { $0 } }
    /// The photos the plugin is asked to watch.
    nonisolated var watchedPhotos: [String] { now { $0.watched } }
    /// Whether a poll is held now.
    nonisolated var isHolding: Bool { now { $0.poll != nil } }

    // MARK: Start and stop

    func start() async throws {
        isWanted = true
        try await listen()
    }

    /// What the state handler calls when a listener that ran fails, as after a change of the network stack: nobody reaches
    /// it any more, so the plugin gets another port and token. Internal for the tests.
    nonisolated func failed(_ failed: NWListener? = nil) {
        later { this in
            guard let own = this.listener, failed == nil || failed === own else { return }
            this.shut(.offline("The connection to Lightroom Classic failed."))
            this.restart()
        }
    }

    private func restart() {
        guard isWanted else { return }
        let wait = min(60, options.restart * pow(2, Double(min(restarts, 10))))
        restarts += 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.listenAgain()
        }
    }
    private func listenAgain() async {
        guard isWanted, listener == nil else { return }
        do { try await listen() } catch { restart() }
    }

    private func listen() async throws {
        let parameters = NWParameters.tcp
        // Only loopback, never a wildcard address; the system picks the port.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            // The first state that says whether the listener runs.
            let start = Once(continuation)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let listener else { return }
                switch state {
                case .ready: start.resume(with: .success(listener.port?.rawValue ?? 0))
                case .failed(let error), .waiting(let error): start.resume(with: .failure(error)); listener.cancel(); self?.failed(listener)
                case .cancelled: start.resume(with: .failure(CancellationError()))
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.assumeIsolated { $0.accept(connection) } }
            listener.start(queue: queue)
        }
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { listener.cancel(); throw LightroomError.failed("No random token could be made.") }
        let token = Data(random).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard self.listener == nil, isWanted else { listener.cancel(); return }
        self.listener = listener; self.port = port; self.token = token
        timer = Task { [weak self, tick = options.tick] in
            while (try? await Task.sleep(for: .seconds(tick))) != nil { await self?.checkAlive() }
        }
        do {
            try await offMain { [options] in
                try Self.write(["port": .number(Double(port)), "token": .string(token), "pid": .number(Double(getpid())), "version": .string(options.version)], to: options.file)
            }
        } catch {
            shut(.offline("ImageFlow is closing."))
            throw error
        }
        // Stopped or failed while the file was written.
        if self.token != token { removeFile(token) }
    }

    /// Ends the connection and removes the file, unless another run of ImageFlow has written its own.
    func stop() {
        isWanted = false
        shut(.offline("ImageFlow is closing."))
    }

    /// The same for an app that is ending, which waits for nothing: done when this returns.
    nonisolated func stopNow() { now { $0.stop() } }

    private func shut(_ error: LightroomError) {
        timer?.cancel(); timer = nil
        disconnect(error)
        listener?.cancel(); listener = nil
        // What was just answered still goes out.
        for connection in connections.values { connection.finish() }
        connections = [:]
        removeFile(token)
        token = ""
    }
    private func removeFile(_ token: String) {
        if !token.isEmpty, let data = try? Data(contentsOf: options.file), let file = try? PictureJSON(parsing: data), file["token"]?.string == token { unlink(options.file.path) }
    }

    /// Writes the bridge file so that nobody else can read it, not even for a moment, and never half.
    static func write(_ contents: [String: PictureJSON], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try PictureJSON.object(contents).data() + Data("\n".utf8)
        let temporary = file.path + "." + UUID().uuidString.lowercased() + ".tmp"
        func failure() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard handle >= 0 else { throw failure() }
        let written = fchmod(handle, 0o600) == 0 && data.withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) } == data.count && fsync(handle) == 0
        let error = failure()
        close(handle)
        guard written else { unlink(temporary); throw error }
        guard rename(temporary, file.path) == 0 else { let error = failure(); unlink(temporary); throw error }
        var info = stat()
        guard stat(file.path, &info) == 0, info.st_mode & 0o077 == 0 else { unlink(file.path); throw LightroomError.failed("The Lightroom bridge file is readable by others.") }
    }

    // MARK: What the app asks

    nonisolated func subscribe(_ report: @escaping @Sendable (LightroomEvent) -> Void) -> PictureWatch {
        let id = UUID()
        now { $0.subscribers[id] = report }
        return PictureWatch { [weak self] in self?.later { $0.subscribers[id] = nil } }
    }
    private func emit(_ event: LightroomEvent) {
        let subscribers = Array(subscribers.values)
        events.async { for report in subscribers { report(event) } }
    }

    /// The photos one owner wants watched, replacing its earlier ones; the plugin polls the union of all owners'.
    nonisolated func track(_ uuids: [String], for owner: UUID) { later { $0.watch(uuids, for: owner) } }
    private func watch(_ uuids: [String], for owner: UUID) {
        if uuids.isEmpty { tracked[owner] = nil } else { tracked[owner] = Set(uuids.filter(PictureLocator.isLightroomIdentifier)) }
        let next = tracked.values.reduce(into: Set<String>()) { $0.formUnion($1) }.sorted()
        guard next != watched else { return }
        watched = next
        // Only the latest list counts: one not taken yet is replaced.
        waiting.removeAll { $0.type == "watch" }
        if current != nil {
            // Its timeout is the session's: nobody waits for the answer.
            waiting.append(Job(id: UUID().uuidString.lowercased(), type: "watch", payload: ["uuids": .array(next.map(PictureJSON.string))], done: { _ in }))
            deliverJobs()
        }
    }

    /// Runs a job in the plugin. Fails with `.offline` when the plugin is not there or goes away, and with `.timedOut`.
    func request(_ type: String, _ payload: [String: PictureJSON] = [:], timeout: TimeInterval = 60) async throws -> PictureJSON {
        let id = UUID().uuidString.lowercased()
        return try await withTaskCancellationHandler {
            // One cancelled later finds the job there: `end` runs on the actor, after this.
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<PictureJSON, Error>) in
                guard current != nil else { return continuation.resume(throwing: LightroomError.notConnected) }
                // Every way a job ends takes it out of the lists first, so it ends once.
                waiting.append(Job(id: id, type: type, payload: payload, done: { continuation.resume(with: $0) }))
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.assumeIsolated { $0.end(id, .failure(LightroomError.timedOut)) } }
                deliverJobs()
            }
        } onCancel: { Task { await end(id, .failure(CancellationError())) } }
    }

    private func end(_ id: String, _ result: Result<PictureJSON, Error>) {
        if let job = taken.removeValue(forKey: id) { job.done(result) }
        else if let at = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: at).done(result) }
    }

    // MARK: The connection to the plugin

    private func disconnect(_ error: LightroomError) {
        let was = current != nil
        current = nil
        session = nil
        answerPoll()
        let jobs = waiting + taken.values
        waiting = []; taken = [:]
        for job in jobs { job.done(.failure(error)) }
        if was { emit(.connection) }
    }

    private func answerPoll(_ jobs: [PictureJSON] = []) {
        guard let poll else { return }
        self.poll = nil
        poll.connection.answer(200, .object(["jobs": .array(jobs)]))
    }

    private func checkAlive() {
        if current != nil, options.now() > deadline { disconnect(.offline("Lightroom Classic stopped responding.")) }
        // A request that stalls is cut off.
        for connection in connections.values { connection.checkStalled(idle: options.idle, limit: options.hold + 30) }
    }

    private func deliverJobs() {
        guard poll != nil, !waiting.isEmpty else { return }
        let jobs = waiting
        waiting = []
        for var job in jobs {
            job.session = session
            taken[job.id] = job
            // Nobody waits for this one's answer, so it is not kept for it.
            if job.type == "watch" { taken[job.id] = nil }
        }
        deadline = options.now().addingTimeInterval(options.grace)
        answerPoll(jobs.map { job in .object(job.payload.merging(["id": .string(job.id), "type": .string(job.type)]) { $1 }) })
    }

    // MARK: Requests

    private func accept(_ connection: NWConnection) {
        guard listener != nil, connections.count < 64 else { return connection.cancel() }
        let handler = LightroomConnectionHandler(connection, queue: queue, maximumBody: options.maximumBody, listener: self)
        connections[ObjectIdentifier(handler)] = handler
        handler.start()
    }
    fileprivate func closed(_ handler: LightroomConnectionHandler) {
        connections[ObjectIdentifier(handler)] = nil
        // The poll broke off: Lightroom quit, or it is about to poll again.
        if poll?.connection === handler { poll = nil; deadline = options.now().addingTimeInterval(options.closeGrace) }
    }

    /// Decided from the head alone, before a body is read.
    fileprivate func refusal(of head: HTTPHead) -> (Int, String)? {
        guard head.headers["host"] == "127.0.0.1:\(port)" else { return (421, "Wrong host.") }
        guard !token.isEmpty, let sent = head.headers["authorization"], sent.hasPrefix("Bearer "),
              // Digests compare in the same time whatever was sent.
              SHA256.hash(data: Data(sent.dropFirst(7).utf8)) == SHA256.hash(data: Data(token.utf8)) else { return (401, "Unauthorized.") }
        return nil
    }

    fileprivate func handle(_ head: HTTPHead, _ data: Data, _ connection: LightroomConnectionHandler) {
        func answer(_ status: Int, _ fields: [String: PictureJSON] = [:]) { connection.answer(status, .object(fields)) }
        func refuse(_ status: Int, _ error: String) { answer(status, ["error": .string(error)]) }
        var body: [String: PictureJSON] = [:]
        if head.method == "POST", !data.isEmpty {
            guard let json = try? PictureJSON(parsing: data) else { return refuse(400, "Invalid JSON.") }
            guard let object = json.object else { return refuse(400, "Expected an object.") }
            body = object
        }
        let url = URLComponents(string: head.target)
        let route = head.method + " " + (url?.path ?? "")
        if route == "POST /lightroom/hello" { return hello(body, connection) }
        let named = head.method == "GET" ? url?.queryItems?.first { $0.name == "session" }?.value : body["session"]?.string
        guard let session, named == session else { return refuse(409, "Say hello first.") }
        // A request says that the plugin is there, whatever becomes of it.
        deadline = max(deadline, options.now().addingTimeInterval(options.grace))
        switch route {
        case "GET /lightroom/jobs": hold(connection)
        case "POST /lightroom/results":
            // A result of a job that timed out or was cancelled is no error of the plugin's.
            guard let id = body["job"]?.string, let job = taken[id], job.session == session else { return answer(200, ["ignored": .bool(true)]) }
            if body["ok"] == .bool(true) { end(id, .success(body["result"] ?? .null)) }
            else { end(id, .failure(LightroomError.failed("Lightroom Classic: " + (Self.short(body["error"], 500) ?? "the job failed.")))) }
            answer(200)
        case "POST /lightroom/changes":
            let uuids = (body["uuids"]?.array ?? []).compactMap(\.string).filter(PictureLocator.isLightroomIdentifier).prefix(10_000)
            answer(200)
            if !uuids.isEmpty { emit(.changed(Array(uuids))) }
        case "POST /lightroom/send":
            let photos = (body["photos"]?.array ?? []).compactMap { photo -> LightroomSent.Photo? in
                guard let uuid = photo["uuid"]?.string, PictureLocator.isLightroomIdentifier(uuid) else { return nil }
                return .init(uuid: uuid, name: Self.short(photo["name"], 255).flatMap { $0.isEmpty ? nil : $0 })
            }.prefix(5000)
            guard let catalog = body["catalog"]?.string, catalog == current?.catalog, !photos.isEmpty else { return refuse(400, "Send names the open catalog and its photos.") }
            // Answered at once: importing them, and any question that asks, is the app's.
            answer(202, ["accepted": .number(Double(photos.count))])
            emit(.sent(LightroomSent(catalog: catalog, photos: Array(photos))))
        case "POST /lightroom/bye":
            disconnect(.offline("Lightroom Classic quit."))
            answer(200)
        default: refuse(404, "Not found.")
        }
    }

    private static func short(_ value: PictureJSON?, _ length: Int) -> String? {
        value?.string.flatMap { $0.utf16.count <= length && !$0.unicodeScalars.contains { $0.value < 0x20 } ? $0 : nil }
    }

    private func hello(_ body: [String: PictureJSON], _ connection: LightroomConnectionHandler) {
        guard let catalog = body["catalog"]?["id"]?.string, PictureLocator.isLightroomIdentifier(catalog),
              let version = Self.short(body["plugin"]?["version"], 40), !version.isEmpty else {
            return connection.answer(400, .object(["error": .string("A hello names the catalog and the plugin version.")]))
        }
        let before = current
        restarts = 0
        // The plugin said hello again, after a sleep or a poll that failed: it answers nothing of the old session. The same
        // catalog is asked once more, within the time each job has; in another one the photos mean nothing.
        let lost = Array(taken.values)
        taken = [:]
        if before?.catalog == catalog { waiting = lost.map { var job = $0; job.session = nil; return job } + waiting }
        else { for job in lost { job.done(.failure(LightroomError.offline("Another Lightroom catalog was opened."))) } }
        answerPoll()
        // The hello carries the list itself.
        waiting.removeAll { $0.type == "watch" }
        let session = UUID().uuidString.lowercased()
        self.session = session
        current = LightroomPlugin(catalog: catalog, catalogName: Self.short(body["catalog"]?["name"], 255), version: version, lightroom: Self.short(body["lightroom"], 80))
        deadline = options.now().addingTimeInterval(options.grace)
        connection.answer(200, .object(["session": .string(session), "hold": .number(options.hold.rounded()), "watch": .array(watched.map(PictureJSON.string)), "imageflow": .string(options.version)]))
        if before?.catalog != catalog || before?.version != version { emit(.connection) }
    }

    private func hold(_ connection: LightroomConnectionHandler) {
        // One poll at a time: an older one is answered empty.
        answerPoll()
        let id = UUID()
        poll = Poll(id: id, connection: connection)
        deadline = .distantFuture
        queue.asyncAfter(deadline: .now() + options.hold) { [weak self] in self?.assumeIsolated { $0.letGo(id) } }
        deliverJobs()
    }
    private func letGo(_ held: UUID) {
        guard poll?.id == held else { return }
        deadline = options.now().addingTimeInterval(options.grace)
        answerPoll()
    }
}

struct HTTPHead {
    var method = ""
    var target = ""
    /// By lower-case name; a repeated header's values are joined, so a second Host or token never passes.
    var headers: [String: String] = [:]

    init?(_ text: String) {
        var lines = text.components(separatedBy: "\r\n")
        let request = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard request.count == 3, request[2].hasPrefix("HTTP/1."), lines.count <= 50 else { return nil }
        (method, target) = (String(request[0]), String(request[1]))
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), line.first != " ", line.first != "\t" else { return nil }
            let name = line[..<colon].lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { $0 + ", " + value } ?? value
        }
    }
}

/// One HTTP/1.1 connection of the plugin's, on the listener's queue: requests in turn, each answered before the next is read.
/// An actor on the queue of its listener, as the connection is: the two call each other there without a hop.
actor LightroomConnectionHandler {
    private enum Step {
        case head
        case body(HTTPHead, length: Int, refused: (Int, String)?)
        case chunks(HTTPHead, Data, refused: (Int, String)?)
        /// Handed over, and waiting for the answer.
        case answering(close: Bool)
        /// Answered for the last time: what still comes is not read.
        case ended
    }

    private weak var listener: LightroomListener?
    private let connection: NWConnection
    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private let maximumBody: Int
    private var buffer = Data()
    private var step = Step.head
    private var isClosed = false
    // When the request being read began, or else when waiting for one did; nil while a request is handled.
    private var since: Date? = Date()

    init(_ connection: NWConnection, queue: DispatchSerialQueue, maximumBody: Int, listener: LightroomListener) {
        self.connection = connection; self.queue = queue; self.maximumBody = maximumBody; self.listener = listener
    }

    // For the listener, which is on the same queue.
    nonisolated func start() { assumeIsolated { $0.open() } }
    nonisolated func answer(_ status: Int, _ body: PictureJSON) { assumeIsolated { $0.send(status, body) } }
    nonisolated func checkStalled(idle: TimeInterval, limit: TimeInterval) { assumeIsolated { $0.closeIfStalled(idle, limit) } }
    nonisolated func finish() { assumeIsolated { $0.closeOnceSent() } }

    private func open() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.assumeIsolated { $0.close() }
            default: break
            }
        }
        connection.start(queue: queue)
        read()
    }

    // Reading goes on while a poll is held, which is how its breaking off is seen.
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, ended, error in
            self?.assumeIsolated { $0.take(data, isLast: ended || error != nil) }
        }
    }
    private func take(_ data: Data?, isLast: Bool) {
        guard !isClosed else { return }
        if let data, !data.isEmpty {
            if case .head = step, buffer.isEmpty { since = Date() }
            buffer.append(data)
            // Far beyond any request, as only a client that sends without waiting for answers gets to.
            guard buffer.count <= maximumBody + 128 * 1024 else { return close() }
            advance()
        }
        if isLast { close() } else { read() }
    }

    private func advance() {
        while !isClosed {
            switch step {
            case .answering, .ended: return
            case .head:
                guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                    if buffer.count > 16 * 1024 { reject(431, "Too large.") }
                    return
                }
                let text = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                buffer = Data(buffer[end.upperBound...])
                guard let head = HTTPHead(text) else { return reject(400, "Not a request.") }
                let refused = refusal(of: head)
                // Nobody's megabytes are read. A small body is, so that the client gets to its answer.
                if let refused, head.headers["transfer-encoding"] != nil || (head.headers["content-length"].flatMap { Int($0) } ?? 0) > 64 * 1024 { return reject(refused.0, refused.1) }
                if let coding = head.headers["transfer-encoding"] {
                    guard coding.lowercased() == "chunked", head.headers["content-length"] == nil else { return reject(400, "Not a request.") }
                    step = .chunks(head, Data(), refused: refused)
                } else {
                    let length = head.headers["content-length"].map { Int($0) ?? -1 } ?? 0
                    guard length >= 0 else { return reject(400, "Not a request.") }
                    guard length <= maximumBody else { return refused.map { reject($0.0, $0.1) } ?? reject(413, "Too large.") }
                    step = .body(head, length: length, refused: refused)
                }
                if head.headers["expect"]?.lowercased() == "100-continue" { connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent) }
            case .body(let head, let length, let refused):
                guard buffer.count >= length else { return }
                let body = Data(buffer.prefix(length))
                buffer = Data(buffer.dropFirst(length))
                hand(head, body, refused)
            case .chunks(let head, var body, let refused):
                guard let line = buffer.range(of: Data("\r\n".utf8)) else { return }
                let size = Int(String(decoding: buffer[buffer.startIndex..<line.lowerBound], as: UTF8.self).split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", radix: 16)
                guard let size, size >= 0, size <= maximumBody, body.count + size <= maximumBody else { return size == nil ? reject(400, "Not a request.") : reject(413, "Too large.") }
                let start = line.upperBound
                guard buffer.distance(from: start, to: buffer.endIndex) >= size + 2 else { return }
                body.append(buffer[start..<start + size])
                buffer = Data(buffer[(start + size + 2)...])
                // No trailers: the plugin sends none.
                if size == 0 { hand(head, body, refused) } else { step = .chunks(head, body, refused: refused) }
            }
        }
    }

    private func refusal(of head: HTTPHead) -> (Int, String)? {
        guard let listener else { return (503, "Closing.") }
        return listener.assumeIsolated { $0.refusal(of: head) }
    }
    private func hand(_ head: HTTPHead, _ body: Data, _ refused: (Int, String)?) {
        since = nil
        step = .answering(close: head.headers["connection"]?.lowercased() == "close")
        if let refused { send(refused.0, .object(["error": .string(refused.1)])) } else { listener?.assumeIsolated { $0.handle(head, body, self) } }
    }

    /// Answers something that cannot be read on, and closes.
    private func reject(_ status: Int, _ error: String) {
        step = .answering(close: true)
        send(status, .object(["error": .string(error)]))
    }

    private func send(_ status: Int, _ body: PictureJSON) {
        guard !isClosed, case .answering(let close) = step else { return }
        let data = (try? body.data()) ?? Data("{}".utf8)
        let reasons = [100: "Continue", 200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 409: "Conflict", 413: "Payload Too Large", 421: "Misdirected Request", 431: "Request Header Fields Too Large", 503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(reasons[status] ?? "Error")\r\ncontent-type: application/json; charset=utf-8\r\ncontent-length: \(data.count)\r\ncache-control: no-store\r\nconnection: \(close ? "close" : "keep-alive")\r\n\r\n"
        step = close ? .ended : .head
        since = Date()
        connection.send(content: Data(head.utf8) + data, completion: .contentProcessed { [weak self] _ in if close { self?.finish() } })
        // What the client sent after this request, once this call is done.
        if !close, !buffer.isEmpty { queue.async { [weak self] in self?.assumeIsolated { $0.advance() } } }
    }

    /// A head has `idle` to come, the first one from when the connection opened and others from the last answer; a body `limit`.
    private func closeIfStalled(_ idle: TimeInterval, _ limit: TimeInterval) {
        guard let since else { return }
        let time = Date().timeIntervalSince(since)
        if case .head = step { if time > idle { close() } } else if time > limit { close() }
    }

    /// Closes once what was sent has gone out.
    private func closeOnceSent() {
        guard !isClosed else { return }
        isClosed = true
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in connection.cancel() })
        listener?.assumeIsolated { $0.closed(self) }
    }
    private func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        listener?.assumeIsolated { $0.closed(self) }
    }
}
#endif
