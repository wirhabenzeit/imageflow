import Foundation

/// One operation's parameters; the generated types say what it is called and what answers it.
protocol ServiceRequest: Codable, Equatable {
    associatedtype Reply: Codable, Equatable
    static var operation: String { get }
    /// Whether the request is about one book, and so names it by its handle.
    static var concernsBook: Bool { get }
}

/// Why a request failed: the other side's reason, or that it could not be asked or understood.
struct ServiceFailure: Error, Equatable {
    let message: String
    /// `<domain>:<code>` of the error behind it where it has one (Apple Photos' requests), and the network error an
    /// iCloud download failed with: both ride the reply's error as the service's `photosFailure` reads them.
    var code: String? = nil
    var underlying: String? = nil
    static let unreadable = ServiceFailure(message: "The document service sent an unreadable reply.")
    /// What every request still waiting hears when the service ends by itself (`ServiceChannel.fail(waiting:)`).
    static let stoppedMessage = "The document service stopped."
    /// The request was in the service's hands when it ended: whether it was carried out is not known.
    var isServiceStop: Bool { message == Self.stoppedMessage }
}

/// The app's end of the message channel (src/service-protocol.ts), one JSON message per line. It numbers the app's
/// requests, hands each reply to the request it answers, and answers the service's own requests. It knows nothing of
/// processes or pipes: `write` sends a line and `receive` takes one, on any one thread at a time.
final class ServiceChannel: @unchecked Sendable {
    /// What a received line leads to, for the caller to run on the main thread in the order the lines came.
    typealias Delivery = @MainActor () -> Void
    typealias Completion<R: ServiceRequest> = @MainActor (Result<R.Reply, ServiceFailure>) -> Void

    /// What the service tells the app unasked about the open book.
    var onEvent: (@MainActor (ServiceEvent) -> Void)?

    private let write: (Data) throws -> Void
    private let log: (String) -> Void
    private let lock = NSLock()
    private var lastID = 0
    /// The app's requests awaiting their replies: each decodes the line that answers it.
    private var waiting: [Int: (Data) -> Delivery] = [:]
    /// The handle of the open book, which its `openBook` reply brought.
    private var book: String?
    /// The service's requests: how to answer each operation, and those being answered.
    private var answers: [String: (Data) async throws -> any Encodable] = [:]
    private var answering: [Int: Task<Void, Never>] = [:]

    init(write: @escaping (Data) throws -> Void,
         log: @escaping (String) -> Void = { fputs("Document service channel: \($0)\n", stderr) }) {
        self.write = write
        self.log = log
    }

    // MARK: The app's requests

    /// Sends a request and calls `completion` once with its reply, unless the channel closes first. Returns the
    /// request's ID, which `cancel` takes.
    @discardableResult
    func send<R: ServiceRequest>(_ request: R, then completion: @escaping Completion<R>) -> Int {
        lock.lock()
        lastID += 1
        let id = lastID
        let handle = R.concernsBook ? book : nil
        waiting[id] = { [unowned self] line in self.reply(to: R.self, line, completion) }
        lock.unlock()
        do {
            try send(line: RequestLine(kind: "request", id: id, op: R.operation, book: handle, params: request))
        } catch {
            take(id)
            let failure = ServiceFailure(message: error.localizedDescription)
            Task { @MainActor in completion(.failure(failure)) }
        }
        return id
    }

    /// Asks the service to stop a request in flight; its reply still comes. Nothing happens for any other ID.
    func cancel(_ id: Int) {
        lock.lock()
        let inFlight = waiting[id] != nil
        lock.unlock()
        if inFlight { try? send(line: CancelLine(kind: "cancel", id: id)) }
    }

    private func reply<R: ServiceRequest>(to request: R.Type, _ line: Data, _ completion: @escaping Completion<R>) -> Delivery {
        let result: Result<R.Reply, ServiceFailure>
        do {
            let response = try JSONDecoder().decode(ResponseLine<R.Reply>.self, from: line)
            if let error = response.error {
                result = .failure(ServiceFailure(message: error.message, code: error.code, underlying: error.underlying))
            } else if let value = response.result {
                result = .success(value)
                if let opened = value as? OpenedBook {
                    lock.lock()
                    book = opened.book
                    lock.unlock()
                }
            } else {
                result = .failure(.unreadable)
            }
        } catch {
            log("unreadable reply to \(R.operation): \(error)")
            result = .failure(.unreadable)
        }
        return { completion(result) }
    }

    // MARK: The service's requests

    /// Answers the service's requests for one operation.
    func answer<R: ServiceRequest>(_ request: R.Type, _ handler: @escaping @MainActor (R) async throws -> R.Reply) {
        lock.lock()
        answers[R.operation] = { line in
            let params = try JSONDecoder().decode(RequestLine<R>.self, from: line).params
            return try await handler(params)
        }
        lock.unlock()
    }

    private func respond(_ id: Int, op: String, line: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard answering[id] == nil else { return log("dropped a request under the ID of one still in flight: \(id)") }
        let answer = answers[op]
        answering[id] = Task { [weak self] in
            do {
                guard let answer else { throw ServiceFailure(message: "The app does not know the operation \(op).") }
                let result = try await answer(line)
                self?.finish(id, result: result, error: nil)
            } catch {
                let failure = error as? ServiceFailure
                let message = failure?.message ?? (error is CancellationError ? "Cancelled." : error.localizedDescription)
                self?.finish(id, result: nil, error: ServiceError(message: message, code: failure?.code, underlying: failure?.underlying))
            }
        }
    }

