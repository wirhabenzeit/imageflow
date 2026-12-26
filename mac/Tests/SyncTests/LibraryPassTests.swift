import XCTest
import ImageFlowBookCore
@testable import ImageFlowLibrary
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
import ImageFlowTemplateCompiler

/// The template library of two Macs over one storage.
final class LibraryPassTests: XCTestCase {
    private func mac(_ name: String, _ store: any SyncStore, _ work: URL) throws -> LibraryMac { try LibraryMac(work.appendingPathComponent(name), store) }
    private func pair(_ store: any SyncStore) throws -> (LibraryMac, LibraryMac) {
        let work = try scratch()
        return (try mac("a", store, work), try mac("b", store, work))
    }
    private func assertProblem(_ expected: LibrarySyncError, line: UInt = #line, _ body: () async throws -> LibrarySyncOutcome) async {
        do { _ = try await body(); XCTFail("no error", line: line) } catch { XCTAssertEqual(error as? LibrarySyncError, expected, "\(error)", line: line) }
    }
    private func stores() throws -> [any SyncStore] { [MemoryStore(), CloudKitSyncStore(FakeCloudKit())] }

    func testVersionsAndRemovalsGoBothWays() async throws {
        for store in try stores() {
            let (a, b) = try pair(store)
            try await a.add("travel 1.0.0")
            var done = try await a.sync()
            XCTAssertEqual(done, outcome(sent: ["travel"]))
            done = try await b.sync()
            XCTAssertEqual(done, outcome(taken: ["travel"]))
            XCTAssertEqual(b.templates, ["travel": "travel 1.0.0"])
            XCTAssertEqual(try Data(contentsOf: b.root.appendingPathComponent("travel/template/fonts/a.woff2")), Data("font".utf8))
            for mac in [a, b] { done = try await mac.sync(); XCTAssertEqual(done, outcome()) }
            let stored = try await store.list("templates/").count
            XCTAssertEqual(stored, 2)

            try await b.add("travel 2.0.0 new")
            done = try await b.sync()
            XCTAssertEqual(done, outcome(sent: ["travel"]))
            done = try await a.sync()
            // Nothing of this Mac was lost, but what it had is in the Trash all the same.
            XCTAssertEqual(done, outcome(taken: ["travel"]))
            XCTAssertEqual(a.trashed.value, ["travel 1.0.0"])
            try await a.library.remove("travel")
            done = try await a.sync()
            XCTAssertEqual(done, outcome(sent: ["travel"]))
            done = try await b.sync()
            XCTAssertEqual(done, outcome(removed: ["travel"]))
            XCTAssertEqual(b.templates, [:])
            XCTAssertEqual(b.trashed.value, ["travel 1.0.0", "travel 2.0.0 new"])
            let c = try mac("c", store, scratch())
            done = try await c.sync()
            XCTAssertEqual(done, outcome())
        }
    }

    /// Two Macs change a template after the same version: the change that was stored last holds, and the other one is in the Trash of its Mac and in the storage.
    func testOfTwoChangesTheLaterOneHolds() async throws {
        for store in try stores() {
            let (a, b) = try pair(store)
            try await a.add("travel 1.0.0")
            try await a.sync()
            try await b.sync()
            try await b.add("travel 2.0.0 of b")
            try await a.add("travel 9.0.0 of a")
            try await a.sync()
            try await Task.sleep(for: .milliseconds(5))
            let done = try await b.sync(), revisions = try await store.revisions()
            XCTAssertEqual(done, outcome(sent: ["travel"]))
            // That of b does not claim to come after that of a, which it had not seen.
            XCTAssertEqual(revisions, [1, 2, 2])
            let lost = try await a.sync()
            XCTAssertEqual(lost, outcome(taken: ["travel"]))
            XCTAssertEqual(a.templates, ["travel": "travel 2.0.0 of b"])
            XCTAssertEqual(a.trashed.value.last, "travel 9.0.0 of a")
            let archives = try await store.list(TemplateOperation.archives).count
            XCTAssertEqual(archives, 3)

            // A Mac that never synced has one of its own: that does not win over a history, and the user hears of it.
            let c = try mac("c", store, scratch())
            try await c.add("travel 9.0.0 own")
            let first = try await c.sync()
            XCTAssertEqual(first, outcome(sent: ["travel"], taken: ["travel"], lost: ["travel"]))
            XCTAssertEqual(c.templates, ["travel": "travel 2.0.0 of b"])
            XCTAssertEqual(c.trashed.value, ["travel 9.0.0 own"])
        }
    }

