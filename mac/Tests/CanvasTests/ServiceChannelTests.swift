import XCTest
@testable import ImageFlowCanvas

/// The app's end of the channel to the document service: the request table, the service's own requests and the
/// decoding of the types generated from src/service-protocol.ts.
@MainActor
final class ServiceChannelTests: XCTestCase {
    /// What the channel wrote, one parsed message per line.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [Data] = []
        var broken = false

        func write(_ data: Data) throws {
            lock.lock()
            defer { lock.unlock() }
            if broken { throw NSError(domain: "pipe", code: 32, userInfo: [NSLocalizedDescriptionKey: "The pipe is closed."]) }
            XCTAssertEqual(data.last, 10)
            XCTAssertEqual(data.filter { $0 == 10 }.count, 1)
            lines.append(data.dropLast())
        }

        var messages: [[String: Any]] {
            lock.lock()
            defer { lock.unlock() }
            return lines.map { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] ?? [:] }
        }
    }

    private let wire = Wire()

    private func makeChannel() -> ServiceChannel {
        ServiceChannel(write: wire.write, log: { _ in })
    }

    private func line(_ json: String) -> Data { Data(json.utf8) }

    private func deliver(_ channel: ServiceChannel, _ json: String) {
        channel.receive(line(json))?()
    }

    private func open(_ channel: ServiceChannel, book: String = "one") {
        channel.send(OpenBookRequest()) { _ in }
        deliver(channel, """
        {"kind":"response","id":\(wire.messages.count),"result":{"book":"\(book)","url":"u","cookieName":"c",
         "previews":[],"sidebar":{"ids":[],"movable":[],"swappable":[],"canUndo":false,"canRedo":false},
         "revision":"r1","history":{"canUndo":false,"canRedo":false}}}
        """)
    }

    func testRepliesOutOfOrderReachTheirOwnRequests() {
        let channel = makeChannel()
        var opened: [Int] = []
        let first = channel.send(OpenSheetRequest(sheet: 1)) { opened.append((try? $0.get().sheet) ?? -1) }
        let second = channel.send(OpenSheetRequest(sheet: 2)) { opened.append((try? $0.get().sheet) ?? -1) }
        XCTAssertNotEqual(first, second)
        deliver(channel, #"{"kind":"response","id":2,"result":{"sheet":2}}"#)
        deliver(channel, #"{"kind":"response","id":1,"result":{"sheet":1}}"#)
        XCTAssertEqual(opened, [2, 1])
        // A second reply to the same request answers nothing.
        XCTAssertNil(channel.receive(line(#"{"kind":"response","id":1,"result":{"sheet":1}}"#)))
    }

    func testRequestsAboutABookNameItsHandle() {
        let channel = makeChannel()
        channel.send(HelloRequest(protocolVersion: ServiceProtocol.version)) { _ in }
        open(channel)
        channel.send(GetAssetsRequest()) { _ in }
        channel.send(SetParameterRequest(sheet: 0, key: "gap", value: .null)) { _ in }
        let messages = wire.messages
        XCTAssertEqual(messages.map { $0["op"] as? String }, ["hello", "openBook", "getAssets", "setParameter"])
        XCTAssertEqual(messages.map { $0["book"] as? String }, [nil, nil, "one", "one"])
        XCTAssertEqual(messages.map { $0["id"] as? Int }, [1, 2, 3, 4])
        XCTAssertEqual((messages[1]["params"] as? [String: Any])?.count, 0)
        // Null is a value a parameter may be set to; an absent optional is left out.
        let params = messages[3]["params"] as? [String: Any]
        XCTAssertTrue(params?["value"] is NSNull)
        XCTAssertNil(params?["page"])
    }

    func testALineThatCannotBeReadFailsOnlyItsOwnRequest() {
        let channel = makeChannel()
        var results: [Int: String] = [:]
        for sheet in 1...4 {
            channel.send(OpenSheetRequest(sheet: sheet)) { result in
                switch result {
                case .success: results[sheet] = "opened"
                case .failure(let failure): results[sheet] = failure.message
                }
            }
        }
        XCTAssertNil(channel.receive(line("this is not JSON")))
        XCTAssertNil(channel.receive(line(#"{"kind":"response","result":{"sheet":1}}"#)))
        // A result that does not match its type, and a message broken in another way that still names its request.
        deliver(channel, #"{"kind":"response","id":2,"result":{"sheet":"two"}}"#)
        deliver(channel, #"{"kind":7,"id":3}"#)
        XCTAssertEqual(results, [2: ServiceFailure.unreadable.message, 3: ServiceFailure.unreadable.message])
        deliver(channel, #"{"kind":"response","id":4,"error":{"message":"Invalid spread"}}"#)
        deliver(channel, #"{"kind":"response","id":1,"result":{"sheet":1}}"#)
        XCTAssertEqual(results[1], "opened")
        XCTAssertEqual(results[4], "Invalid spread")
    }

    func testAReplyCutShortFailsTheRequestItNames() {
        let channel = makeChannel()
        var results: [Int: String] = [:]
        for sheet in 1...2 {
            channel.send(OpenSheetRequest(sheet: sheet)) { result in
                if case .failure(let failure) = result { results[sheet] = failure.message } else { results[sheet] = "opened" }
            }
        }
        // Cut off, and with something else written into the middle of it.
        deliver(channel, #"{"kind":"response","id":1,"result":{"she"#)
        XCTAssertEqual(results, [1: ServiceFailure.unreadable.message])
        // Not a reply as the service writes one: it names no request.
        XCTAssertNil(channel.receive(line(#"{"id":2,"kind":"response","resu"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"response","id":x"#)))
        deliver(channel, #"{"kind":"response","id":2,"result":{"sheet":2}}"#)
        XCTAssertEqual(results[2], "opened")
    }

    func testRequestsStillWaitingFailWhenTheServiceEnds() {
        let channel = makeChannel()
        var results: [String] = []
        channel.send(OpenSheetRequest(sheet: 1)) { result in
            if case .failure(let failure) = result { results.append("1: " + failure.message) }
        }
        channel.send(GetLightroomConnectionRequest()) { result in
            if case .failure(let failure) = result { results.append("2: " + failure.message) }
        }
        deliver(channel, #"{"kind":"response","id":1,"result":{"sheet":1}}"#)
        for deliver in channel.fail(waiting: "The document service stopped.") { deliver() }
        XCTAssertEqual(results, ["2: The document service stopped."])
        // Each fails once.
        XCTAssertTrue(channel.fail(waiting: "again").isEmpty)
    }

    func testCancelNamesARequestInFlightAndNothingElse() {
        let channel = makeChannel()
        var results: [ExportResult] = []
        let export = channel.send(ExportBookRequest()) { if let value = try? $0.get() { results.append(value) } }
        channel.cancel(export + 1)
        channel.cancel(export)
        XCTAssertEqual(wire.messages.last?["kind"] as? String, "cancel")
        XCTAssertEqual(wire.messages.last?["id"] as? Int, export)
        XCTAssertEqual(wire.messages.count, 2)
        deliver(channel, #"{"kind":"response","id":1,"result":{"cancelled":true}}"#)
        XCTAssertEqual(results.first?.cancelled, true)
        channel.cancel(export)
        XCTAssertEqual(wire.messages.count, 2)
    }

    func testAFailedWriteFailsTheRequestAndACloseDropsIt() async {
        let channel = makeChannel()
        var replied = false
        channel.send(OpenSheetRequest(sheet: 1)) { _ in replied = true }
        channel.close()
        XCTAssertNil(channel.receive(line(#"{"kind":"response","id":1,"result":{"sheet":1}}"#)))
        XCTAssertFalse(replied)

        wire.broken = true
        let failed = expectation(description: "the request fails")
        channel.send(OpenSheetRequest(sheet: 2)) { result in
            XCTAssertEqual(result, .failure(ServiceFailure(message: "The pipe is closed.")))
            failed.fulfill()
        }
        await fulfillment(of: [failed], timeout: 5)
    }

    func testEventsOfTheOpenBookArrive() {
        let channel = makeChannel()
        var events: [ServiceEvent] = []
        channel.onEvent = { events.append($0) }
        open(channel)
        deliver(channel, #"{"kind":"event","event":"exportProgress","book":"one","data":{"text":"Rendering…","done":1,"total":4}}"#)
        XCTAssertNil(channel.receive(line(#"{"kind":"event","event":"exportProgress","book":"two","data":{"text":"x"}}"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"event","event":"later","book":"one","data":{}}"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"event","event":"exportProgress","book":"one","data":{}}"#)))
        XCTAssertEqual(events, [.exportProgress(ServiceProgress(text: "Rendering…", done: 1, total: 4))])
    }

    func testAReportLastsUnlessSomethingMayLoadTheNextTime() throws {
        func isLasting(_ state: String, _ issues: String) throws -> Bool {
            try JSONDecoder().decode(CheckReport.self, from: Data(#"{"state":"\#(state)","revision":null,"issues":[\#(issues)]}"#.utf8)).isLasting
        }
        let empty = #"{"code":"photo-box-empty","severity":"warning","message":"Empty","occurrences":[{"spread":"a","where":"Pages 2–3","page":"left"}]}"#
        XCTAssertTrue(try isLasting("ready", empty))
        XCTAssertFalse(try isLasting("error", ""))
        XCTAssertFalse(try isLasting("ready", empty + #",{"code":"rendered-image-failed","severity":"error","message":"No map"}"#))
        XCTAssertTrue(try isLasting("ready", #"{"code":"rendered-image-failed","severity":"error","message":"No map","needsPermission":true}"#))
        XCTAssertTrue(try isLasting("ready", #"{"code":"typescript-error","severity":"error","message":"Wrong"}"#))
        XCTAssertFalse(try isLasting("ready", #"{"code":"typescript-timeout","severity":"error","message":"Too long"}"#))
    }

    func testTheServiceCanAskTheApp() async {
        let channel = makeChannel()
        channel.answer(PingRequest.self) { PingResult(message: $0.message) }
        XCTAssertNil(channel.receive(line(#"{"kind":"request","id":1,"op":"ping","params":{"message":"hi"}}"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"request","id":2,"op":"print","params":{}}"#)))
        await until { self.wire.messages.count == 2 }
        let replies = wire.messages.sorted { ($0["id"] as? Int ?? 0) < ($1["id"] as? Int ?? 0) }
        XCTAssertEqual((replies[0]["result"] as? [String: Any])?["message"] as? String, "hi")
        XCTAssertNil(replies[0]["error"])
        XCTAssertNotNil((replies[1]["error"] as? [String: Any])?["message"])
    }

    func testTheServiceCanCancelWhatItAsked() async {
        let channel = makeChannel()
        channel.answer(PingRequest.self) { request in
            try await Task.sleep(for: .seconds(60))
            return PingResult(message: request.message)
        }
        XCTAssertNil(channel.receive(line(#"{"kind":"request","id":1,"op":"ping","params":{"message":"hi"}}"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"cancel","id":9}"#)))
        XCTAssertNil(channel.receive(line(#"{"kind":"cancel","id":1}"#)))
        await until { !self.wire.messages.isEmpty }
        XCTAssertEqual((wire.messages.first?["error"] as? [String: Any])?["message"] as? String, "Cancelled.")
    }

    func testLinesEndAtNewlinesOnly() {
        var buffer = LineBuffer()
        let text = "{\"a\":\"one\u{2028}two\"}\n{\"b\":2}\n{\"c\""
        let bytes = Data(text.utf8)
        var lines: [Data] = []
        // Chunks that cut a character and a line in two.
        for start in stride(from: 0, to: bytes.count, by: 3) {
            lines += buffer.append(bytes.subdata(in: start..<min(start + 3, bytes.count)))
        }
        XCTAssertEqual(lines.map { String(decoding: $0, as: UTF8.self) }, ["{\"a\":\"one\u{2028}two\"}", "{\"b\":2}"])
        XCTAssertEqual(buffer.append(Data(":3}\n".utf8)), [Data("{\"c\":3}".utf8)])
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }
}