    private struct Answer: Encodable {
        let kind = "response"
        let id: Int
        let result: (any Encodable)?
        let error: ServiceError?

        enum CodingKeys: String, CodingKey { case kind, id, result, error }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(kind, forKey: .kind)
            try container.encode(id, forKey: .id)
            if let result { try result.encode(to: container.superEncoder(forKey: .result)) }
            try container.encodeIfPresent(error, forKey: .error)
        }
    }

    private func finish(_ id: Int, result: (any Encodable)?, error: ServiceError?) {
        lock.lock()
        let open = answering.removeValue(forKey: id) != nil
        lock.unlock()
        guard open else { return }
        do { try send(line: Answer(id: id, result: result, error: error)) }
        catch { log("could not answer the service: \(error.localizedDescription)") }
    }

    // MARK: Lines

    /// What says where a line goes. A field of the wrong type reads as absent, so the ID still finds its request.
    private struct Header: Decodable {
        var kind: String?
        var id: Int?
        var op: String?
        var event: String?
        var book: String?

        enum CodingKeys: String, CodingKey { case kind, id, op, event, book }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            kind = try? values.decode(String.self, forKey: .kind)
            id = try? values.decode(Int.self, forKey: .id)
            op = try? values.decode(String.self, forKey: .op)
            event = try? values.decode(String.self, forKey: .event)
            book = try? values.decode(String.self, forKey: .book)
        }
    }

    /// Takes one line from the service. One that cannot be read fails its own request, or is logged and dropped.
    func receive(_ line: Data) -> Delivery? {
        guard let header = try? JSONDecoder().decode(Header.self, from: line) else {
            // A reply cut short, or with something else written into it, still names its request at its start: that
            // request fails, where it would otherwise wait for good.
            if let id = Self.replyID(inBroken: line), let reply = take(id) { return reply(line) }
            log("dropped a line that is not a message: \(String(decoding: line.prefix(2000), as: UTF8.self))")
            return nil
        }
        switch header.kind {
        case "event":
            return event(header, line)
        case "request":
            if let id = header.id, let op = header.op { respond(id, op: op, line: line) }
            else { log("dropped a request without an ID or an operation") }
        case "cancel":
            lock.lock()
            if let id = header.id { answering[id]?.cancel() }
            lock.unlock()
        default:
            // A response, or something broken that names a request: decoding it fails that request.
            if let id = header.id, let reply = take(id) { return reply(line) }
            log("dropped a reply to no request: \(String(decoding: line.prefix(2000), as: UTF8.self))")
        }
        return nil
    }

    private func event(_ header: Header, _ line: Data) -> Delivery? {
        lock.lock()
        let open = book
        lock.unlock()
        guard let name = header.event, header.book == open else {
            log("dropped an event about a book that is not open: \(header.event ?? "unnamed")")
            return nil
        }
        do {
            guard let event = try ServiceEvent(name: name, line: line) else {
                log("dropped an unknown event: \(name)")
                return nil
            }
            return { [weak self] in self?.onEvent?(event) }
        } catch {
            log("dropped an unreadable \(name) event: \(error)")
            return nil
        }
    }

    /// The ID a reply starts with, as the service writes one (mac/service/channel.ts), for a line that is not JSON.
    static func replyID(inBroken line: Data) -> Int? {
        let start = Data(#"{"kind":"response","id":"#.utf8)
        guard line.starts(with: start) else { return nil }
        let digits = line.dropFirst(start.count).prefix { (48...57).contains($0) }
        return digits.count <= 15 ? Int(String(decoding: digits, as: UTF8.self)) : nil
    }

    /// The service ended by itself: every request still waiting fails with `message`, since no reply can come.
    func fail(waiting message: String) -> [Delivery] {
        lock.lock()
        let ids = waiting.keys.sorted()
        let failed = ids.compactMap { waiting.removeValue(forKey: $0) }
        lock.unlock()
        guard let line = try? JSONEncoder().encode(Failed(error: ServiceError(message: message))) else { return [] }
        return failed.map { $0(line) }
    }

    private struct Failed: Encodable {
        let kind = "response"
        let id = 0
        let error: ServiceError
    }

    /// The service is no longer wanted: nothing waiting is called any more.
    func close() {
        lock.lock()
        waiting = [:]
        let tasks = answering.values
        answering = [:]
        lock.unlock()
        for task in tasks { task.cancel() }
    }

    @discardableResult
    private func take(_ id: Int) -> ((Data) -> Delivery)? {
        lock.lock()
        defer { lock.unlock() }
        return waiting.removeValue(forKey: id)
    }

    private let writing = NSLock()

    /// Encodes and writes one message; answers finish on other threads than requests are sent from.
    private func send(line message: some Encodable) throws {
        var data = try JSONEncoder().encode(message)
        data.append(10)
        writing.lock()
        defer { writing.unlock() }
        try write(data)
    }
}

/// Collects the service's output into lines. Only a newline ends one: JSON leaves U+2028 and U+2029 in its strings as
/// they are, and Foundation's `lines` would break a message apart at either.
struct LineBuffer {
    private var pending = Data()

    mutating func append(_ chunk: Data) -> [Data] {
        var lines: [Data] = []
        var start = chunk.startIndex
        while let end = chunk[start...].firstIndex(of: 10) {
            pending.append(chunk[start..<end])
            lines.append(pending)
            pending = Data()
            start = chunk.index(after: end)
        }
        pending.append(chunk[start...])
        return lines
    }
}
