import Foundation
import ImageFlowBookCore

/// One request's parameters; the generated types (src/page-protocol.ts) say what it is called and what answers it.
public protocol PageMessageRequest: Equatable, Sendable {
    associatedtype Reply: Codable, Equatable, Sendable
    static var operation: String { get }
}
/// What the app asks of the page.
public protocol PageAsk: PageMessageRequest, Codable {}
/// What the page asks of the app, which only reads it.
public protocol AppAsk: PageMessageRequest, Decodable {}

/// A kind of event: the present state of something, which a newer one replaces.
public protocol PageMessageEvent {
    associatedtype State: Codable, Equatable, Sendable
    static var operation: String { get }
}
/// What the page tells the app.
public protocol PageEvent: PageMessageEvent {}
/// What the app tells the page.
public protocol AppEvent: PageMessageEvent {}

/// Why a request got no reply.
public struct PageFailure: Error, Codable, Equatable, LocalizedError, Sendable {
    public let code: PageErrorCode
    public let message: String
    public var errorDescription: String? { message }

    public init(code: PageErrorCode, message: String) {
        self.code = code
        self.message = message
    }
}

/// How an engine reaches the page of one editor view. The engine in turn tells the channel what arrives (`received`),
/// that another document is there (`pageMayHaveChanged`) and that its renderer ended (`pageEnded`).
@MainActor
public protocol PageTransport: AnyObject {
    /// Has the document the main frame shows now introduce itself: it sends `hello` with `nonce`. Answers with the name
    /// it says it has; nil when there is no document with a channel, or it does not answer.
    func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void)
    /// Hands one text to the document `sender` stands for. Answers with why it could not, or nil once it was taken.
    func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void)
}

/// The app's end of the message channel to the editor page of one view (src/page-protocol.ts names the messages,
/// src/page-channel.ts is the page's end; README, "The channel between the page and the app").
///
/// **Who may speak.** Frames of the page run template code, and one in the page's own process can call the same binding.
/// So the engine names the sender of every text (`from`: in CEF the JavaScript context V8 stamps on the call), and the
/// channel takes messages from one sender only: the one that sent back a secret the app had just handed to the main
/// frame's document. Anything else is refused unread.
///
/// **Which page.** Every document has a name of its own, which is in every message both ways. When the document changes,
/// what was asked of the old one fails with `pageGone`, and what the old one asked is not answered.
@MainActor
public final class PageChannel {
    public typealias Completion<R: PageAsk> = @MainActor (Result<R.Reply, PageFailure>) -> Void

    /// How long a document may take to say who it is before another is asked.
    private let introductionTime: Double
    /// How long a request waits for its answer unless its sender says otherwise. A page can hang.
    nonisolated public static let patience: Duration = .milliseconds(PageProtocol.timeoutMs)

    /// The page connected, or the one that was is gone.
    public var onChange: ((_ connected: Bool) -> Void)?
    /// The user types, or a command of the Edit menu, an input method or dictation is about to change what is typed. Called before the page has it.
    public var onInput: (() -> Void)?
    /// A request got no reply. Called after its sender has been told.
    public var onFailure: ((_ kind: String, _ failure: PageFailure) -> Void)?
    /// Called before a request goes, for a sender that holds something back which the request must not overtake.
    public var beforeRequest: (() -> Void)?

    private struct Header: Codable {
        var type: String
        var page: String? = nil
        /// Which connection the message belongs to: the same document can be connected twice, and `seq` starts anew.
        var connection: Int? = nil
        var seq: Int? = nil
        var id: Int? = nil
        var kind: String? = nil
        var nonce: String? = nil
        var version: Int? = nil
    }

    private struct Connection {
        let page: String
        let sender: Int
        /// Numbers the connections. It is in every message, and an answer that took a while knows by it whether its page is
        /// still here.
        let number: Int
        var sent = 0
        var taken = 0
        var answering = Set<Int>()
    }

    private struct Waiting {
        let kind: String
        let body: String
        let mustGo: Bool
        var sent = false
        var timer: DispatchWorkItem?
        let settle: @MainActor (Result<Data, PageFailure>) -> Void
    }

    /// The last state of one kind of event, how many of it the page has not taken yet, and whether the last still waits.
    private struct Outgoing {
        var body: String
        var untaken = 0
        var held = false
    }

