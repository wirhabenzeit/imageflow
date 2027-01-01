import XCTest
@testable import ImageFlowPageChannel
@testable import ImageFlowUI

private extension PageChannel {
    func received(_ text: String, from sender: Int) { received(Data(text.utf8), length: text.utf16.count, from: sender) }
}

/// The app's end of the message channel to the editor page (Protocol/PageChannel.swift) against a page that is only its
/// texts. The page's end has the same tests in tests/page-channel.test.ts.
@MainActor
final class PageChannelTests: XCTestCase {
    /// A document in the main frame, or none, and a record of what it was sent.
    private final class Page: PageTransport {
        var name: String? = "p1"
        var sender = 7
        var problem: String?
        /// The document answers with its name but the introduction never arrives, as from one that hangs.
        var silent = false
        var sent: [(header: [String: Any], body: Any)] = []
        private(set) var nonces: [String] = []
        private(set) var sizes: [Int] = []
        weak var channel: PageChannel?
        private var seq = 0
        private(set) var connection = 0

        func introduce(nonce: String, then: @escaping @MainActor (String?) -> Void) {
            nonces.append(nonce)
            guard !silent else { return }
            if let name { hello(nonce: nonce, page: name) }
            then(name)
        }

        func post(_ text: String, to sender: Int, then: @escaping @MainActor (String?) -> Void) {
            guard problem == nil else { return then(problem) }
            let parts = text.split(separator: "\n", maxSplits: 1).map { Data($0.utf8) }
            let header = (try? JSONSerialization.jsonObject(with: parts[0])) as? [String: Any] ?? [:]
            let body = (try? JSONSerialization.jsonObject(with: parts[1], options: .fragmentsAllowed)) ?? NSNull()
            if header["type"] as? String == "welcome" { connection = header["connection"] as? Int ?? 0 }
            sent.append((header, body))
            sizes.append(text.utf16.count)
            then(nil)
        }

        func hello(nonce: String, page: String, version: Int = PageProtocol.version, from: Int? = nil) {
            seq = 0
            channel?.received("{\"type\":\"hello\",\"page\":\"\(page)\",\"nonce\":\"\(nonce)\",\"version\":\(version)}\nnull",
                              from: from ?? sender)
        }

        /// One message of the page; `header` holds what follows its page and number.
        func say(_ header: String, _ body: String = "null", page: String? = nil, seq number: Int? = nil,
                 connection other: Int? = nil, from: Int? = nil) {
            seq += 1
            let first = "{\"page\":\"\(page ?? name ?? "")\",\"connection\":\(other ?? connection),\"seq\":\(number ?? seq),\(header)}"
            channel?.received(first + "\n" + body, from: from ?? sender)
        }

        var types: [String] { sent.map { $0.header["type"] as? String ?? "" } }
        func text(_ index: Int) -> String? { (sent[index].body as? [String: Any])?["text"] as? String }
        func code(_ index: Int) -> String? { (sent[index].body as? [String: Any])?["code"] as? String }
        func id(_ index: Int) -> Int { sent[index].header["id"] as? Int ?? 0 }
    }

    private final class Outcomes {
        var all: [String] = []
        func take(_ result: Result<PagePong, PageFailure>) {
            switch result {
            case .success(let pong): all.append(pong.text)
            case .failure(let failure): all.append(failure.code.rawValue)
            }
        }
    }

    private func connected() -> (PageChannel, Page) {
        let channel = PageChannel(log: { _ in })
        let page = Page()
        page.channel = channel
        channel.attach(page)
        channel.pageMayHaveChanged()
        page.sent = []
        return (channel, page)
    }

    /// Lets the tasks that answer the page run.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: Who may speak

    func testThePageIsAskedWhoItIsAndGreeted() {
        let channel = PageChannel(log: { _ in })
        let page = Page()
        page.channel = channel
        channel.attach(page)
        XCTAssertFalse(channel.isConnected)
        channel.received("{\"type\":\"ready\",\"page\":\"p1\"}\nnull", from: 7)
        XCTAssertEqual(channel.page, "p1")
        XCTAssertEqual(page.types, ["welcome"])
        XCTAssertEqual(page.nonces[0].isEmpty, false)
        // Asked again, the same page is no news.
        channel.pageMayHaveChanged()
        XCTAssertEqual(page.types, ["welcome"])
        XCTAssertNotEqual(page.nonces[0], page.nonces[1])
    }

