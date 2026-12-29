import Foundation
import ImageFlowAgents
import ImageFlowBookCore
import XCTest
@testable import ImageFlowAgentLink

final class LinkTests: XCTestCase {
    private let none = object("{}")

    func testCallsAndReconnects() async throws {
        let place = try Place(self), link = place.link(self)
        let closed = await failure { try await link.call("list_books", self.none, as: "Test") }
        XCTAssertEqual(closed?.code, "CONNECTION_UNAVAILABLE")
        let first = try place.listener(self)
        let answer = try await link.call("list_projects", none, as: "Test")
        XCTAssertEqual(answer, books.record)
        first.stop()
        let gone = await failure { try await link.call("list_books", self.none, as: "Test") }
        XCTAssertEqual(gone?.code, "CONNECTION_UNAVAILABLE")
        _ = try place.listener(self, answer: { _, client in AgentValue(object(#"{"projects":[],"by":"\#(client.name)"}"#)) })
        let again = try await link.call("list_books", none, as: "Test")
        XCTAssertEqual(again["by"], .text("Test"))
    }

    func testAConnectionFileThatIsLeftOver() async throws {
        let place = try Place(self), left = try SocketFolder()
        defer { left.remove() }
        try FileManager.default.createDirectory(atPath: (place.file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try ConnectionFile(socket: left.socket, token: ConnectionFile.newToken()).write(to: place.file)
        let link = place.link(self)
        let problem = await failure { try await link.call("list_books", self.none, as: "Test") }
        XCTAssertEqual(problem?.code, "CONNECTION_UNAVAILABLE")
    }

    func testCancelTimeLimitAndSize() async throws {
        let place = try Place(self), started = Box(0), cancelled = Box(0)
        _ = try place.listener(self, answer: { call, _ in
            if case .listLibraryTemplates = call { return AgentValue(.record(Record([("filler", .text(ExactString(String(repeating: "x", count: 8 << 20))))]))) }
            started.change { $0 += 1 }
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.change { $0 += 1 }; throw error }
            return AgentValue(books)
        })
        let link = place.link(self)
        let call = Task { [none] in try await link.call("list_books", none, as: "Test") }
        try await eventually("it runs") { started.value == 1 }
        call.cancel()
        let problem = await failure { try await call.value }
        XCTAssertEqual(problem, .cancelled)
        try await eventually("the app is told") { cancelled.value == 1 }

        let large = await failure { try await link.call("list_library_templates", self.none, as: "Test") }
        XCTAssertEqual(large?.code, "PAYLOAD_TOO_LARGE")
        let long: Value = .record(Record([("project", .text(ExactString(String(repeating: "x", count: 1 << 20))))]))
        let request = await failure { try await link.call("inspect_book", long, as: "Test") }
        XCTAssertEqual(request?.code, "PAYLOAD_TOO_LARGE")

        var limits = AgentLimits()
        limits.call = 0.2
        let hasty = place.link(self, limits: limits)
        let late = await failure { try await hasty.call("list_books", self.none, as: "Test") }
        XCTAssertEqual(late, .timedOut)
        try await eventually("the app is told that, too") { cancelled.value == 2 }
    }

    func testHelpersOfAnotherVersionAreTold() async throws {
        let place = try Place(self)
        _ = try place.listener(self, version: "2.0.0", answer: { call, _ in
            if case .getAuthoringContext = call { return AgentValue(object(#"{"state":"error","error":{"code":"PROJECT_CLOSED","message":"Closed."}}"#)) }
            return AgentValue(books)
        })
        let current = place.link(self, version: "2.0.0"), older = place.link(self, version: "1.9.0")
        let plain = try await current.call("list_books", none, as: "Test")
        XCTAssertNil(plain["notice"])
        let told = try await older.call("list_books", none, as: "Test")
        let notice = try XCTUnwrap(told["notice"]?.text?.text)
        XCTAssertTrue(notice.contains("started by ImageFlow 1.9.0, and ImageFlow 2.0.0 is running"), notice)
        let templates = try await older.call("list_library_templates", none, as: "Test")
        XCTAssertNil(templates["notice"])
        let context = try await older.call("get_authoring_context", object(#"{"project":"a"}"#), as: "Test")
        XCTAssertNil(context["notice"])

        let dropped = await failure { try await current.call("import_sources", self.none, as: "Test") }
        XCTAssertEqual(dropped?.code, "INVALID_TOOL_ARGUMENTS")
        XCTAssertTrue(dropped?.message.contains("your client dropped them") ?? false)
        let wrong = await failure { try await current.call("import_sources", object(#"{"kind":"photo"}"#), as: "Test") }
        XCTAssertFalse(wrong?.message.contains("dropped") ?? true)
        let olderWrong = await failure { try await older.call("import_sources", self.none, as: "Test") }
        XCTAssertTrue(olderWrong?.message.contains("ImageFlow 1.9.0") ?? false)
    }

    func testTheAppsToolsReplaceTheHelpersOwn() async throws {
        let place = try Place(self), changes = Box(0)
        _ = try place.listener(self)
        let same = place.link(self, onTools: { changes.change { $0 += 1 } })
        try await same.connect(as: "Test")
        XCTAssertEqual(changes.value, 0)

        var older = ServedTools(contract)
        let fewer = object(#"{"tools":[{"name":"list_projects","title":"T","description":"D","readOnly":true,"input":{},"output":{}}],"formerNames":{"list_projects":"list_books"}}"#)
        XCTAssertTrue(older.adopt(fewer.record))
        // Such an app has the tool by the one name, and it is reached by both.
        XCTAssertEqual([older.nameForApp("list_books"), older.nameForApp("list_projects")], ["list_projects", "list_projects"])
        let link = place.link(self, tools: older, onTools: { changes.change { $0 += 1 } })
        try await link.connect(as: "Test")
        XCTAssertEqual(changes.value, 1)
        let tools = await link.tools
        XCTAssertEqual(tools.tools.count, AgentTool.allCases.count)
        XCTAssertEqual(tools.served("list_projects"), "list_books")
    }
}
