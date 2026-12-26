import XCTest
@testable import ImageFlowPictures

class LightroomTestCase: PicturesTestCase {
    private(set) var listener: LightroomListener!
    var file: URL { folder.appendingPathComponent("support/lightroom-bridge.json") }
    let uuid = FakeLightroomPlugin.uuid

    func listen(_ change: (inout LightroomListener.Options) -> Void = { _ in }) async throws {
        var options = LightroomListener.Options(file: file, version: "2.0.0")
        options.tick = 0.02
        change(&options)
        listener = LightroomListener(options)
        try await listener.start()
    }
    override func tearDown() async throws { await listener?.stop(); listener = nil; try await super.tearDown() }

    func reference(_ n: Int, catalog: String = FakeLightroomPlugin.catalog) -> PictureReference { .init(id: "p\(n)", locator: .lightroom(catalog: catalog, uuid: uuid(n))) }
    final class Log<Item: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Item] = []
        var all: [Item] { lock.withLock { items } }
        @Sendable func add(_ item: Item) { lock.withLock { items.append(item) } }
    }
}

final class LightroomListenerTests: LightroomTestCase {
    func testOnlyThisUserCanReadTheBridgeFile() async throws {
        try await listen()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        let bridge = try PictureJSON(parsing: Data(contentsOf: file))
        XCTAssertEqual(Set(try XCTUnwrap(bridge.object).keys), ["port", "token", "pid", "version"])
        XCTAssertEqual(names(file.deletingLastPathComponent()), ["lightroom-bridge.json"])
        await listener.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testRefusesOthers() async throws {
        try await listen { $0.maximumBody = 1000 }
        let plugin = FakeLightroomPlugin(file: file)
        try await plugin.readBridge()
        let hello = PictureJSON.object(["catalog": .object(["id": .string(FakeLightroomPlugin.catalog)]), "plugin": .object(["version": .string("1.3.1")])])
        func status(_ method: String, _ path: String, _ body: PictureJSON? = nil, token: String? = nil, host: String? = nil) async throws -> Int { try await plugin.call(method, path, body, token: token, host: host).status }
        let wrongToken = try await status("POST", "/lightroom/hello", hello, token: "wrong")
        let wrongHost = try await status("POST", "/lightroom/hello", hello, host: "evil.example")
        let noHello = try await status("GET", "/lightroom/jobs?session=x")
        let badHello = try await status("POST", "/lightroom/hello", .object(["catalog": .object(["id": .string("../x")])]))
        let noObject = try await status("POST", "/lightroom/hello", .array([]))
        let large = try await status("POST", "/lightroom/hello", .string(String(repeating: "x", count: 2000)))
        XCTAssertEqual([wrongToken, wrongHost, noHello, badHello, noObject, large], [401, 421, 409, 400, 400, 413])
        XCTAssertNil(listener.plugin)
        try await plugin.connect()
        let unknown = try await plugin.post("nonsense", [:]).status
        XCTAssertEqual(unknown, 404)
        await plugin.quit()
    }

    func testConnectsAndRunsJobs() async throws {
        try await listen()
        let events = Log<LightroomEvent>(), subscription = listener.subscribe(events.add), plugin = FakeLightroomPlugin(file: file)
        do { _ = try await listener.request("selection"); XCTFail() } catch { XCTAssertEqual(error as? LightroomError, .notConnected) }
        let hello = try await plugin.connect()
        XCTAssertEqual(hello.body["hold"], .number(25))
        XCTAssertEqual(hello.body["imageflow"], .string("2.0.0"))
        XCTAssertEqual(listener.plugin, LightroomPlugin(catalog: FakeLightroomPlugin.catalog, catalogName: "Photos.lrcat", version: "1.3.1", lightroom: "15.0"))
        // Several at once, each with its own answer.
        let listener = listener!
        let answers = try await withThrowingTaskGroup(of: PictureJSON.self) { group in
            for _ in 0..<5 { group.addTask { try await listener.request("selection") } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(answers.count, 5)
        do { _ = try await listener.request("nonsense"); XCTFail() } catch { XCTAssertEqual(error as? LightroomError, .failed("Lightroom Classic: It failed.")) }
        await plugin.quit()
        await eventually("gone") { events.all.count == 2 }
        XCTAssertNil(listener.plugin)
        subscription.cancel()
    }

    func testAJobEndsWhenItTimesOutIsCancelledOrThePluginGoes() async throws {
        try await listen { $0.closeGrace = 0.1 }
        let plugin = FakeLightroomPlugin(file: file), listener = listener!
        // A type for each, as the plugin may take the one that timed out or not.
        await plugin.update { $0.ignored = ["selection", "show", "render"] }
        try await plugin.connect()
        do { _ = try await listener.request("selection", timeout: 0.05); XCTFail() } catch { XCTAssertEqual(error as? LightroomError, .timedOut) }
        let cancelled = Task { try await listener.request("show") }
        await eventually("asked") { await plugin.types().contains("show") }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        // Lightroom crashes: its poll breaks off and none follows.
        let lost = Task { try await listener.request("render") }
        await eventually("asked") { await plugin.types().contains("render") }
        await plugin.quit(saying: false)
        do { _ = try await lost.value; XCTFail() } catch { XCTAssertEqual(error as? LightroomError, .offline("Lightroom Classic stopped responding.")) }
        XCTAssertNil(listener.plugin)
        // And comes back.
        try await plugin.connect()
        XCTAssertNotNil(listener.plugin)
        await plugin.quit()
    }

    func testASilentPluginIsGoneAfterItsGrace() async throws {
        let time = ManualClock()
        try await listen { $0.grace = 10; $0.closeGrace = 5; $0.hold = 0.05; $0.now = { time.date } }
        let plugin = FakeLightroomPlugin(file: file)
        try await plugin.connect()
        // Held polls end and follow one another, each of them good for another grace.
        for _ in 0..<4 {
            time.advance(.seconds(6))
            // The first may have been answered before; the second was asked for since.
            let polls = await plugin.polls
            await eventually("polled again") { await plugin.polls > polls + 1 }
        }
        XCTAssertNotNil(listener.plugin)
        await plugin.quit(saying: false)
        await eventually("gone") { time.advance(.seconds(1)); return self.listener.plugin == nil }
    }

    func testReceivesPhotosSentAndChanged() async throws {
        try await listen()
        let events = Log<LightroomEvent>(), subscription = listener.subscribe(events.add), plugin = FakeLightroomPlugin(file: file)
        try await plugin.connect()
        let sent = try await plugin.post("send", ["catalog": .string(FakeLightroomPlugin.catalog), "photos": .array([.object(["uuid": .string(uuid(1)), "name": .string("a.ARW")])])])
        XCTAssertEqual(sent.status, 202)
        XCTAssertEqual(sent.body["accepted"], .number(1))
        let other = try await plugin.post("send", ["catalog": .string("OTHER-CATALOG"), "photos": .array([.object(["uuid": .string(uuid(1))])])])
        XCTAssertEqual(other.status, 400)
        _ = try await plugin.post("changes", ["uuids": .array([.string(uuid(2)), .string("no good")])])
        await eventually("told") { events.all.count == 3 }
        XCTAssertEqual(events.all, [.connection, .sent(.init(catalog: FakeLightroomPlugin.catalog, photos: [.init(uuid: uuid(1), name: "a.ARW")])), .changed([uuid(2)])])
        subscription.cancel()
        await plugin.quit()
    }

    private func bridge() throws -> (port: Int, token: String) {
        let json = try PictureJSON(parsing: Data(contentsOf: file))
        return (json["port"]!.integer!, json["token"]!.string!)
    }
    private func connect(_ port: Int) -> Int32 {
        let socket = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), time = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        address.sin_family = sa_family_t(AF_INET); address.sin_port = in_port_t(port).bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
        XCTAssertEqual(withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }, 0)
        return socket
    }
    private func write(_ text: String, to socket: Int32) { _ = text.withCString { send(socket, $0, strlen($0), 0) } }
    /// What comes until the other end closes, or until nothing came for half a minute.
    private func read(_ socket: Int32) -> (data: Data, isClosed: Bool) {
        var answer = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = recv(socket, &buffer, buffer.count, 0)
            if count <= 0 { return (answer, count == 0) }
            answer.append(contentsOf: buffer[..<count])
        }
    }

