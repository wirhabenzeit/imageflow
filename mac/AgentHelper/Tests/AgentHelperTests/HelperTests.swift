import Foundation
import ImageFlowAgentLink
import ImageFlowBookCore
import MCP
import System
import XCTest
@testable import AgentHelper
@testable import ImageFlowAgents

/// The helper with an app's listener in the same process, spoken to in JSON as a client writes it.
final class HelperTests: XCTestCase {
    private static let mac = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../..").standardizedFileURL
    private static let catalog = mac.appendingPathComponent("Tests/AgentsTests/Fixtures/mcp-catalog.json")
    private static let skills = mac.appendingPathComponent("../skills").standardizedFileURL

    /// An agent's end of the connection.
    private final class Agent {
        let connectionFile: String
        private let transport: StdioTransport, run: Task<Void, any Swift.Error>
        private var messages: AsyncThrowingStream<Data, any Swift.Error>.AsyncIterator
        private(set) var notifications: [String] = []

        init(_ test: XCTestCase, contract: AgentContract = AgentContract(), skills: URL? = nil) async throws {
            let folder = NSTemporaryDirectory() + "if-helper-test-" + UUID().uuidString
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            connectionFile = folder + "/connection.json"
            // Not `InMemoryTransport`, which drops what is sent before the other end is connected.
            let (toHelper, toAgent) = (try FileDescriptor.pipe(), try FileDescriptor.pipe())
            let client = StdioTransport(input: toAgent.readEnd, output: toHelper.writeEnd), server = StdioTransport(input: toHelper.readEnd, output: toAgent.writeEnd)
            let helper = try await AgentHelper(connectionFile: connectionFile, version: "1.0.0", contract: contract, skills: skills, transport: server)
            let run = Task { try await helper.run() }
            try await client.connect()
            (transport, self.run, messages) = (client, run, await client.receive().makeAsyncIterator())
            test.addTeardownBlock {
                await client.disconnect()
                try? toHelper.writeEnd.close()
                _ = await run.result
                for end in [toHelper.readEnd, toAgent.readEnd, toAgent.writeEnd] { try? end.close() }
                try? FileManager.default.removeItem(atPath: folder)
            }
        }
        func send(_ text: String) async throws { try await transport.send(Data(text.utf8), options: TransportSendOptions()) }
        /// The answer to `id`; notifications before it are noted.
        func answer(_ id: Int) async throws -> JObject {
            while let data = try await messages.next() {
                let message = try XCTUnwrap(JSONParser.parse(data).object)
                if let method = message.string("method") { notifications.append(method) } else if message["id"].map({ String(decoding: JSONText.compact(ImageFlowBookCore.Value($0)), as: UTF8.self) }) == String(id) { return message }
            }
            throw CancellationError()
        }
        func ask(_ id: Int, _ method: String, _ parameters: String = "{}") async throws -> JObject {
            try await send(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(parameters)}"#)
            return try await answer(id)
        }
        func begin() async throws -> JObject {
            let answer = try await ask(0, "initialize", #"{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"Test agent","version":"1"}}"#)
            try await send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
            return try XCTUnwrap(answer.object("result"))
        }
        func call(_ id: Int, _ tool: String, _ arguments: String?) async throws -> JObject {
            let written = arguments.map { #","arguments":"# + $0 } ?? ""
            return try await ask(id, "tools/call", #"{"name":"\#(tool)"\#(written)}"#)
        }
    }
    private func listener(_ agent: Agent, _ answer: @escaping AgentListener.Answer) throws -> AgentListener {
        let listener = try AgentListener(connectionFile: agent.connectionFile, contract: AgentContract(), version: "1.0.0", answer: answer)
        addTeardownBlock { listener.stop() }
        return listener
    }
    private func isTrue(_ json: JSON?) -> Bool {
        if case .bool(true)? = json { return true }
        return false
    }
    private func code(_ answer: JObject) -> String? {
        XCTAssertTrue(isTrue(answer.object("result")?["isError"]))
        return answer.object("result")?.object("structuredContent")?.object("error")?.string("code")
    }
    private func sorted(_ json: JSON) throws -> Data {
        let any = try JSONSerialization.jsonObject(with: Data(JSONText.compact(ImageFlowBookCore.Value(json))))
        return try JSONSerialization.data(withJSONObject: any, options: .sortedKeys)
    }

    func testWhatItSaysWithoutTheApp() async throws {
        let agent = try await Agent(self, skills: Self.skills)
        let start = try await agent.begin()
        // The file is what agents have been told since 1.0, with what was added (mac/Tests/AgentsTests/ContractTests.swift).
        let catalog = try XCTUnwrap(JSONParser.parse(Data(contentsOf: Self.catalog)).object)
        XCTAssertEqual(start.string("instructions"), catalog.string("instructions"))
        XCTAssertEqual(start.object("serverInfo")?.string("name"), "imageflow")
        XCTAssertTrue(isTrue(start.object("capabilities")?.object("tools")?["listChanged"]))
        let list = try await agent.ask(1, "tools/list")
        let tools = try XCTUnwrap(list.object("result")?["tools"]), wanted = try XCTUnwrap(catalog["tools"])
        XCTAssertEqual(try sorted(tools), try sorted(wanted))
        let closed = try await agent.call(2, "list_books", "{}")
        XCTAssertEqual(code(closed), "CONNECTION_UNAVAILABLE")
        let resources = try await agent.ask(3, "resources/list")
        let first = resources.object("result")?.array("resources")?.items.first?.object
        XCTAssertEqual(first?.string("uri")?.hasSuffix("imageflow-templates/SKILL.md"), true)
    }

    func testCallsReachTheAppAsWritten() async throws {
        let agent = try await Agent(self), before = #"{"project":"p","docs":["package","authoring-workflow"]}"#
        let heard = Heard()
        _ = try listener(agent) { call, client in
            await heard.note(call, client.name)
            if case .checkBook = call {
                return AgentValue(ImageFlowBookCore.Value(try JSONParser.parse(#"{"state":"ready","image":{"data":"aW1hZ2U=","mimeType":"image/png","width":10}}"#)))
            }
            return AgentValue(ImageFlowBookCore.Value(try JSONParser.parse(#"{"z":1,"a":"é","error":{"code":"PROJECT_CLOSED","message":"Closed."}}"#)))
        }
        _ = try await agent.begin()
        let failed = try await agent.call(1, "get_authoring_context", before)
        XCTAssertEqual(code(failed), "PROJECT_CLOSED")
        let content = failed.object("result")?.array("content")?.items
        // The text keeps the app's order.
        XCTAssertEqual(content?.first?.object?.string("text"), #"{"z":1,"a":"é","error":{"code":"PROJECT_CLOSED","message":"Closed."}}"#)
        let picture = try await agent.call(2, "check_book", #"{"project":"p"}"#)
        let image = picture.object("result")?.array("content")?.items.last?.object
        XCTAssertEqual(image?.string("type"), "image")
        XCTAssertEqual(image?.string("data"), "aW1hZ2U=")
        XCTAssertNotNil(picture.object("result"))
        XCTAssertFalse(isTrue(picture.object("result")?["isError"]))
        // Without arguments, and by a former name.
        _ = try await agent.call(3, "list_books", nil)
        _ = try await agent.call(4, "list_projects", "{}")
        let calls = await heard.calls, names = await heard.names
        XCTAssertEqual(calls.map(\.tool), [.getAuthoringContext, .checkBook, .listBooks, .listBooks])
        XCTAssertEqual(Set(names), ["Test agent"])
        let unknown = try await agent.call(5, "no_such_tool", "{}")
        XCTAssertNotNil(unknown.object("error"))
    }
    private actor Heard {
        var calls: [AgentCall] = [], names: [String] = []
        func note(_ call: AgentCall, _ name: String) { calls.append(call); names.append(name) }
    }

    func testCallsTheSDKCannotRead() async throws {
        let agent = try await Agent(self)
        _ = try listener(agent) { _, _ in AgentValue(ImageFlowBookCore.Value(try JSONParser.parse(#"{"projects":[]}"#))) }
        _ = try await agent.begin()
        let half = try await agent.call(1, "list_books", #"{"a":"\ud800"}"#)
        XCTAssertEqual(code(half), "INVALID_TOOL_ARGUMENTS")
        let nested = String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)
        let deep = try await agent.call(2, "list_books", #"{"a":"# + nested + "}")
        XCTAssertEqual(code(deep), "INVALID_TOOL_ARGUMENTS")
        let long = try await agent.call(3, "list_books", #"{"a":""# + String(repeating: "x", count: 2 << 20) + #""}"#)
        XCTAssertEqual(code(long), "PAYLOAD_TOO_LARGE")
        let good = try await agent.call(4, "list_books", "{}")
        XCTAssertNotNil(good.object("result"))
        XCTAssertFalse(isTrue(good.object("result")?["isError"]))
    }

    func testCancelling() async throws {
        let agent = try await Agent(self), started = expectation(description: "started"), cancelled = expectation(description: "cancelled")
        _ = try listener(agent) { _, _ in
            started.fulfill()
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.fulfill(); throw error }
            return AgentValue(ImageFlowBookCore.Value(try JSONParser.parse("{}")))
        }
        _ = try await agent.begin()
        try await agent.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_books","arguments":{}}}"#)
        await fulfillment(of: [started], timeout: 10)
        try await agent.send(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        await fulfillment(of: [cancelled], timeout: 10)
    }

    func testToolsOfANewerApp() async throws {
        let agent = try await Agent(self, contract: AgentContract(tools: ToolSchema.all.dropLast()))
        _ = try listener(agent) { _, _ in AgentValue(ImageFlowBookCore.Value(try JSONParser.parse(#"{"projects":[]}"#))) }
        _ = try await agent.begin()
        _ = try await agent.call(1, "list_books", "{}")
        let list = try await agent.ask(2, "tools/list")
        XCTAssertEqual(list.object("result")?.array("tools")?.items.count, AgentTool.allCases.count)
        XCTAssertEqual(agent.notifications, ["notifications/tools/list_changed"])
    }
}
