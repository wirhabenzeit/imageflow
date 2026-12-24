import Darwin
import Foundation
import ImageFlowAgents
import ImageFlowBookCore
import XCTest
@testable import ImageFlowAgentLink

let contract: AgentContract = {
    let mac = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try! AgentContract(resources: mac.appendingPathComponent("Sources/Agents/Resources"))
}()
func object(_ text: String) -> Value { Value(try! JSONParser.parse(text)) }
let books = object(#"{"projects":[]}"#)

/// A place for the connection file of one test.
final class Place {
    let folder: String
    var file: String { folder + "/ImageFlow/mcp-connection.json" }
    init(_ test: XCTestCase) throws {
        folder = NSTemporaryDirectory() + "if-link-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let path = folder
        test.addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
    }
    func listener(_ test: XCTestCase, version: String? = nil, limits: AgentLimits = AgentLimits(), onClients: @escaping @Sendable ([AgentClient]) -> Void = { _ in },
                  answer: @escaping AgentListener.Answer = { _, _ in AgentValue(books) }) throws -> AgentListener {
        let listener = try AgentListener(connectionFile: file, contract: contract, version: version, limits: limits, onClients: onClients, answer: answer)
        test.addTeardownBlock { listener.stop() }
        return listener
    }
    func link(_ test: XCTestCase, version: String = "1", tools: ServedTools = ServedTools(contract), limits: AgentLimits = AgentLimits(), onTools: @escaping @Sendable () async -> Void = {}) -> AgentLink {
        let link = AgentLink(connectionFile: file, version: version, tools: tools, limits: limits, onTools: onTools)
        test.addTeardownBlock { await link.close() }
        return link
    }
}

/// A client that says whatever a test wants.
final class RawClient {
    private let socket: Int32
    private var buffer: [UInt8] = []
    init(_ file: ConnectionFile) throws {
        socket = try XCTUnwrap(UnixSocket.connect(to: file.socket))
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }
    deinit { close(socket) }
    func send(_ text: String) {
        let bytes = Array((text + "\n").utf8)
        var at = 0
        while at < bytes.count {
            let count = bytes.withUnsafeBytes { Darwin.write(socket, $0.baseAddress! + at, $0.count - at) }
            if count <= 0 { return }
            at += count
        }
    }
    /// Says that nothing more comes, as `shutdown` does, and stays.
    func endOwnHalf() { shutdown(socket, SHUT_WR) }
    func greet(_ token: String) throws -> JObject {
        send(#"{"type":"hello","token":"\#(token)","name":" Raw "}"#)
        return try XCTUnwrap(next())
    }
    /// The next message; nil once the app has closed the connection, or after 10 s.
    func next() -> JObject? {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Array(buffer[..<end])
                buffer.removeSubrange(...end)
                return try? JSONParser.parse(line).object
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(socket, &chunk, chunk.count)
            if count <= 0 { return nil }
            buffer += chunk[..<count]
        }
    }
    func code() -> String? { next()?.object("error")?.string("code") }
}

/// What several tasks write.
final class Box<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Element
    init(_ value: Element) { held = value }
    var value: Element { lock.withLock { held } }
    func change(_ body: (inout Element) -> Void) { lock.withLock { body(&held) } }
}
func eventually(_ what: String, within seconds: Int = 5, file: StaticString = #filePath, line: UInt = #line, _ test: () -> Bool) async throws {
    for _ in 0..<(seconds * 100) {
        if test() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Not in time: " + what, file: file, line: line)
}
/// The descriptors of this process that belong to the listener at `path`: its own, and one for each connection it has.
func served(at path: String) -> Int {
    (0..<Int32(2048)).filter { descriptor in
        var address = sockaddr_un(), size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let isSocket = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &size) } } == 0
        guard isSocket, address.sun_family == sa_family_t(AF_UNIX) else { return false }
        return withUnsafeBytes(of: address.sun_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == path
    }.count
}
func failure(_ body: () async throws -> some Any) async -> LinkError? {
    do { _ = try await body(); return nil } catch { return error as? LinkError ?? LinkError("OTHER", String(describing: error)) }
}
func assertRefused(_ code: String, file: StaticString = #filePath, line: UInt = #line, _ body: () async throws -> some Any) async {
    let problem = await failure(body)
    XCTAssertEqual(problem?.code, code, file: file, line: line)
}