    func testAListenerThatFailsStartsAgain() async throws {
        try await listen { $0.restart = 0.05 }
        let before = try bridge(), plugin = FakeLightroomPlugin(file: file)
        try await plugin.connect()
        listener.failed()
        await eventually("gone") { self.listener.plugin == nil }
        await eventually("again") { (try? self.bridge()).map { $0.token != before.token } ?? false }
        try await plugin.connect()
        XCTAssertNotNil(listener.plugin)
        await plugin.quit()
        // One that was stopped stays stopped, and leaves no file.
        listener.failed()
        await listener.stop()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}

final class LightroomProviderTests: LightroomTestCase {
    private func previews(_ provider: LightroomProvider, _ pictures: [PictureReference], _ rendering: PreviewRendering = .fallback) async -> [String: PictureMade] {
        let made = Made()
        await provider.previews(of: pictures, rendering: rendering, staging: folder) { await made.add($0, $1) }
        return await made.all
    }
    private func problem(_ observation: PictureObservation) -> PictureProblem? { if case .failure(let problem) = observation { return problem }; return nil }

    func testPreviewsComeInBatches() async throws {
        try await listen()
        let provider = LightroomProvider(listener: listener), plugin = FakeLightroomPlugin(file: file)
        await plugin.update { for n in 1...30 { $0.photos[FakeLightroomPlugin.uuid(n)] = .init(width: 300, height: 200) }; $0.refused = [FakeLightroomPlugin.uuid(3)] }
        try await plugin.connect()
        let made = await previews(provider, (1...31).map { reference($0) } + [PictureReference(id: "twice", locator: reference(1).locator)])
        XCTAssertEqual(made.count, 32)
        XCTAssertEqual(made["p31"], .unavailable(LightroomProvider.gone))
        guard case .file(let kept)? = made["p1"], case .file(let rendered)? = made["p3"], case .file(let twice)? = made["twice"] else { return XCTFail() }
        XCTAssertTrue(kept.kept && kept.sized)
        XCTAssertEqual(kept.before, kept.after)
        // Lightroom kept none of this one, so it was rendered.
        XCTAssertFalse(rendered.kept)
        // One photo twice in the book has two files.
        XCTAssertNotEqual(kept.file, twice.file)
        let types = await plugin.types()
        XCTAssertEqual(types, ["thumbnails", "thumbnails", "render"])
        // With an older picture there is no render: the photo is being edited.
        let never = await previews(provider, [reference(3)], .never)
        XCTAssertEqual(never["p3"], .deferred)
        await plugin.quit()
    }