    func testOnlyTheIntroducedSenderIsHeard() async {
        let (channel, page) = connected()
        var asked = 0
        channel.answer(AppAsksPing.self) { ping in asked += 1; return PagePong(text: ping.text) }
        // A frame of the template that can call the binding, and even knows the page's name.
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"\"}", from: 8)
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"\"}", from: 8)
        page.hello(nonce: "guess", page: "p1", from: 8)
        page.hello(nonce: page.nonces[0], page: "evil", from: 8)
        channel.received(String(repeating: "x", count: 5000), from: 8)
        await settle()
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(channel.refused, 5)
        XCTAssertEqual(channel.page, "p1")
        XCTAssertEqual(page.sent.count, 0)
    }

    func testASecretWorksOnce() {
        let (channel, page) = connected()
        page.hello(nonce: page.nonces[0], page: "p2")
        XCTAssertEqual(channel.page, "p1")
        XCTAssertEqual(channel.refused, 1)
    }

    func testAPageOfAnotherVersionIsRefused() {
        // Version 1 sent requestEdit.operations as a JSON string. Refuse it before the first edit.
        for version in [1, PageProtocol.version + 1] {
            let channel = PageChannel(log: { _ in })
            let page = Page()
            page.channel = channel
            page.silent = true
            channel.attach(page)
            channel.pageMayHaveChanged()
            page.hello(nonce: page.nonces[0], page: "p1", version: version)
            XCTAssertFalse(channel.isConnected, "version \(version)")
            XCTAssertEqual(page.types, ["refused"], "version \(version)")
        }
    }

    // MARK: Requests

    func testRepliesFindTheirRequestsByID() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        for text in ["1", "2", "3"] { channel.send(PageAsksPing(text: text), then: { outcomes.take($0) }) }
        XCTAssertEqual((0..<3).map { page.text($0) }, ["1", "2", "3"])
        XCTAssertEqual(page.sent.map { $0.header["seq"] as? Int }, [1, 2, 3])
        page.say("\"type\":\"reply\",\"id\":\(page.id(1))", "{\"text\":\"two\"}")
        page.say("\"type\":\"error\",\"id\":\(page.id(2))", "{\"code\":\"failed\",\"message\":\"no\"}")
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"other\":1}")
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"text\":\"again\"}")
        XCTAssertEqual(outcomes.all, ["two", "failed", "bad-payload"])
        XCTAssertEqual(channel.inFlight, 0)
    }

    func testARequestGivesUpWaiting() async throws {
        let (channel, page) = connected()
        do {
            _ = try await channel.request(PageAsksPing(text: ""), timeout: .milliseconds(20))
            XCTFail("answered")
        } catch let failure as PageFailure { XCTAssertEqual(failure.code, .timeout) }
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"text\":\"late\"}")
        XCTAssertEqual(channel.inFlight, 0)
    }

    // MARK: Events

    // MARK: The page changes

    func testAReloadFailsWhatTheOldPageWasAskedAndNeverAnswersIt() async {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        var changes: [Bool] = []
        channel.onChange = { changes.append($0) }
        var finish: CheckedContinuation<Void, Never>?
        channel.answer(AppAsksPing.self) { _ in
            await withCheckedContinuation { finish = $0 }
            return PagePong(text: "for the old page")
        }
        channel.post(AppEventNote.self, PageNote(text: "state"))
        channel.send(PageAsksPing(text: "old"), then: { outcomes.take($0) })
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"\"}")
        await settle()
        let asked = page.id(1)
        // The new document stands in the same place: V8 counts its contexts from the start in a new process.
        page.name = "p2"
        page.sent = []
        channel.pageMayHaveChanged()
        XCTAssertEqual(outcomes.all, ["page-gone"])
        XCTAssertEqual(changes, [false, true])
        finish?.resume()
        await settle()
        // Greeted, told the present state, and nothing meant for the other.
        XCTAssertEqual(page.types, ["welcome", "event"])
        XCTAssertEqual(page.sent.map { $0.header["page"] as? String }, ["p2", "p2"])
        channel.send(PageAsksPing(text: "new"), then: { outcomes.take($0) })
        XCTAssertGreaterThan(page.id(2), asked)
        page.say("\"type\":\"reply\",\"id\":\(page.id(2))", "{\"text\":\"new\"}")
        XCTAssertEqual(outcomes.all, ["page-gone", "new"])
    }

    func testARendererThatEndsWhileItIsAskedDoesNotHoldUpTheNext() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        channel.send(PageAsksPing(text: ""), then: { outcomes.take($0) })
        page.silent = true
        channel.pageMayHaveChanged()
        channel.pageEnded()
        XCTAssertEqual(outcomes.all, ["page-gone"])
        page.silent = false
        page.name = "p2"
        channel.pageMayHaveChanged()
        XCTAssertEqual(channel.page, "p2")
    }

    // MARK: The edit bar's actions

    private func actions(_ page: Page) -> [String] {
        page.sent.map { sent in
            let action = (sent.body as? [String: Any])?["action"] as? [String: Any]
            let value = (action?["factor"] ?? action?["value"]) as? Double
            return (action?["name"] as? String ?? "?") + (value.map { " " + String(format: "%.3f", $0) } ?? "")
        }
    }
    private func pinch(_ factor: Double, _ x: Double = 0) -> EditBarCommand { .zoomStep(factor: factor, x: x, y: 0) }

    /// The names and values that the page reads (`editBarAction` of src/page-protocol.ts).
    func testACommandOfTheBarGoesToThePageByItsNameAndValues() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for command: EditBarCommand in [.turn(.right), .turn(.left), .turn(.flipHorizontal), .turn(.flipVertical), .place(.centerX, 0.25), .format(id: "bold"),
                                        .item(id: "style", revision: 7, value: .text("a\"b")), .item(id: "again", revision: 8, value: nil), .reset, .replace(text: "An earlier\ntext"), .keep] { bar.perform(command) }
        let sent = page.sent.map { sent in
            (try? JSONSerialization.data(withJSONObject: sent.body, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(sent, [
            #"{"action":{"by":"right","name":"turn"}}"#, #"{"action":{"by":"left","name":"turn"}}"#,
            #"{"action":{"by":"flip-horizontal","name":"turn"}}"#, #"{"action":{"by":"flip-vertical","name":"turn"}}"#,
            #"{"action":{"centerX":0.25,"name":"place"}}"#, #"{"action":{"mark":"bold","name":"format"}}"#,
            #"{"action":{"item":"style","name":"item","revision":7,"value":"a\"b"}}"#,
            #"{"action":{"item":"again","name":"item","revision":8}}"#, #"{"action":{"name":"reset"}}"#,
            #"{"action":{"name":"replace","text":"An earlier\ntext"}}"#, #"{"action":{"name":"keep"}}"#,
        ])
    }

    func testZoomsThatWaitGoWhenTheOneBeforeIsAnswered() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for value in [1.1, 1.2, 1.3] { bar.perform(.zoom(value: value, final: value == 1.3)) }
        XCTAssertEqual(actions(page), ["zoom 1.100"])
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"ok\":true}")
        XCTAssertEqual(actions(page), ["zoom 1.100", "zoom 1.300"])
        // Another request does not overtake them.
        bar.perform(pinch(1.5))
        bar.perform(pinch(0.5))
        channel.send(PageAsksPing(text: "not an action")) { _ in }
        XCTAssertEqual(actions(page).suffix(3), ["zoomStep 1.500", "zoomStep 0.500", "?"])
    }

    func testWhatFinishesTheEditorWaitsForItsLastAction() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        var finished = 0
        channel.afterActions { finished += 1 }
        XCTAssertEqual(finished, 1, "nothing to wait for")
        for _ in 0..<40 { bar.perform(pinch(1.006)) }
        channel.send(PageAsksPing(text: "not an action")) { _ in }
        channel.afterActions { finished += 1 }
        XCTAssertEqual(actions(page), ["zoomStep 1.006", "zoomStep \(String(format: "%.3f", pow(1.006, 39)))", "?"])
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"ok\":true}")
        XCTAssertEqual(finished, 1, "the merged zoom is still on its way")
        page.say("\"type\":\"reply\",\"id\":\(page.id(1))", "{\"ok\":true}")
        XCTAssertEqual(finished, 2)
        // A page that goes answers nothing more, and holds nothing up.
        bar.perform(.turn(.right))
        channel.afterActions { finished += 1 }
        XCTAssertEqual(finished, 2)
        channel.pageEnded()
        XCTAssertEqual(finished, 3)
    }
}
