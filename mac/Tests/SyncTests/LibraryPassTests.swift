import XCTest
import ImageFlowBookCore
@testable import ImageFlowLibrary
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
import ImageFlowTemplateCompiler

/// The template library over a storage: the cases of tests/template-library-sync.test.ts, and what can go wrong between the steps.
final class LibraryPassTests: XCTestCase {
    private func mac(_ name: String, _ store: any SyncStore, _ work: URL, builtIn: String? = nil) throws -> LibraryMac { try LibraryMac(work.appendingPathComponent(name), store, builtIn: builtIn) }
    private func pair(_ store: any SyncStore) throws -> (LibraryMac, LibraryMac) {
        let work = try scratch()
        return (try mac("a", store, work), try mac("b", store, work))
    }
    private func assertProblem(_ expected: LibrarySyncError, line: UInt = #line, _ body: () async throws -> LibrarySyncOutcome) async {
        do { _ = try await body(); XCTFail("no error", line: line) } catch { XCTAssertEqual(error as? LibrarySyncError, expected, "\(error)", line: line) }
    }
    private func stores() throws -> [any SyncStore] { [MemoryStore(), FolderStore(root: try scratch()), CloudKitSyncStore(FakeCloudKit())] }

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
        }
    }

    /// One that this Mac had before it ever synced does not win over a history.
    func testTheFirstSyncTakesWhatHasAHistory() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await a.add("travel 2.0.0")
        try await a.sync()
        try await b.add("travel 9.0.0 own")
        let done = try await b.sync()
        XCTAssertEqual(done, outcome(sent: ["travel"], taken: ["travel"], lost: ["travel"]))
        XCTAssertEqual(b.templates, ["travel": "travel 2.0.0"])
        XCTAssertEqual(b.trashed.value, ["travel 9.0.0 own"])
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

    /// Fails at each request in turn, before it is done and after, as when the app ends there; then starts again. Nothing may be missing on any Mac, and nothing sent twice.
    func testAPassThatIsCutOffAnywhereIsFinishedByTheNext() async throws {
        var at = 0, isOver = false
        while !isOver {
            for moment in [WatchedStore.Moment.before, .after] {
                let store = MemoryStore(), (a, b) = try pair(store)
                for text in ["coast 1.0.0", "gone 1.0.0", "travel 1.0.0"] { try await a.add(text) }
                try await a.sync()
                try await b.sync()
                try await a.add("coast 2.0.0")
                try await a.library.remove("gone")
                try await a.sync()
                try await b.add("travel 2.0.0")
                try await b.add("new 1.0.0")
                let count = Locked(0), stop = at
                b.store.step = { now, _ in if now == moment, count.change({ $0 += 1; return $0 - 1 }) == stop { throw SyncStoreError(.offline) } }
                do {
                    try await b.sync()
                    isOver = true
                } catch { XCTAssertEqual((error as? SyncStoreError)?.kind, .offline) }
                b.restart()
                try await b.sync()
                try await a.sync()
                let expected = ["coast": "coast 2.0.0", "new": "new 1.0.0", "travel": "travel 2.0.0"], where_ = "request \(at) \(moment)"
                XCTAssertEqual(b.templates, expected, where_)
                XCTAssertEqual(a.templates, expected, where_)
                XCTAssertEqual(b.trashed.value.sorted(), ["coast 1.0.0", "gone 1.0.0", "travel 1.0.0"], where_)
                let revisions = try await store.revisions()
                XCTAssertEqual(revisions, [1, 1, 1, 1, 2, 2, 2], where_)
            }
            at += 1
        }
        XCTAssertGreaterThan(at, 8)
    }

    /// The app ends after a template was taken in or sent, before that was noted.
    func testWhatWasNotNotedIsNoChangeOfTheUser() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        for text in ["gone 1.0.0", "travel 1.0.0"] { try await a.add(text) }
        try await a.sync()
        try await b.sync()
        let before = try Data(contentsOf: b.record)
        try await a.add("travel 2.0.0")
        try await a.library.remove("gone")
        try await a.sync()
        try await b.sync()
        try before.write(to: b.record)
        b.restart()
        var done = try await b.sync()
        XCTAssertEqual(done, outcome())
        XCTAssertEqual(b.templates, ["travel": "travel 2.0.0"])

        // The answer to a change was lost, and another Mac has made one after it: the older one is not repeated as a new one.
        let noted = try Data(contentsOf: b.record)
        try await b.add("travel 3.0.0")
        try await b.sync()
        try noted.write(to: b.record)
        try await a.sync()
        try await a.add("travel 4.0.0")
        try await a.sync()
        b.restart()
        done = try await b.sync()
        XCTAssertEqual(b.templates, ["travel": "travel 4.0.0"])
        let revisions = try await store.revisions()
        XCTAssertEqual(revisions, [1, 1, 2, 2, 3, 4])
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

    /// On a volume that takes `Travel` for `travel`, one does not replace the other.
    func testIDsThatDifferInCaseOnly() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("Travel 1.0.0")
        try await a.sync()
        try await b.add("travel 5.0.0")
        guard FileManager.default.fileExists(atPath: b.root.appendingPathComponent("TRAVEL").path) else { throw XCTSkip("This volume tells them apart.") }
        let done = try await b.sync()
        XCTAssertEqual(done.sent, ["travel"])
        XCTAssertEqual(done.failed.map(\.template), ["Travel"])
        XCTAssertEqual(b.templates, ["travel": "travel 5.0.0"])
        try await a.sync()
        XCTAssertEqual(a.templates, ["Travel": "Travel 1.0.0"])
        XCTAssertEqual(a.trashed.value + b.trashed.value, [])
    }

    /// A copy of one that the app has is a template of the user, and is not told to be removed.
    func testACopyOfABuiltInOne() async throws {
        let store = MemoryStore(), work = try scratch(), a = try mac("a", store, work), b = try mac("b", store, work, builtIn: "travel 1.0.0")
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await b.sync()
        try await b.sync()
        XCTAssertEqual(b.templates, ["travel": "travel 1.0.0"])
        let revisions = try await store.revisions()
        XCTAssertEqual(revisions, [1])
    }

    // MARK: The storage

    func testAFullStorageStillGives() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("coast 1.0.0")
        try await a.sync()
        for text in ["one 1.0.0", "two 1.0.0"] { try await b.add(text) }
        b.store.step = { now, request in if now == .before, request.hasPrefix("put templates/archives") { throw SyncStoreError(.full) } }
        let done = try await b.sync()
        XCTAssertTrue(done.hasNoRoom)
        XCTAssertEqual(done.failed.map(\.template), ["one", "two"])
        XCTAssertEqual(done.taken, ["coast"])
        // One that did not fit says that for all.
        XCTAssertEqual(b.store.requests().filter { $0.hasPrefix("put templates/") }.count, 1)
        b.restart()
        let later = try await b.sync()
        XCTAssertEqual(later, outcome(sent: ["one", "two"]))
    }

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

    func testNothingIsWrittenWhereThereIsNothing() async throws {
        let store = MemoryStore(), (a, _) = try pair(store)
        let done = try await a.sync(), stored = try await store.list("").count
        XCTAssertEqual(done, outcome())
        XCTAssertEqual(stored, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.record.path))
        // Once it syncs, a pass that finds nothing is one listing.
        try await a.add("travel 1.0.0")
        try await a.sync()
        let written = try FileManager.default.attributesOfItem(atPath: a.record.path)[.systemFileNumber] as? Int
        _ = a.store.requests()
        try await a.sync()
        XCTAssertEqual(a.store.requests(), ["get " + RemoteKey.identity, "list " + TemplateOperation.operations])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: a.record.path)[.systemFileNumber] as? Int, written)
    }

    /// Records that the storage has lost, or that are still on their way, are said again and win over nothing that is later.
    func testAStorageThatLacksChangesGetsThemAgain() async throws {
        let store = MemoryStore(), (a, b) = try pair(store)
        try await a.add("travel 1.0.0")
        try await a.sync()
        try await a.add("travel 2.0.0")
        try await a.sync()
        try await store.delete(store.list(TemplateOperation.operations).map(\.key))
        var done = try await a.sync(), revisions = try await store.revisions()
        XCTAssertEqual(done, outcome(sent: ["travel"]))
        XCTAssertEqual(revisions, [2])
        done = try await b.sync()
        XCTAssertEqual(done, outcome(taken: ["travel"]))
        revisions = try await store.revisions()
        XCTAssertEqual(revisions, [2])
    }

    func testARecordOfThisMacThatCannotBeRead() async throws {
        let store = MemoryStore(), (a, _) = try pair(store)
        try await a.add("travel 1.0.0")
        try Data(#"{"version":2,"remotes":{}}"#.utf8).write(to: a.record)
        await assertProblem(.unreadableRecord) { try await a.sync() }
        let stored = try await store.list("").count
        XCTAssertEqual(stored, 0)
    }

    func testANewerFormatStopsAll() async throws {
        let store = MemoryStore(), (a, _) = try pair(store), id = UUID().uuidString.lowercased()
        _ = try await SyncRemote(store).identity()
        _ = try await store.putIfAbsent("templates/operations/travel/1-\(id).json", .bytes(Data(#"{"version":2,"operationId":"\#(id)","templateId":"travel","revision":1,"state":{"deleted":true}}"#.utf8)))
        try await a.add("coast 1.0.0")
        await assertProblem(.newerFormat) { try await a.sync() }
        let stored = try await store.list("").count
        XCTAssertEqual(stored, 2)
    }

    /// iCloud: the user signed in as somebody else during the pass.
    func testNothingIsWrittenForAnotherAccount() async throws {
        let store = MemoryStore(), (a, _) = try pair(store)
        _ = try await a.remote.identity()
        try await a.add("travel 1.0.0")
        a.remote = SyncRemote(store, beforeCommit: { throw SyncStoreError(.accountChanged) })
        await assertThrows(.accountChanged) { try await a.sync() }
        let stored = try await store.list("templates/").count
        XCTAssertEqual(stored, 0)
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