    func testAFileOutsideTheFolderIsRefused() async throws {
        try await listen()
        let provider = LightroomProvider(listener: listener), plugin = FakeLightroomPlugin(file: file), other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        await plugin.update { $0.photos[FakeLightroomPlugin.uuid(1)] = .init(width: 300, height: 200); $0.outside = other }
        try await plugin.connect()
        let made = await previews(provider, [reference(1)])
        guard case .unavailable(let problem)? = made["p1"] else { return XCTFail() }
        XCTAssertEqual(problem.state, .unreadable)
        await plugin.quit()
    }

    private func book(_ provider: LightroomProvider, _ facts: PictureFactMemory) throws -> BookPictures {
        BookPictures(providers: [provider], store: try store(), facts: facts, staging: folder.appendingPathComponent("staging"), pace: .init(quiet: .milliseconds(20), most: .milliseconds(100), events: .milliseconds(10)))
    }

    /// As after a sleep, or a poll that failed: the plugin has forgotten the job it had.
    func testAJobOutDuringASecondHelloIsAskedForAgain() async throws {
        try await listen()
        let provider = LightroomProvider(listener: listener), plugin = FakeLightroomPlugin(file: file, version: "1.0.0")
        await plugin.update { $0.photos[FakeLightroomPlugin.uuid(1)] = .init(width: 300, height: 200); $0.ignored = ["render"] }
        try await plugin.connect()
        let book = try book(provider, PictureFactMemory())
        await book.open([reference(1)])
        await eventually("asked") { await plugin.types().contains("render") }
        await plugin.update { $0.ignored = [] }
        try await plugin.connect()
        await eventually("there", within: 30) { await book.states["p1"]?.isAvailable == true }
        // Not for another catalog, where the photo means nothing.
        await plugin.update { $0.ignored = ["selection"] }
        let asked = Task { try await provider.selection() }
        await eventually("asked") { await plugin.types().contains("selection") }
        try await plugin.connect(catalog: "ANOTHER-CATALOG")
        do { _ = try await asked.value; XCTFail() } catch { XCTAssertEqual(error as? LightroomError, .offline("Another Lightroom catalog was opened.")) }
        await book.close()
        await plugin.quit()
    }