    private var transport: PageTransport?
    private let log: (String) -> Void
    private var connection: Connection?
    private var connections = 0
    private var closed = false
    /// The secret the main frame's document was last asked to send back; used once.
    private var nonce: String?
    private var introducing = false
    /// Numbers the introductions, so that one the page never answered (it crashed) does not hold up the next.
    private var introductions = 0
    private var introduceAgain = false
    private var lastID = 0
    /// What waits until everything a person did in the page is done (`afterActions`).
    private var afterwards: [@MainActor () -> Void] = []
    private var waiting: [Int: Waiting] = [:]
    private var answers: [String: @MainActor (Data) async throws -> String] = [:]
    private var observers: [String: @MainActor (Data) throws -> Void] = [:]
    private var states: [String: Outgoing] = [:]
    /// The kinds of `states` in the order they were last set.
    private var stateOrder: [String] = []

    /// Texts that were not from the page the channel is connected to. For checks.
    public private(set) var refused = 0
    public var isConnected: Bool { connection != nil }
    /// Its renderer ended: only another view gets a page again.
    public private(set) var hasEnded = false
    public var page: String? { connection?.page }
    public var inFlight: Int { waiting.count }

    public init(introductionTime: Double = 2, log: @escaping (String) -> Void = { fputs("Page channel: \($0)\n", stderr) }) {
        self.introductionTime = introductionTime
        self.log = log
    }

    // MARK: - The page

    public func attach(_ transport: PageTransport) { self.transport = transport }

    private func abandonIntroduction() {
        introductions += 1
        introducing = false
        introduceAgain = false
    }

