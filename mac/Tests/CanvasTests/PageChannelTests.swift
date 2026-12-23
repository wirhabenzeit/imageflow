import XCTest
@testable import ImageFlowCanvas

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

    func testReadyFromAFrameOnlyHasThePageAskedAgain() {
        let (channel, page) = connected()
        channel.received("{\"type\":\"ready\",\"page\":\"evil\"}\nnull", from: 8)
        XCTAssertEqual(channel.page, "p1")
        XCTAssertEqual(page.nonces.count, 2)
        // One the engine knows not to be the page is not acted on at all.
        for _ in 0..<1000 { channel.received("{\"type\":\"ready\",\"page\":\"evil\"}\nnull", from: 0) }
        XCTAssertEqual(page.nonces.count, 2)
        XCTAssertEqual(channel.refused, 1000)
    }

    func testAPageOfAnotherVersionIsRefused() {
        let channel = PageChannel(log: { _ in })
        let page = Page()
        page.channel = channel
        page.silent = true
        channel.attach(page)
        channel.pageMayHaveChanged()
        page.hello(nonce: page.nonces[0], page: "p1", version: PageProtocol.version + 1)
        XCTAssertFalse(channel.isConnected)
        XCTAssertEqual(page.types, ["refused"])
    }

    // MARK: Requests

    func testRepliesFindTheirRequestsByID() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        for text in ["1", "2", "3"] { channel.send(PageAsksPing(text: text), then: outcomes.take) }
        XCTAssertEqual((0..<3).map { page.text($0) }, ["1", "2", "3"])
        XCTAssertEqual(page.sent.map { $0.header["seq"] as? Int }, [1, 2, 3])
        page.say("\"type\":\"reply\",\"id\":\(page.id(1))", "{\"text\":\"two\"}")
        page.say("\"type\":\"error\",\"id\":\(page.id(2))", "{\"code\":\"failed\",\"message\":\"no\"}")
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"other\":1}")
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"text\":\"again\"}")
        XCTAssertEqual(outcomes.all, ["two", "failed", "bad-payload"])
        XCTAssertEqual(channel.inFlight, 0)
    }

    func testThePageIsAnsweredOnce() async {
        let (channel, page) = connected()
        channel.answer(AppAsksPing.self) { ping in
            if ping.text == "bad" { throw PageFailure(code: .failed, message: "cannot") }
            return PagePong(text: ping.text + "!")
        }
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"a\"}")
        page.say("\"type\":\"request\",\"id\":2,\"kind\":\"ping\"", "{\"text\":\"bad\"}")
        page.say("\"type\":\"request\",\"id\":3,\"kind\":\"ping\"", "{}")
        page.say("\"type\":\"request\",\"id\":4,\"kind\":\"\(PageProtocol.reservedForApp[0])\"", "{}")
        await settle()
        let answers = page.sent.indices.map { "\(page.id($0)) \(page.types[$0]) \(page.text($0) ?? page.code($0) ?? "")" }.sorted()
        XCTAssertEqual(answers, ["1 reply a!", "2 error failed", "3 error bad-payload", "4 error unknown-kind"])
    }

    func testAtMostSoManyRequestsAreInFlight() async {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        for _ in 0...PageProtocol.maxRequests { channel.send(PageAsksPing(text: ""), then: outcomes.take) }
        XCTAssertEqual(outcomes.all, ["busy"])
        channel.send(PageAsksPing(text: "a person's"), mustGo: true, then: outcomes.take)
        XCTAssertEqual(outcomes.all, ["busy"])
        XCTAssertEqual(page.text(page.sent.count - 1), "a person's")
        channel.answer(AppAsksPing.self) { _ in try await Task.sleep(for: .seconds(60)); return PagePong(text: "") }
        page.sent = []
        // The page may be beyond its own limit with what a person did, so the app's is twice that.
        for id in 1...2 * PageProtocol.maxRequests + 1 { page.say("\"type\":\"request\",\"id\":\(id),\"kind\":\"ping\"", "{\"text\":\"\"}") }
        await settle()
        XCTAssertEqual(page.sent.count, 1)
        XCTAssertEqual(page.code(0), "busy")
        channel.close()
    }

    func testWhatIsTooLongIsNotSent() async {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        channel.send(PageAsksPing(text: String(repeating: "x", count: PageProtocol.maxMessage)), then: outcomes.take)
        channel.post(AppEventNote.self, PageNote(text: String(repeating: "x", count: PageProtocol.maxMessage)))
        XCTAssertEqual(outcomes.all, ["too-large"])
        XCTAssertEqual(page.sent.count, 0)
        channel.answer(AppAsksPing.self) { PagePong(text: String(repeating: "x", count: $0.length ?? 0)) }
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"\",\"length\":\(PageProtocol.maxMessage)}")
        await settle()
        XCTAssertEqual(page.code(0), "too-large")
        // One that arrives all the same is answered, not read.
        page.say("\"type\":\"request\",\"id\":2,\"kind\":\"ping\"", "\"" + String(repeating: "x", count: PageProtocol.maxMessage) + "\"")
        XCTAssertEqual(page.code(1), "too-large")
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

    func testMessagesOutOfOrderOrOfAnotherPageAreRefused() async {
        let (channel, page) = connected()
        var notes: [String] = []
        channel.observe(PageEventNote.self) { notes.append($0.text) }
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"5\"}", seq: 5)
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"5 again\"}", seq: 5)
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"4\"}", seq: 4)
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"other\"}", page: "p0", seq: 6)
        XCTAssertEqual(notes, ["5"])
        XCTAssertEqual(channel.refused, 3)
    }

    func testARequestThatIsRefusedIsAnswered() async {
        let (channel, page) = connected()
        var asked = 0
        channel.answer(AppAsksPing.self) { ping in
            asked += 1
            if ping.text == "long" { try await Task.sleep(for: .seconds(60)) }
            return PagePong(text: ping.text)
        }
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"long\"}", seq: 5)
        await settle()
        // Out of order; without a kind; and one more under the ID of the one still being answered, whose answer it must not pre-empt.
        page.say("\"type\":\"request\",\"id\":2,\"kind\":\"ping\"", "{\"text\":\"\"}", seq: 5)
        page.say("\"type\":\"request\",\"id\":3", seq: 6)
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"\"}", seq: 4)
        await settle()
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(page.sent.indices.map { "\(page.id($0)) \(page.code($0) ?? "")" }, ["2 refused", "3 bad-payload"])
        channel.close()
    }

    func testTheSameDocumentConnectedAgainStartsAnew() async {
        let (channel, page) = connected()
        var notes: [String] = []
        channel.observe(PageEventNote.self) { notes.append($0.text) }
        channel.answer(AppAsksPing.self) { PagePong(text: $0.text) }
        for text in ["1", "2", "3"] { page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"\(text)\"}") }
        let before = page.connection
        page.name = nil
        channel.pageMayHaveChanged()
        page.name = "p1"
        channel.pageMayHaveChanged()
        XCTAssertNotEqual(page.connection, before)
        page.sent = []
        // Sent before the page heard that it is connected anew, with the numbers of the old connection.
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"old\"}", seq: 40, connection: before)
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"new\"}", seq: 1)
        page.say("\"type\":\"request\",\"id\":9,\"kind\":\"ping\"", "{\"text\":\"answered\"}", seq: 2)
        await settle()
        XCTAssertEqual(notes, ["1", "2", "3", "new"])
        XCTAssertEqual(page.text(page.sent.count - 1), "answered")
    }

    // MARK: Events

    func testANewerStateReplacesTheOneThatWaits() {
        let (channel, page) = connected()
        for text in ["1", "2", "3"] { channel.post(AppEventNote.self, PageNote(text: text)) }
        XCTAssertEqual(page.sent.indices.map { page.text($0) }, ["1"])
        page.say("\"type\":\"taken\",\"kind\":\"note\"")
        XCTAssertEqual(page.sent.indices.map { page.text($0) }, ["1", "3"])
        // A request does not overtake the state posted before it.
        channel.post(AppEventNote.self, PageNote(text: "4"))
        channel.send(PageAsksPing(text: "after")) { _ in }
        XCTAssertEqual(page.sent.indices.map { page.text($0) }, ["1", "3", "4", "after"])
    }

    func testAnEventOfThePageIsAcknowledged() {
        let (channel, page) = connected()
        var notes: [String] = []
        channel.observe(PageEventNote.self) { notes.append($0.text) }
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"text\":\"a\"}")
        page.say("\"type\":\"event\",\"kind\":\"note\"", "{\"wrong\":1}")
        page.say("\"type\":\"event\",\"kind\":\"unheard\"", "{}")
        XCTAssertEqual(notes, ["a"])
        XCTAssertEqual(page.types, ["taken", "taken", "taken"])
    }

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
        channel.send(PageAsksPing(text: "old"), then: outcomes.take)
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
        channel.send(PageAsksPing(text: "new"), then: outcomes.take)
        XCTAssertGreaterThan(page.id(2), asked)
        page.say("\"type\":\"reply\",\"id\":\(page.id(2))", "{\"text\":\"new\"}")
        XCTAssertEqual(outcomes.all, ["page-gone", "new"])
    }

    func testAPageThatWentAwayFailsItsRequestsAndLaterOnesWaitForTheNext() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        channel.send(PageAsksPing(text: "old"), then: outcomes.take)
        page.name = nil
        channel.pageMayHaveChanged()
        XCTAssertEqual(outcomes.all, ["page-gone"])
        page.sent = []
        channel.send(PageAsksPing(text: "waits"), then: outcomes.take)
        XCTAssertEqual(page.sent.count, 0)
        page.name = "p2"
        channel.pageMayHaveChanged()
        XCTAssertEqual(page.types, ["welcome", "request"])
    }

    func testARendererThatEndsWhileItIsAskedDoesNotHoldUpTheNext() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        channel.send(PageAsksPing(text: ""), then: outcomes.take)
        page.silent = true
        channel.pageMayHaveChanged()
        channel.pageEnded()
        XCTAssertEqual(outcomes.all, ["page-gone"])
        page.silent = false
        page.name = "p2"
        channel.pageMayHaveChanged()
        XCTAssertEqual(channel.page, "p2")
    }

    func testADocumentThatGoesWhileItIsAskedDoesNotHoldUpTheNext() async throws {
        let channel = PageChannel(introductionTime: 0.02, log: { _ in })
        let page = Page()
        page.channel = channel
        channel.attach(page)
        page.silent = true
        channel.pageMayHaveChanged()
        page.silent = false
        channel.pageMayHaveChanged()
        XCTAssertFalse(channel.isConnected)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(channel.page, "p1")
    }

    func testAMessageThatCannotBeDeliveredFailsItsRequest() {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        page.problem = "Cannot find context with specified id"
        page.name = nil
        channel.send(PageAsksPing(text: ""), then: outcomes.take)
        XCTAssertEqual(outcomes.all, ["unavailable"])
        XCTAssertFalse(channel.isConnected, "and the page is asked whether it is still there")
    }

    func testClosingFailsEverything() async {
        let (channel, page) = connected()
        let outcomes = Outcomes()
        channel.send(PageAsksPing(text: ""), then: outcomes.take)
        channel.close()
        channel.send(PageAsksPing(text: ""), then: outcomes.take)
        page.say("\"type\":\"request\",\"id\":1,\"kind\":\"ping\"", "{\"text\":\"\"}")
        await settle()
        XCTAssertEqual(outcomes.all, ["closed", "closed"])
        XCTAssertEqual(page.sent.count, 1)
    }

    // MARK: The edit bar's actions

    private func actions(_ page: Page) -> [String] {
        page.sent.map { sent in
            let action = sent.body as? [String: Any]
            let payload = action?["payload"] as? [String: Any]
            let value = (payload?["factor"] ?? payload?["value"]) as? Double
            return (action?["name"] as? String ?? "?") + (value.map { " " + String(format: "%.3f", $0) } ?? "")
        }
    }
    private func pinch(_ factor: Double, _ x: Double = 0) -> [String: ParameterValue] {
        ["factor": .number(factor), "x": .number(x), "y": .number(0)]
    }

    func testNoActionIsLostOnAPageThatIsSlow() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for _ in 0..<100 { bar.perform("zoomStep", pinch(1.006)) }
        XCTAssertEqual(actions(page), ["zoomStep 1.006"])
        for name in ["turn", "format", "done"] { bar.perform(name, nil) }
        XCTAssertEqual(actions(page), ["zoomStep 1.006", "zoomStep \(String(format: "%.3f", pow(1.006, 99)))", "turn", "format", "done"])
        for _ in 0..<200 { bar.perform("format", nil) }
        XCTAssertEqual(page.sent.count, 205)
    }

    func testZoomsThatWaitGoWhenTheOneBeforeIsAnswered() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for value in [1.1, 1.2, 1.3] { bar.perform("zoom", ["value": .number(value), "final": .bool(value == 1.3)]) }
        XCTAssertEqual(actions(page), ["zoom 1.100"])
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"ok\":true}")
        XCTAssertEqual(actions(page), ["zoom 1.100", "zoom 1.300"])
        // Another request does not overtake them.
        bar.perform("zoomStep", pinch(1.5))
        bar.perform("zoomStep", pinch(0.5))
        channel.send(PageAsksDragCancel()) { _ in }
        XCTAssertEqual(actions(page).suffix(3), ["zoomStep 1.500", "zoomStep 0.500", "?"])
    }

    func testWhatFinishesTheEditorWaitsForItsLastAction() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        var finished = 0
        channel.afterActions { finished += 1 }
        XCTAssertEqual(finished, 1, "nothing to wait for")
        for _ in 0..<40 { bar.perform("zoomStep", pinch(1.006)) }
        channel.send(PageAsksPing(text: "not an action")) { _ in }
        channel.afterActions { finished += 1 }
        XCTAssertEqual(actions(page), ["zoomStep 1.006", "zoomStep \(String(format: "%.3f", pow(1.006, 39)))", "?"])
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"ok\":true}")
        XCTAssertEqual(finished, 1, "the merged zoom is still on its way")
        page.say("\"type\":\"reply\",\"id\":\(page.id(1))", "{\"ok\":true}")
        XCTAssertEqual(finished, 2)
        // A page that goes answers nothing more, and holds nothing up.
        bar.perform("turn", nil)
        channel.afterActions { finished += 1 }
        XCTAssertEqual(finished, 2)
        channel.pageEnded()
        XCTAssertEqual(finished, 3)
    }

    func testEverySliderDragIsAStepOfItsOwn() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for (value, final) in [(1.1, false), (1.2, false), (1.3, true), (1.4, false), (1.5, false), (1.6, true)] {
            bar.perform("zoom", ["value": .number(value), "final": .bool(final)])
        }
        XCTAssertEqual(bar.waiting, [.to(1.3, final: true), .to(1.6, final: true)])
        XCTAssertEqual(page.sent.count, 1)
    }

    func testAnActionThePageDoesNotTakeIsLogged() {
        let (channel, page) = connected()
        var lines: [String] = []
        let bar = EditBarActions(page: channel, log: { lines.append($0) })
        bar.perform("turn", nil)
        page.say("\"type\":\"reply\",\"id\":\(page.id(0))", "{\"ok\":false}")
        XCTAssertEqual(lines, ["the page did not take turn"])
    }

    func testZoomsAboutTwoPointsAreOneAboutAPointBetween() throws {
        let first = EditBarActions.Zoom.by(1.2, x: 10, y: 0), second = EditBarActions.Zoom.by(1.5, x: 40, y: 8)
        guard case .by(let factor, let x, let y)? = first.followed(by: second) else { return XCTFail("not one zoom") }
        // Where a point of the page ends up, by the two and by the one.
        func moved(_ p: Double, _ factor: Double, _ about: Double) -> Double { about + (p - about) * factor }
        XCTAssertEqual(moved(moved(3, 1.2, 10), 1.5, 40), moved(3, factor, x), accuracy: 1e-9)
        XCTAssertEqual(moved(moved(3, 1.2, 0), 1.5, 8), moved(3, factor, y), accuracy: 1e-9)
        XCTAssertNil(first.followed(by: .by(0.9, x: 10, y: 0)), "the page stops each at its limit")
    }

    func testZoomsOfAPageThatWentAreNotForTheNext() {
        let (channel, page) = connected()
        let bar = EditBarActions(page: channel, log: { _ in })
        for _ in 0..<3 { bar.perform("zoomStep", pinch(1.1)) }
        page.name = "p2"
        page.sent = []
        channel.pageMayHaveChanged()
        XCTAssertEqual(page.types, ["welcome"])
        XCTAssertEqual(bar.waiting, [])
    }
}