    /// A book from the plugin to the store: an edit, one in Develop, a mark, and Lightroom gone.
    func testABookOfLightroomPhotos() async throws {
        try await listen()
        let provider = LightroomProvider(listener: listener), plugin = FakeLightroomPlugin(file: file), facts = PictureFactMemory(), store = try store()
        await plugin.update { for n in 1...3 { $0.photos[FakeLightroomPlugin.uuid(n)] = .init() } }
        try await plugin.connect()
        let book = BookPictures(providers: [provider], store: store, facts: facts, staging: folder.appendingPathComponent("staging"), pace: .init(quiet: .milliseconds(20), most: .milliseconds(100), events: .milliseconds(10)))
        await book.open((1...3).map { reference($0) })
        await book.settle()
        let before = (1...3).map { facts.fact("p\($0)")! }
        XCTAssertEqual(before[0].revisions, .init(revision: "1:6000x4000", contentRevision: "develop-0"))

        await plugin.update {
            for n in 1...3 { $0.photos[FakeLightroomPlugin.uuid(n)]!.edits += 1 }
            $0.photos[FakeLightroomPlugin.uuid(1)]!.develop = 1
            $0.photos[FakeLightroomPlugin.uuid(1)]!.color = (0.9, 0.2, 0.2)
            // Lightroom still hands out the picture from before.
            $0.keptColor[FakeLightroomPlugin.uuid(1)] = (0.5, 0.5, 0.5)
            $0.photos[FakeLightroomPlugin.uuid(2)]!.develop = 1
            $0.refused = [FakeLightroomPlugin.uuid(2)]
            $0.photos[FakeLightroomPlugin.uuid(3)]!.rating = 4
        }
        _ = try await plugin.post("changes", ["uuids": .array((1...3).map { .string(uuid($0)) })])
        await eventually("edited") { facts.fact("p1")?.revisions?.contentRevision == "develop-1" }
        await book.settle()
        let states = await book.states
        XCTAssertNotEqual(facts.fact("p1")?.digest, before[0].digest)
        XCTAssertGreaterThan(colorAt(0.9, 0.9, of: try XCTUnwrap(store.bytes(facts.fact("p1")!.digest))).0, 220)
        XCTAssertEqual(states["p2"]?.isOutOfDate, true)
        XCTAssertEqual(facts.fact("p2")?.digest, before[1].digest)
        XCTAssertEqual(facts.fact("p3")?.digest, before[2].digest)
        XCTAssertEqual(facts.fact("p3")?.facts.extra?["rating"], .number(4))
        XCTAssertEqual(facts.fact("p3")?.revisions?.contentRevision, "develop-0")

        // Back in Library, Lightroom has a preview again, and the plugin says so.
        await plugin.update { $0.refused = []; $0.photos[FakeLightroomPlugin.uuid(2)]!.color = (0.2, 0.9, 0.2) }
        _ = try await plugin.post("changes", ["uuids": .array([.string(uuid(2))])])
        await eventually("current") { await book.states["p2"].map { $0.isAvailable && !$0.isOutOfDate } == true }

        await plugin.quit()
        await eventually("offline") { await book.states["p1"]?.problem?.state == .offline }
        let last = await book.states["p1"]?.fact
        XCTAssertEqual(last, facts.fact("p1"))
        await book.close()
    }
}

/// Answers `metadata` with one given row.
private actor RowsPlugin {
    private let plugin: FakeLightroomPlugin
    private var poll: Task<Void, Never>?
    init(file: URL) { plugin = FakeLightroomPlugin(file: file) }
    func start(row: PictureJSON) async throws {
        poll?.cancel()
        await poll?.value
        try await plugin.readBridge()
        let hello = try await plugin.call("POST", "/lightroom/hello", .object(["catalog": .object(["id": .string(FakeLightroomPlugin.catalog)]), "plugin": .object(["version": .string("1.3.1")])]))
        let session = hello.body["session"]!
        poll = Task { [plugin] in
            while !Task.isCancelled, let answer = try? await plugin.call("GET", "/lightroom/jobs?session=" + session.string!) {
                for job in answer.body["jobs"]?.array ?? [] {
                    _ = try? await plugin.call("POST", "/lightroom/results", .object(["session": session, "job": job["id"]!, "ok": .bool(true), "result": .object(["photos": .array([row])])]))
                }
            }
        }
    }
}