    /// The main frame loaded a document, something claims to be a new page, or the old one cannot be reached: asks the
    /// main frame's document who it is.
    /// Harmless when nothing changed.
    public func pageMayHaveChanged() {
        guard !closed, let transport else { return }
        guard !introducing else { introduceAgain = true; return }
        introducing = true
        introductions += 1
        let number = introductions
        let secret = Self.secret()
        nonce = secret
        // A document that hangs, or goes while it is asked, must not hold up the next.
        DispatchQueue.main.asyncAfter(deadline: .now() + introductionTime) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.introducing, self.introductions == number else { return }
                let again = self.introduceAgain
                self.abandonIntroduction()
                if again { self.pageMayHaveChanged() }
            }
        }
        transport.introduce(nonce: secret) { [weak self] page in
            guard let self, !self.closed, self.introductions == number else { return }
            self.introducing = false
            if let connection = self.connection, connection.page != page { self.lose() }
            guard self.introduceAgain else { return }
            self.introduceAgain = false
            self.pageMayHaveChanged()
        }
    }

    /// The page's renderer process ended: there is no page until another is loaded.
    public func pageEnded() {
        hasEnded = true
        abandonIntroduction()
        lose()
    }

    /// The editor is being closed: every request still waiting fails, and so does any made later.
    public func close() {
        guard !closed else { return }
        closed = true
        transport = nil
        let wasConnected = connection != nil
        connection = nil
        fail(Array(waiting.keys), PageFailure(code: .closed, message: "The editor was closed."))
        if wasConnected { onChange?(false) }
    }

    /// The connected page is gone. What was sent to it can get no answer; what was not sent yet waits for the next one.
    private func lose() {
        guard connection != nil else { return }
        connection = nil
        let sent = waiting.filter { $0.value.sent }.map(\.key)
        fail(sent, PageFailure(code: .pageGone, message: "The editor page was reloaded or closed before it answered."))
        onChange?(false)
    }

    private func fail(_ ids: [Int], _ failure: PageFailure) {
        for id in ids.sorted() { settle(id)?.settle(.failure(failure)) }
    }

    private func greeted(_ header: Header, by sender: Int) {
        guard !closed, sender > 0, let expected = nonce, header.nonce == expected, let page = header.page, !page.isEmpty else {
            return refuse("an introduction the app did not ask for")
        }
        nonce = nil
        if let connection, connection.page == page, connection.sender == sender { return }
        lose()
        guard header.version == PageProtocol.version else {
            log("the page speaks version \(header.version ?? 0) of the messages, the app \(PageProtocol.version)")
            post(Header(type: "refused", page: page, version: PageProtocol.version), "null", to: sender)
            return
        }
        connections += 1
        connection = Connection(page: page, sender: sender, number: connections)
        post(Header(type: "welcome", page: page, connection: connections, version: PageProtocol.version), "null", to: sender)
        for kind in stateOrder {
            states[kind]?.untaken = 0
            sendState(kind)
        }
        for id in waiting.keys.sorted() { transmitRequest(id) }
        onChange?(true)
    }

    private static func secret() -> String {
        var generator = SystemRandomNumberGenerator()
        let first = UInt64.random(in: .min ... .max, using: &generator)
        let second = UInt64.random(in: .min ... .max, using: &generator)
        return String(first, radix: 16) + String(second, radix: 16)
    }

    // MARK: - The app's requests

    /// Asks the page. `completion` runs once: with the reply, or with why there is none. A request made while no page is
    /// connected waits for one, within the same `timeout`. `mustGo` is for what a person did, which is not to be lost
    /// because the page is slow: it goes also when `maxRequests` are in flight.
    public func send<R: PageAsk>(_ request: R, timeout: Duration = PageChannel.patience, mustGo: Bool = false,
                                 then completion: @escaping Completion<R>) {
        beforeRequest?()
        let kind = R.operation
        if closed { return completion(.failure(PageFailure(code: .closed, message: "The editor was closed."))) }
        let body: String
        do { body = try Self.encode(request) }
        catch { return completion(.failure(PageFailure(code: .badPayload, message: error.localizedDescription))) }
        guard Self.fits(body) else { return completion(.failure(Self.tooLarge("The request \(kind)", body))) }
        guard mustGo || waiting.count < PageProtocol.maxRequests else {
            return completion(.failure(PageFailure(code: .busy, message: "Too many requests are in flight.")))
        }
        lastID += 1
        let id = lastID
        let timer = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let request = self.settle(id) else { return }
                // Its answer may still come, and is then dropped.
                self.log("no answer to \(kind) within \(Self.seconds(timeout)) s")
                request.settle(.failure(PageFailure(code: .timeout, message: "The editor page did not answer \(kind).")))
            }
        }
        waiting[id] = Waiting(kind: kind, body: body, mustGo: mustGo, timer: timer) { [weak self] result in
            defer { self?.actionsMayBeDone() }
            switch result {
            case .failure(let failure):
                completion(.failure(failure))
                self?.onFailure?(kind, failure)
            case .success(let data):
                do { completion(.success(try Self.decode(R.Reply.self, data))) }
                catch { completion(.failure(PageFailure(code: .badPayload, message: "The answer to \(kind) cannot be read."))) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds(timeout), execute: timer)
        if connection != nil { transmitRequest(id) }
    }

    /// Runs `then` once every `mustGo` request has been answered or has failed, those held back by `beforeRequest`
    /// included; at once when there is none. For what reaches the page another way (a new address), which
    /// has no order with this channel. A page that hangs holds it up for as long as a request may take, no longer.
    public func afterActions(_ then: @escaping @MainActor () -> Void) {
        beforeRequest?()
        afterwards.append(then)
        actionsMayBeDone()
    }

    private func actionsMayBeDone() {
        guard !afterwards.isEmpty, !waiting.values.contains(where: \.mustGo) else { return }
        let ready = afterwards
        afterwards = []
        for then in ready { then() }
    }

    public func request<R: PageAsk>(_ request: R, timeout: Duration = PageChannel.patience, mustGo: Bool = false) async throws -> R.Reply {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<R.Reply, Error>) in
            send(request, timeout: timeout, mustGo: mustGo) { continuation.resume(with: $0.mapError { $0 as Error }) }
        }
    }

    private func settle(_ id: Int) -> Waiting? {
        let found = waiting.removeValue(forKey: id)
        found?.timer?.cancel()
        return found
    }

    private func transmitRequest(_ id: Int) {
        guard let request = waiting[id], !request.sent else { return }
        waiting[id]?.sent = true
        transmit(Header(type: "request", id: id, kind: request.kind), request.body) { [weak self] problem in
            self?.settle(id)?.settle(.failure(PageFailure(code: .unavailable, message: problem)))
        }
    }

    // MARK: - Events of the app

    /// Tells the page the present state of a kind. Kept for the page that connects next.
    public func post<E: AppEvent>(_ event: E.Type, _ state: E.State) {
        guard !closed, let body = try? Self.encode(state) else { return }
        guard Self.fits(body) else { return log(Self.tooLarge("The event \(E.operation)", body).message) }
        var outgoing = states[E.operation] ?? Outgoing(body: body)
        outgoing.body = body
        outgoing.held = true
        states[E.operation] = outgoing
        stateOrder.removeAll { $0 == E.operation }
        stateOrder.append(E.operation)
        if connection != nil, outgoing.untaken == 0 { sendState(E.operation) }
    }

    private func sendState(_ kind: String) {
        guard let state = states[kind] else { return }
        states[kind]?.held = false
        states[kind]?.untaken += 1
        write(Header(type: "event", kind: kind), state.body)
    }

    // MARK: - What the page asks and tells

    /// Answers the page's requests of one kind; what `handler` throws becomes the error.
    public func answer<R: AppAsk>(_ request: R.Type, _ handler: @escaping @MainActor (R) async throws -> R.Reply) {
        answers[R.operation] = { data in
            let params: R
            do { params = try Self.decode(R.self, data) }
            catch { throw PageFailure(code: .badPayload, message: "The payload of \(R.operation) is not what it takes.") }
            return try Self.encode(try await handler(params))
        }
    }

    public func observe<E: PageEvent>(_ event: E.Type, _ handler: @escaping @MainActor (E.State) -> Void) {
        observers[E.operation] = { data in handler(try Self.decode(E.State.self, data)) }
    }

    /// Takes one text: its UTF-8 and how many UTF-16 units it has. `sender` is who the engine says sent it; 0 is someone it
    /// knows not to be the page. (Not a `String`: one bridged from the engine's `NSString` is read character by character.)
    public func received(_ text: Data, length: Int, from sender: Int) {
        guard !closed else { return }
        guard let connection, connection.sender == sender else { return introduced(text, by: sender) }
        guard let (header, body) = Self.split(text) else { return refuse("what is not a message") }
        // The document in this place may be another one by now (V8 numbers its contexts anew in every process).
        if header.type == "ready" { return pageMayHaveChanged() }
        if header.type == "hello" { return greeted(header, by: sender) }
        // What another page or connection asked has failed on its side by the time it hears of this one.
        guard header.page == connection.page else { return refuse("a message of another page") }
        guard header.connection == connection.number else { return refuse("a message of another connection") }
        guard let seq = header.seq, seq > connection.taken else {
            refuse("a message out of its order")
            if header.type == "request" { decline(header.id, .refused, "The request came out of its order.") }
            return
        }
        self.connection?.taken = seq
        let whole = length <= PageProtocol.maxMessage
        switch header.type {
        case "request":
            guard let id = header.id, let kind = header.kind else {
                refuse("a request without an ID or a kind")
                return decline(header.id, .badPayload, "The request names no kind.")
            }
            guard whole else {
                return fail(id, PageFailure(code: .tooLarge, message: "The request is longer than one message may be."))
            }
            respond(id, kind, body)
        case "event":
            guard let kind = header.kind else { return refuse("an event without a kind") }
            do { if whole { try observers[kind]?(body()) } else { log("dropped an event that is too long: \(kind)") } }
            catch { log("dropped an unreadable event \(kind): \(error)") }
            transmit(Header(type: "taken", kind: kind), "null")
        case "taken":
            guard let kind = header.kind, let state = states[kind] else { return }
            let untaken = max(0, state.untaken - 1)
            states[kind]?.untaken = untaken
            if state.held, untaken == 0 { sendState(kind) }
        case "reply", "error":
            guard let id = header.id, let request = settle(id) else { return log("dropped an answer to no request") }
            if !whole {
                request.settle(.failure(PageFailure(code: .tooLarge, message: "The answer is longer than one message may be.")))
            } else if header.type == "reply" {
                request.settle(.success(body()))
            } else {
                let failure = try? JSONDecoder().decode(PageFailure.self, from: body())
                request.settle(.failure(failure ?? PageFailure(code: .failed, message: "The page gave an unreadable error.")))
            }
        default: refuse("a message of an unknown type")
        }
    }

    /// A text from someone the channel is not connected to. All it can lead to is that the main frame's document is asked
    /// who it is, so nothing long is even read.
    private func introduced(_ text: Data, by sender: Int) {
        // The engine knows it is not the page: nothing it says is acted on, however much there is of it.
        guard sender > 0 else { return refuse("a text from outside the page") }
        guard text.count <= 1024, let (header, _) = Self.split(text) else { return refuse("a text from outside the page") }
        switch header.type {
        case "ready": pageMayHaveChanged()
        case "hello": greeted(header, by: sender)
        default: refuse("a message from outside the page")
        }
    }

    private func refuse(_ what: String) {
        refused += 1
        // Template code can send as many as it likes; the log does not grow with them.
        if refused <= 20 { log("refused \(what)") }
    }

    /// A request that is not looked at gets an error all the same, unless one under its ID is still being answered: the
    /// sender knows one request of an ID, and would take this for its answer.
    private func decline(_ id: Int?, _ code: PageErrorCode, _ message: String) {
        guard let id, connection?.answering.contains(id) == false else { return }
        fail(id, PageFailure(code: code, message: message))
    }

    private func respond(_ id: Int, _ kind: String, _ body: () -> Data) {
        guard let number = connection?.number, connection?.answering.contains(id) == false else {
            return log("dropped a request under the ID of one still in flight: \(id)")
        }
        // Twice what a side may have in flight, because `mustGo` goes beyond that.
        guard (connection?.answering.count ?? 0) < 2 * PageProtocol.maxRequests else {
            return fail(id, PageFailure(code: .busy, message: "Too many requests are in flight."))
        }
        guard let answer = answers[kind] else {
            return fail(id, PageFailure(code: .unknownKind, message: "The app does not answer \(kind)."))
        }
        connection?.answering.insert(id)
        let data = body()
        Task { @MainActor [weak self] in
            let result: Result<String, PageFailure>
            do { result = .success(try await answer(data)) }
            catch let failure as PageFailure { result = .failure(failure) }
            catch { result = .failure(PageFailure(code: .failed, message: error.localizedDescription)) }
            // Only the page that asked is answered.
            guard let self, self.connection?.number == number else { return }
            self.connection?.answering.remove(id)
            switch result {
            case .success(let text) where Self.fits(text): self.transmit(Header(type: "reply", id: id), text)
            case .success(let text): self.fail(id, Self.tooLarge("The answer to \(kind)", text))
            case .failure(let failure): self.fail(id, failure)
            }
        }
    }

    private func fail(_ id: Int, _ failure: PageFailure) {
        guard let body = try? Self.encode(failure) else { return }
        transmit(Header(type: "error", id: id), body)
    }

    // MARK: - Messages

    /// Sends a message in its place: the events held back before it go first.
    private func transmit(_ header: Header, _ body: String, failed: (@MainActor (String) -> Void)? = nil) {
        for kind in stateOrder where states[kind]?.held == true { sendState(kind) }
        write(header, body, failed: failed)
    }

    private func write(_ header: Header, _ body: String, failed: (@MainActor (String) -> Void)? = nil) {
        guard let sender = connection?.sender else { return }
        connection?.sent += 1
        var full = header
        full.page = connection?.page
        full.connection = connection?.number
        full.seq = connection?.sent
        post(full, body, to: sender, failed: failed)
    }

    private func post(_ header: Header, _ body: String, to sender: Int, failed: (@MainActor (String) -> Void)? = nil) {
        guard let transport, let first = try? Self.encode(header) else { return }
        transport.post(first + "\n" + body, to: sender) { [weak self] problem in
            guard let self, let problem else { return }
            failed?(problem)
            // Most likely the document is gone and the engine has not said so yet.
            self.pageMayHaveChanged()
        }
    }

    /// The header and the payload behind it, which is copied only when it is wanted. JSON has no raw line break, so the
    /// first one ends the header.
    private static func split(_ text: Data) -> (Header, () -> Data)? {
        guard let end = text.firstIndex(of: 10) else { return nil }
        guard let header = try? JSONDecoder().decode(Header.self, from: Data(text[..<end])) else { return nil }
        return (header, { Data(text[text.index(after: end)...]) })
    }

    /// A payload, whose records keep the order of their keys: Foundation's coders lose it, and the book saves what the page sends in that order.
    nonisolated private static func encode(_ value: some Encodable) throws -> String { try Value(encoding: value).jsonText }
    nonisolated private static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T { try Value(parsing: data).decoded() }

    /// The header is short; it is counted so that no message of any kind is over the limit.
    private static func fits(_ body: String) -> Bool { body.utf16.count + 512 <= PageProtocol.maxMessage }

    private static func tooLarge(_ what: String, _ body: String) -> PageFailure {
        PageFailure(code: .tooLarge, message: "\(what) is \(body.utf16.count) characters long, more than the "
            + "\(PageProtocol.maxMessage) one message may have.")
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
