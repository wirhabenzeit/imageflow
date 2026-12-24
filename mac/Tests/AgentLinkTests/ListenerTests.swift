import Darwin
import Foundation
import ImageFlowAgents
import ImageFlowBookCore
import XCTest
@testable import ImageFlowAgentLink

final class ListenerTests: XCTestCase {
    private func mode(_ path: String) -> mode_t? {
        var status = stat()
        return lstat(path, &status) == 0 ? status.st_mode & 0o777 : nil
    }

    func testIsPrivateAndLeavesNothing() async throws {
        let place = try Place(self), names = Box<[[String]]>([])
        let listener = try place.listener(self, onClients: { clients in names.change { $0.append(clients.map(\.name)) } })
        let file = try ConnectionFile.read(place.file), folder = (file.socket as NSString).deletingLastPathComponent
        XCTAssertEqual(mode(folder), 0o700)
        XCTAssertEqual(mode(file.socket), 0o600)
        XCTAssertEqual(mode(place.file), 0o600)
        XCTAssertFalse(folder.hasPrefix("/tmp"))
        let text = try String(contentsOfFile: place.file, encoding: .utf8)
        XCTAssertEqual(text, #"{"socket":"\#(file.socket)","token":"\#(file.token)"}"# + "\n")
        await assertRefused("CONNECTION_ALREADY_ENABLED") { try place.listener(self) }
        XCTAssertEqual(try ConnectionFile.read(place.file), file)

        let client = try RawClient(file)
        XCTAssertEqual(try client.greet(file.token).string("type"), "ready")
        try await eventually("the client is known") { names.value == [["Raw"]] }
        listener.stop()
        listener.stop()
        XCTAssertNil(client.next())
        XCTAssertEqual(names.value, [["Raw"], []])
        XCTAssertNil(mode(place.file))
        XCTAssertNil(mode(folder))
    }

    func testAnotherTokenOpensNothing() throws {
        let place = try Place(self), calls = Box(0)
        _ = try place.listener(self, answer: { _, _ in calls.change { $0 += 1 }; return AgentValue(books) })
        let file = try ConnectionFile.read(place.file)
        for token in [String(repeating: "0", count: 64), "", String(file.token.dropLast()), file.token + "0"] {
            let client = try RawClient(file)
            XCTAssertEqual(try client.greet(token).object("error")?.string("code"), "CONNECTION_UNAUTHORIZED")
            client.send(#"{"type":"call","id":"1","name":"list_books","args":{}}"#)
            XCTAssertNil(client.next())
        }
        // Calls before the greeting, and a greeting that is too long to be one.
        let early = try RawClient(file)
        early.send(#"{"type":"call","id":"1","name":"list_books","args":{}}"#)
        XCTAssertEqual(early.code(), "CONNECTION_UNAUTHORIZED")
        let long = try RawClient(file)
        long.send(String(repeating: "x", count: 5000))
        XCTAssertEqual(long.code(), "PAYLOAD_TOO_LARGE")
        XCTAssertNil(long.next())
        XCTAssertEqual(calls.value, 0)
    }

    func testSilentClientsAndTooManyAreSentAway() throws {
        let place = try Place(self)
        var limits = AgentLimits()
        // Long enough that a client that greets is not sent away for being slow when the Mac is busy.
        (limits.handshake, limits.clients) = (1, 2)
        _ = try place.listener(self, limits: limits)
        let file = try ConnectionFile.read(place.file)
        let silent = try RawClient(file), start = Date()
        XCTAssertNil(silent.next())
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        // Each greets right after it connects: the time for the greeting runs from the connection.
        let first = try RawClient(file)
        XCTAssertEqual(try first.greet(file.token).string("type"), "ready")
        let second = try RawClient(file)
        XCTAssertEqual(try second.greet(file.token).string("type"), "ready")
        let third = try RawClient(file)
        XCTAssertNil(third.next())
    }

    func testMessagesThatCannotBeRead() throws {
        let place = try Place(self)
        _ = try place.listener(self)
        let file = try ConnectionFile.read(place.file), client = try RawClient(file)
        _ = try client.greet(file.token)
        // What the core's JSON does not hold is an answer to that call, and the connection goes on.
        for (index, text) in [#""\ud800""#, String(repeating: "[", count: 5000) + String(repeating: "]", count: 5000)].enumerated() {
            client.send(#"{"type":"call","id":"\#(index)","name":"list_books","args":{"a":\#(text)}}"#)
            let reply = try XCTUnwrap(client.next())
            XCTAssertEqual(reply.string("id"), String(index))
            XCTAssertEqual(reply.object("error")?.string("code"), "INVALID_TOOL_ARGUMENTS")
        }
        client.send(#"{"type":"call","id":"3","name":"list_books","args":{}}"#)
        XCTAssertEqual(client.next()?.string("type"), "result")

        for (message, code) in [("{", "INVALID_MESSAGE"), ("[]", "INVALID_MESSAGE"), (#"{"type":"call","id":"","name":"list_books"}"#, "INVALID_MESSAGE"),
                                (#"{"type":"call","id":"1","name":"list_books","more":1}"#, "INVALID_MESSAGE"), (#"{"type":"cancel","id":"\ud800"}"#, "INVALID_MESSAGE"),
                                (String(repeating: "x", count: 1 << 20), "PAYLOAD_TOO_LARGE")] {
            let client = try RawClient(file)
            _ = try client.greet(file.token)
            client.send(message)
            XCTAssertEqual(client.code(), code, String(message.prefix(60)))
            XCTAssertNil(client.next())
        }
    }

    func testCallsAreCountedCancelledAndEnded() async throws {
        let place = try Place(self), started = Box(0), cancelled = Box(0)
        var limits = AgentLimits()
        (limits.runningCalls, limits.call) = (6, 3)
        _ = try place.listener(self, limits: limits, answer: { _, _ in
            started.change { $0 += 1 }
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.change { $0 += 1 }; throw error }
            return AgentValue(books)
        })
        let file = try ConnectionFile.read(place.file), client = try RawClient(file)
        func call(_ id: String, _ client: RawClient) { client.send(#"{"type":"call","id":"\#(id)","name":"list_books","args":{}}"#) }
        _ = try client.greet(file.token)
        for id in 1...4 { call(String(id), client) }
        call("1", client)
        XCTAssertEqual(client.code(), "DUPLICATE_REQUEST")
        call("5", client)
        XCTAssertEqual(client.code(), "CONNECTION_BUSY")
        try await eventually("four calls run") { started.value == 4 }
        client.send(#"{"type":"cancel","id":"2"}"#)
        let reply = try XCTUnwrap(client.next())
        XCTAssertEqual(reply.string("id"), "2")
        XCTAssertEqual(reply.object("error")?.string("code"), "CANCELLED")
        try await eventually("the call is told") { cancelled.value == 1 }

        let other = try RawClient(file)
        _ = try other.greet(file.token)
        for id in 1...4 { call(String(id), other) }
        XCTAssertEqual(other.code(), "AUTHORING_QUEUE_FULL")
        // The others are given up after 3 s.
        XCTAssertEqual(client.code(), "REQUEST_TIMEOUT")
        XCTAssertEqual(other.code(), "REQUEST_TIMEOUT")
        try await eventually("all have ended") { cancelled.value == started.value }
    }

    func testAConnectionThatClosesEndsItsCalls() async throws {
        let place = try Place(self), started = Box(0), cancelled = Box(0)
        _ = try place.listener(self, answer: { _, _ in
            started.change { $0 += 1 }
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.change { $0 += 1 }; throw error }
            return AgentValue(books)
        })
        let file = try ConnectionFile.read(place.file)
        var client: RawClient? = try RawClient(file)
        _ = try client?.greet(file.token)
        client?.send(#"{"type":"call","id":"1","name":"list_books","args":{}}"#)
        try await eventually("it runs") { started.value == 1 }
        client = nil
        try await eventually("it has ended") { cancelled.value == 1 }
    }

    func testAnOldBridgeGetsTheFormerNamesAsTools() throws {
        let place = try Place(self), called = Box<[AgentCall]>([])
        _ = try place.listener(self, answer: { call, _ in called.change { $0.append(call) }; return AgentValue(books) })
        let file = try ConnectionFile.read(place.file), client = try RawClient(file)
        _ = try client.greet(file.token)
        func catalog(_ arguments: String) throws -> JObject {
            client.send(#"{"type":"call","id":"c","name":"__imageflow_tool_catalog","args":\#(arguments)}"#)
            return try XCTUnwrap(client.next()?.object("result"))
        }
        func names(_ catalog: JObject) -> [String] { catalog.array("tools")?.items.compactMap { $0.object?.string("name") } ?? [] }
        let current = AgentTool.allCases.map(\.rawValue)
        let old = try catalog(#"{"bridge":"1.0.0-beta.30"}"#)
        XCTAssertEqual(names(old), current + ["apply_project_changes", "list_projects"])
        XCTAssertEqual(old.array("tools")?.items.last?.object?.string("description"), "Former name of list_books, which does the same: call that instead.")
        let new = try catalog(#"{"bridge":"1.0.0","formerNames":true}"#)
        XCTAssertEqual(names(new), current)
        XCTAssertEqual(new.array("tools")?.items.first?.object?.keys, ["name", "title", "description", "readOnly", "input", "output"])
        XCTAssertEqual(new.object("formerNames")?.string("list_projects"), "list_books")
        client.send(#"{"type":"call","id":"1","name":"list_projects","args":{}}"#)
        XCTAssertEqual(client.next()?.string("type"), "result")
        XCTAssertEqual(called.value, [.listBooks(ListBooksArguments())])
    }

    func testWhatAnAppThatCrashedLeft() throws {
        let place = try Place(self)
        // Its socket exists and nobody listens.
        let left = try SocketFolder()
        close(try UnixSocket.listen(at: left.socket))
        try FileManager.default.createDirectory(atPath: (place.file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let old = ConnectionFile(socket: left.socket, token: ConnectionFile.newToken())
        try old.write(to: place.file)
        chmod(place.file, 0o644)
        _ = try place.listener(self)
        let new = try ConnectionFile.read(place.file)
        XCTAssertNotEqual(new.token, old.token)
        XCTAssertNil(mode(left.path))
        // Only folders that a listener makes are ever removed.
        for socket in ["/Users/me/s", place.folder + "/s", left.path + "/../other/s", left.path + "x/more/s"] {
            XCTAssertNil(SocketFolder(leftBy: ConnectionFile(socket: socket, token: old.token)), socket)
        }
    }

    func testTheFileOfAnAppStartedSinceStays() throws {
        let place = try Place(self), listener = try place.listener(self)
        let other = ConnectionFile(socket: "/tmp/other/s", token: ConnectionFile.newToken())
        try other.write(to: place.file)
        listener.stop()
        XCTAssertEqual(ConnectionFile.found(at: place.file), other)
    }

    func testHelpersReadOnlyAPrivateFile() async throws {
        let place = try Place(self), path = place.folder + "/file", good = ConnectionFile(socket: "/tmp/x/s", token: String(repeating: "a", count: 64))
        await assertRefused("CONNECTION_UNAVAILABLE") { try ConnectionFile.read(path) }
        try good.write(to: path)
        XCTAssertEqual(try ConnectionFile.read(path), good)
        chmod(path, 0o640)
        await assertRefused("CONNECTION_DESCRIPTOR_INVALID") { try ConnectionFile.read(path) }
        chmod(path, 0o600)
        symlink(path, path + "-link")
        await assertRefused("CONNECTION_UNAVAILABLE") { try ConnectionFile.read(path + "-link") }
        mkfifo(path + "-pipe", 0o600)
        await assertRefused("CONNECTION_DESCRIPTOR_INVALID") { try ConnectionFile.read(path + "-pipe") }
        for text in ["{}", #"{"socket":"relative","token":"\#(good.token)"}"#, #"{"socket":"/tmp/s","token":"short"}"#, #"{"socket":"/\#(String(repeating: "x", count: 103))","token":"\#(good.token)"}"#] {
            XCTAssertNil(ConnectionFile(Array(text.utf8)), text)
        }
    }

    /// Clients that end their own half and take no reply, so that writing to them blocks.
    private func stuck(_ count: Int, _ file: ConnectionFile, endingTheirHalf: Bool = true) throws -> [RawClient] {
        try (0..<count).map { _ in
            let client = try RawClient(file)
            XCTAssertEqual(try client.greet(file.token).string("type"), "ready")
            for id in 1...3 { client.send(#"{"type":"call","id":"\#(id)","name":"__imageflow_tool_catalog","args":{}}"#) }
            if endingTheirHalf { client.endOwnHalf() }
            return client
        }
    }
    func testHalfClosedConnectionsCountUntilTheyAreGone() async throws {
        let place = try Place(self)
        _ = try place.listener(self)
        let file = try ConnectionFile.read(place.file), clients = try stuck(8, file)
        try await Task.sleep(for: .milliseconds(300))
        let ninth = try RawClient(file)
        ninth.send(#"{"type":"hello","token":"\#(file.token)","name":"Ninth"}"#)
        XCTAssertNil(ninth.next())
        XCTAssertLessThanOrEqual(served(at: file.socket), 9)
        // They are given a moment, and then there is room again.
        try await eventually("only the listening socket is left", within: 10) { served(at: file.socket) == 1 }
        let next = try RawClient(file)
        XCTAssertEqual(try next.greet(file.token).string("type"), "ready")
        withExtendedLifetime(clients) {}
    }
    func testStoppingLeavesNoDescriptor() async throws {
        let place = try Place(self), listener = try place.listener(self)
        let file = try ConnectionFile.read(place.file), clients = try stuck(4, file) + stuck(4, file, endingTheirHalf: false)
        try await Task.sleep(for: .milliseconds(300))
        listener.stop()
        // Sooner than the moment that a connection gets which ends by itself.
        try await eventually("nothing is left", within: 3) { served(at: file.socket) == 0 }
        withExtendedLifetime(clients) {}
    }
    func testAClientThatTakesNothingIsGivenUp() async throws {
        let place = try Place(self)
        var limits = AgentLimits()
        limits.stall = 0.3
        _ = try place.listener(self, limits: limits)
        let file = try ConnectionFile.read(place.file), clients = try stuck(1, file, endingTheirHalf: false)
        try await eventually("only the listening socket is left") { served(at: file.socket) == 1 }
        withExtendedLifetime(clients) {}
    }

    /// Connects until the socket takes no more, and keeps the connections.
    private func fill(_ path: String) -> [Int32] {
        var held: [Int32] = []
        while held.count < 200, let socket = UnixSocket.connect(to: path) { held.append(socket) }
        return held
    }
    func testABusyAppIsNotTakenForOneThatCrashed() async throws {
        let place = try Place(self), isBusy = DispatchSemaphore(value: 0)
        let listener = try AgentListener(connectionFile: place.file, contract: contract, onClients: { _ in isBusy.wait() }, answer: { _, _ in AgentValue(books) })
        let file = try ConnectionFile.read(place.file), client = try RawClient(file)
        // Its queue waits from here on, as all of an app does that is stopped.
        client.send(#"{"type":"hello","token":"\#(file.token)","name":"First"}"#)
        try await Task.sleep(for: .milliseconds(200))
        let held = fill(file.socket)
        XCTAssertLessThan(held.count, 200)
        await assertRefused("CONNECTION_ALREADY_ENABLED") { try place.listener(self) }
        XCTAssertEqual(ConnectionFile.found(at: place.file), file)
        XCTAssertNotNil(mode(file.socket))
        for socket in held { close(socket) }
        for _ in 0..<50 { isBusy.signal() }
        listener.stop()
        // Its place is free again.
        _ = try place.listener(self)
    }
    func testAnElectronAppThatIsBusy() async throws {
        let place = try Place(self), folder = try SocketFolder(), socket = folder.path + "/electron"
        try FileManager.default.createDirectory(atPath: (place.file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let file = ConnectionFile(socket: socket, token: ConnectionFile.newToken()), listening = try UnixSocket.listen(at: socket)
        try file.write(to: place.file)
        let held = fill(socket)
        XCTAssertLessThan(held.count, 200)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { while let one = UnixSocket.accept(listening) { close(one) } }
        await assertRefused("CONNECTION_ALREADY_ENABLED") { try place.listener(self) }
        XCTAssertEqual(ConnectionFile.found(at: place.file), file)
        for one in held + [listening] { close(one) }
        // Now it is gone.
        _ = try place.listener(self)
        unlink(socket)
        folder.remove()
    }
    func testAnAppThatCannotBeAskedIsLeftAlone() async throws {
        let place = try Place(self)
        try FileManager.default.createDirectory(atPath: (place.file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Connecting to what is no socket fails, but not because nobody listens.
        let other = ConnectionFile(socket: place.folder + "/f", token: ConnectionFile.newToken())
        try Data().write(to: URL(fileURLWithPath: other.socket))
        try other.write(to: place.file)
        await assertRefused("CONNECTION_FAILED") { try place.listener(self) }
        XCTAssertEqual(ConnectionFile.found(at: place.file), other)
    }
}