    /// The user imports a version while another one is being fetched.
    func testAnImportMeanwhileIsKept() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await b.sync()
        try await a.add("travel 2.0.0")
        try await a.sync()
        b.store.step = { now, request in if now == .after, request.hasPrefix("download") { try await b.add("travel 3.0.0 mine") } }
        var done = try await b.sync()
        XCTAssertEqual(done, outcome())
        XCTAssertEqual(b.templates, ["travel": "travel 3.0.0 mine"])
        b.store.step = { _, _ in }
        done = try await b.sync()
        XCTAssertEqual(done, outcome(sent: ["travel"]))
        let revisions = try await store.revisions()
        XCTAssertEqual(revisions, [1, 2, 2])
        try await a.sync()
        XCTAssertEqual(a.templates, ["travel": "travel 3.0.0 mine"])
    }

    // MARK: Cut off

    /// The app ends when a change has been stored and its answer has not arrived, and after another was taken in but not noted. Nothing may be missing on any Mac, and nothing sent twice.
    func testAPassThatIsCutOffIsFinishedByTheNext() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        for text in ["coast 1.0.0", "gone 1.0.0", "travel 1.0.0"] { try await a.add(text) }
        try await a.sync()
        try await b.sync()
        try await b.add("travel 2.0.0")
        b.store.step = { now, request in if now == .after, request.hasPrefix("put templates/operations/travel") { throw SyncStoreError(.offline) } }
        await assertThrows(.offline) { try await b.sync() }
        let noted = try Data(contentsOf: b.record)
        // Another Mac goes on from the change that this one does not know to be stored.
        try await a.sync()
        for text in ["coast 2.0.0", "travel 3.0.0"] { try await a.add(text) }
        try await a.library.remove("gone")
        try await a.sync()
        b.restart()
        try await b.sync()
        let expected = ["coast": "coast 2.0.0", "travel": "travel 3.0.0"]
        XCTAssertEqual(b.templates, expected)
        try noted.write(to: b.record)
        b.restart()
        let done = try await b.sync(), revisions = try await store.revisions()
        XCTAssertEqual(done, outcome())
        XCTAssertEqual(b.templates, expected)
        XCTAssertEqual(b.trashed.value.sorted(), ["coast 1.0.0", "gone 1.0.0", "travel 1.0.0", "travel 2.0.0"])
        XCTAssertEqual(revisions, [1, 1, 1, 2, 2, 2, 3])
    }

    // MARK: The format

    /// What ImageFlow 1.x has stored for two templates, one of them removed since, and noted of it: this app goes on from there, and writes the same.
    func testRecordsOfImageFlow1() async throws {
        let store = MemoryStore(), (a, _) = try pair(store), remote = "0ff3945f-e6a4-4608-8b5a-023e69966235", hash = "8dc8f998e0c55ed9a038acc7b646301aa44f3bc5186e8b6da9480f1f36259188"
        let archive = "a7d5ed34b3fcc4e3e8b59031de71271df44a51888ee2c6466cbcafbf81e24363"
        let travel = #"{"operationId":"2825ea00-ef70-4e13-8471-ee138eea1bf5","revision":1,"state":{"archive":"\#(archive)","hash":"\#(hash)"},"templateId":"travel","version":1}"# + "\n"
        let coast = #"{"operationId":"f28f87ad-8e82-4bc5-89e5-d7564d1c7472","revision":2,"state":{"deleted":true},"templateId":"coast","version":1}"# + "\n"
        let noted = #"{"lastRemoteId":"\#(remote)","remotes":{"\#(remote)":{"coast":{"deleted":true,"revision":2},"travel":{"hash":"\#(hash)","revision":1}}},"version":1}"# + "\n"
        let packed = "UEsDBBQAAAgAAAAAIQDSCJTQBAAAAAQAAAANAAAAZm9udHMvYS53b2ZmMmZvbnRQSwMEFAAACAAAAAAhAJRa40EMAAAADAAAAAkAAABpbmRleC50c3h0cmF2ZWwgMS4wLjBQSwECFAMUAAAIAAAAACEA0giU0AQAAAAEAAAADQAAAAAAAAAAAAAApIEAAAAAZm9udHMvYS53b2ZmMlBLAQIUAxQAAAgAAAAAIQCUWuNBDAAAAAwAAAAJAAAAAAAAAAAAAACkgS8AAABpbmRleC50c3hQSwUGAAAAAAIAAgByAAAAYgAAAAAA"
        let stored = [RemoteKey.identity: Data((#"{"remoteId":"\#(remote)","version":1}"# + "\n").utf8), "templates/archives/" + archive: try XCTUnwrap(Data(base64Encoded: packed)),
                      "templates/operations/travel/1-2825ea00-ef70-4e13-8471-ee138eea1bf5.json": Data(travel.utf8), "templates/operations/coast/2-f28f87ad-8e82-4bc5-89e5-d7564d1c7472.json": Data(coast.utf8)]
        for (key, bytes) in stored { _ = try await store.putIfAbsent(key, .bytes(bytes)) }
        let done = try await a.sync()
        XCTAssertEqual(done, outcome(taken: ["travel"]))
        XCTAssertEqual(a.templates, ["travel": "travel 1.0.0"])
        XCTAssertEqual(String(decoding: try Data(contentsOf: a.record), as: UTF8.self), noted)
        for text in [travel, coast] { XCTAssertEqual(try TemplateOperation.read(stored: Data(text.utf8))?.stored(), Data(text.utf8)) }

        // What was removed after 1.x noted this is a removal by the user.
        try await a.library.remove("travel")
        let removed = try await a.sync()
        XCTAssertEqual(removed, outcome(sent: ["travel"]))

        // A newer format, or notes that cannot be read, stop all of it: nothing is taken for new or for removed.
        try await a.add("city 1.0.0")
        let id = UUID().uuidString.lowercased(), before = try await store.list("").count
        try Data(#"{"version":2,"remotes":{}}"#.utf8).write(to: a.record)
        await assertProblem(.unreadableRecord) { try await a.sync() }
        try Data(noted.utf8).write(to: a.record)
        _ = try await store.putIfAbsent("templates/operations/later/1-\(id).json", .bytes(Data(#"{"version":2,"operationId":"\#(id)","templateId":"later","revision":1,"state":{"deleted":true}}"#.utf8)))
        a.restart()
        await assertProblem(.newerFormat) { try await a.sync() }
        let after = try await store.list("").count
        XCTAssertEqual(after, before + 1)
        XCTAssertEqual(a.templates, ["city": "city 1.0.0"])
    }

    /// What cannot be read, or is not there for a moment, was not removed by the user.
    func testNothingIsRemovedElsewhereThatIsOnlyMissingHere() async throws {
        let store = MemoryStore(), (a, b) = try pair(store), files = FileManager.default
        for text in ["coast 1.0.0", "travel 1.0.0"] { try await a.add(text) }
        try await a.sync()
        try await b.sync()
        let all = ["coast": "coast 1.0.0", "travel": "travel 1.0.0"]

        // The whole library is gone, as from a new disk with the old settings.
        try files.removeItem(at: b.root)
        var done = try await b.sync()
        XCTAssertEqual(done, outcome(taken: ["coast", "travel"]))
        XCTAssertEqual(b.templates, all)

        // The files of one cannot be read.
        let index = b.root.appendingPathComponent("travel/template/index.tsx")
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
        done = try await b.sync()
        XCTAssertEqual(done.failed.map(\.template), ["travel"])
        XCTAssertEqual(done.sent + done.taken + done.removed, [])
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: index.path)

        // The library cannot be listed.
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: b.root.path)
        do { _ = try await b.sync(); XCTFail("listed") } catch {}
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: b.root.path)

        // An import that was cut off has moved it aside.
        try files.moveItem(at: b.root.appendingPathComponent("travel"), to: b.root.appendingPathComponent(".replaced-x"))
        for _ in 0..<2 {
            done = try await b.sync()
            XCTAssertEqual(done, outcome())
        }
        XCTAssertEqual(b.templates, all)
        XCTAssertEqual(b.leftovers, [])
        let revisions = try await store.revisions()
        XCTAssertEqual(revisions, [1, 1])
    }

    // MARK: What is wrong with one

    func testATemplateThatDoesNotFitItsRecordIsNotTaken() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await b.sync()
        func put(_ id: String, _ archive: Data, hash: String, digest: String? = nil) async throws {
            let digest = digest ?? SyncDigest.of(archive)
            _ = try await store.putIfAbsent(TemplateOperation.archives + digest, .bytes(archive))
            let operation = TemplateOperation(id: UUID().uuidString.lowercased(), template: id, revision: 2, state: .present(hash: hash, archive: digest))
            _ = try await store.putIfAbsent(operation.key, .bytes(operation.stored()))
        }
        let other = ["index.tsx": Data("other 1.0.0".utf8)], broken = ["index.tsx": Data("broken".utf8)]
        try await put("travel", TemplateArchive.data(of: other), hash: XCTUnwrap(TemplateSnapshot(files: other).templateHash))
        try await put("broken", TemplateArchive.data(of: broken), hash: XCTUnwrap(TemplateSnapshot(files: broken).templateHash))
        try await put("bytes", Data("no archive".utf8), hash: String(repeating: "a", count: 64))
        try await put("wrong", Data("not these".utf8), hash: String(repeating: "a", count: 64), digest: String(repeating: "b", count: 64))
        try await put("differs", TemplateArchive.data(of: ["index.tsx": Data("differs 1.0.0".utf8)]), hash: String(repeating: "a", count: 64))
        let missing = TemplateOperation(id: UUID().uuidString.lowercased(), template: "missing", revision: 1, state: .present(hash: String(repeating: "a", count: 64), archive: String(repeating: "c", count: 64)))
        _ = try await store.putIfAbsent(missing.key, .bytes(missing.stored()))
        _ = try await store.putIfAbsent("templates/operations/damaged/1-\(UUID().uuidString.lowercased()).json", .bytes(Data("{".utf8)))
        try await b.add("good 1.0.0")
        let done = try await b.sync()
        XCTAssertEqual(done.failed.map(\.template).sorted(), ["broken", "bytes", "damaged", "differs", "missing", "travel", "wrong"])
        XCTAssertEqual(done.sent, ["good"])
        XCTAssertEqual(b.templates, ["good": "good 1.0.0", "travel": "travel 1.0.0"])
        XCTAssertEqual(b.trashed.value, [])
        // One that is at fault is not fetched again; the one that is missing is.
        _ = b.store.requests()
        try await b.sync()
        XCTAssertEqual(b.store.requests().filter { $0.hasPrefix("download") }, ["download " + TemplateOperation.archives + String(repeating: "c", count: 64)])
    }

    func testWithoutATrashNothingIsReplaced() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        for text in ["gone 1.0.0", "travel 1.0.0"] { try await a.add(text) }
        try await a.sync()
        try await b.sync()
        try await a.add("travel 2.0.0")
        try await a.library.remove("gone")
        try await a.sync()
        b.hasNoTrash.change { $0 = true }
        var done = try await b.sync()
        XCTAssertEqual(done.failed.map(\.template), ["gone", "travel"])
        XCTAssertEqual(b.templates, ["gone": "gone 1.0.0", "travel": "travel 1.0.0"])
        b.hasNoTrash.change { $0 = false }
        done = try await b.sync()
        XCTAssertEqual(done, outcome(taken: ["travel"], removed: ["gone"]))
    }

    // MARK: The storage

    func testAnotherStorageIsOnlyTakenIfTheUserWantsIt() async throws {
        let first = MemoryStore(), second = MemoryStore(), (a, _) = try pair(first), c = try mac("c", second, scratch())
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await c.add("coast 1.0.0")
        try await c.sync()
        a.remote = SyncRemote(second)
        let before = try Data(contentsOf: a.record), stored = try await second.list("").count
        await assertProblem(.otherRemote) { try await a.sync() }
        XCTAssertEqual(try Data(contentsOf: a.record), before)
        let still = try await second.list("").count
        XCTAssertEqual(still, stored)
        let done = try await a.sync(adopts: true)
        // What is in neither was not removed: the library and the storage become one.
        XCTAssertEqual(done, outcome(sent: ["travel"], taken: ["coast"]))
        XCTAssertEqual(a.templates.count, 2)
        // An empty storage is another one, too, and is not written to.
        let empty = MemoryStore()
        a.remote = SyncRemote(empty)
        await assertProblem(.otherRemote) { try await a.sync() }
        let nothing = try await empty.list("").count
        XCTAssertEqual(nothing, 0)
    }

    // MARK: Trust

    /// ADR 0006: what may reach the network is said on each Mac, for exactly these files.
    func testATemplateOfAnotherMacIsNotTrusted() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        let trustA = LibraryTrust(file: a.folder.appendingPathComponent("trust.json")), trustB = LibraryTrust(file: b.folder.appendingPathComponent("trust.json"))
        try await a.add("travel 1.0.0")
        let found = await a.library.template("travel"), mine = try XCTUnwrap(found)
        try trustA.allow(mine.network, hash: mine.hash, id: mine.id, version: mine.version)
        try await a.sync()
        try await b.sync()
        let received = await b.library.template("travel"), its = try XCTUnwrap(received)
        XCTAssertEqual(its.hash, mine.hash)
        XCTAssertNil(trustB.sites(of: its, isOwn: false))
        // Nor is another version on a Mac that trusted this one.
        try await b.add("travel 2.0.0")
        try await b.sync()
        try await a.sync()
        let next = await a.library.template("travel")
        XCTAssertNil(trustA.sites(of: try XCTUnwrap(next), isOwn: false))
        let words = try await records(of: store)
        XCTAssertFalse(words.contains("maps.example"))
    }
    private func records(of store: any SyncStore) async throws -> String {
        var text = ""
        for entry in try await store.list("") where entry.key.hasSuffix(".json") { text += String(decoding: try await store.get(entry.key) ?? Data(), as: UTF8.self) }
        return text
    }
}
