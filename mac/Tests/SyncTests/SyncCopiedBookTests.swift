import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// A duplicate of a book that syncs: its originals are on the remote already, under the other book.
final class SyncCopiedBookTests: EngineTestCase {
    private let texts = ["segla": "original of segla", "shore": "original of shore"]

    /// iCloud cannot copy.
    private enum Kind: CaseIterable { case memory, folder, likeCloudKit }
    private func begin(_ kind: Kind) async throws {
        try await begin()
        switch kind {
        case .memory: store = MemoryStore()
        case .likeCloudKit: store = MemoryStore(.likeCloudKit)
        case .folder:
            let root = work.appendingPathComponent("Shared", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = FolderStore(root: root)
        }
    }

    /// Two Macs with a book, of which only the first has the originals.
    private func book() async throws -> (Mac, Mac) {
        let (one, other) = try await pair()
        for (id, text) in texts { _ = try await one.export(id, text) }
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        clock.wait(60)
        return (one, other)
    }
    /// The copy that a Mac makes of its book, open there, with the app's pictures of the book.
    private func duplicate(_ mac: Mac) async throws -> Mac {
        let folder = mac.folder.deletingLastPathComponent().appendingPathComponent("Copy \(UUID().uuidString).imageflow", isDirectory: true)
        try await mac.session.copy(to: folder)
        let copy = try await self.mac(mac.name, folder)
        for (digest, preview) in await mac.pictures.previews { await copy.pictures.keep(preview, of: digest) }
        try await copy.look()
        return copy
    }
    private func key(_ text: String, _ mac: Mac) async throws -> String { "books/\(try await XCTUnwrapped(mac.session.bookID))/originals/\(SyncDigest.of(Data(text.utf8))).jpg" }
    private func originals(of mac: Mac) async throws -> [String] { try await store.list("books/\(XCTUnwrapped(mac.session.bookID))/originals/").map(\.key).sorted() }
    private func keys(_ mac: Mac) async throws -> [String] {
        var keys: [String] = []
        for text in texts.values { keys.append(try await key(text, mac)) }
        return keys.sorted()
    }
    private func moved(_ mac: Mac) -> (copied: Int, uploaded: Int) {
        let asked = mac.store.requests()
        return (asked.count { $0.hasPrefix("copy ") }, asked.count { $0.hasPrefix("put ") && $0.contains("/originals/") })
    }

    func testTheOriginalsAreCopiedOnTheRemote() async throws {
        let (one, _) = try await book(), copy = try await duplicate(one), noted = try await copy.record
        XCTAssertNil(noted.remoteID, "a copy does not sync by itself")
        XCTAssertEqual(noted.copiedFrom?.originals.keys.sorted(), ["segla", "shore"])
        // The user has replaced one since. The other book does not have it.
        _ = try await copy.export("shore", "another shore")
        let outcome = try await inSync(copy.engine.start())
        XCTAssertEqual(outcome.originalsLeft, 0)
        let (copied, uploaded) = moved(copy)
        XCTAssertEqual([copied, uploaded], [1, 1])
        let expected = [try await key("original of segla", copy), try await key("another shore", copy)].sorted(), found = try await originals(of: copy)
        XCTAssertEqual(found, expected)
        let of = try await originals(of: one), all = try await keys(one), after = try await copy.record
        XCTAssertEqual(of, all, "the other book keeps its own")
        XCTAssertNil(after.copiedFrom)
        XCTAssertNotNil(after.lastSynced)

        // From here on it is like any other book.
        _ = try await copy.export("segla", "another segla")
        try await inSync(copy.engine.sync())
        let later = moved(copy)
        XCTAssertEqual([later.copied, later.uploaded], [0, 1])
    }

    /// Made on a Mac that keeps only previews: without the note, the copy would never name the originals, and nobody could fetch them.
    func testACopyMadeOfPreviewsHasItsOriginals() async throws {
        for kind in Kind.allCases {
            try await begin(kind)
            let (_, other) = try await book(), copy = try await duplicate(other)
            let outcome = try await inSync(copy.engine.start())
            XCTAssertNil(outcome.leftError)
            let there = try await originals(of: copy), all = try await keys(copy), after = try await copy.record
            XCTAssertEqual(there, all, "\(kind)")
            XCTAssertNil(after.copiedFrom)
            let staging = try await copy.session.originalsFolder()
            XCTAssertEqual(try files(in: staging), [])
            let fetched = try await copy.engine.fetchOriginals()
            XCTAssertEqual(fetched.placed, ["segla", "shore"], "\(kind)")
            for (id, text) in texts { XCTAssertEqual(try copy.originalText(id), text) }
        }
    }

    /// The remote holds other bytes under its name, as after a fault of a disk or of whatever carries the folder. They do not get into the copy as well.
    func testADamagedOriginalIsNotCopied() async throws {
        for kind in Kind.allCases {
            try await begin(kind)
            let (one, other) = try await book(), text = "original of segla", damaged = try await key(text, one)
            try await store.delete([damaged])
            try await store.putIfAbsent(damaged, .bytes(Data("damaged".utf8)))
            let copy = try await duplicate(one), previews = try await duplicate(other)
            let outcome = try await inSync(copy.engine.start()), stored = try await store.get(key(text, copy)), after = try await copy.record
            XCTAssertEqual(outcome.originalsLeft, 0)
            XCTAssertEqual(stored, Data(text.utf8), "\(kind): the file here goes up")
            XCTAssertNil(after.copiedFrom)
            // Without a file here there is none to send. That is said, and tried again.
            let without = try await inSync(previews.engine.start()), nothing = try await store.head(key(text, previews)), waiting = try await previews.record
            XCTAssertEqual(without.originalsLeft, 1, "\(kind)")
            XCTAssertNotNil(without.leftError)
            XCTAssertNil(nothing)
            XCTAssertNotNil(waiting.copiedFrom)
        }
    }

    /// The first Mac is still to send one.
    func testOneThatIsNotThereYetComesLater() async throws {
        let (one, other) = try await book(), late = "original of segla", key = try await key(late, one)
        try await store.delete([key])
        let copy = try await duplicate(other), mine = try await duplicate(one)
        let outcome = try await inSync(copy.engine.start())
        XCTAssertEqual(outcome.originalsLeft, 0, "this Mac has none to send")
        let first = try await originals(of: copy), waiting = try await copy.record
        XCTAssertEqual(first.count, 1)
        XCTAssertNotNil(waiting.copiedFrom)
        // Where the file is here, nothing waits.
        try await inSync(mine.engine.start())
        let uploaded = try await originals(of: mine), all = try await keys(mine)
        XCTAssertEqual(uploaded, all)

        try await store.putIfAbsent(key, .bytes(Data(late.utf8)))
        try await copy.open()
        try await inSync(copy.engine.sync())
        let then = try await originals(of: copy), wanted = try await keys(copy), after = try await copy.record
        XCTAssertEqual(then, wanted)
        XCTAssertNil(after.copiedFrom)
    }

    func testAnotherRemoteDoesNotHaveThem() async throws {
        let (one, other) = try await book()
        store = MemoryStore()
        let copy = try await duplicate(one), previews = try await duplicate(other)
        try await inSync(copy.engine.start())
        let (copied, uploaded) = moved(copy)
        XCTAssertEqual([copied, uploaded], [0, 2])
        // Named, they would be missed for ever.
        try await inSync(previews.engine.start())
        let fetched = try await previews.engine.fetchOriginals()
        XCTAssertEqual(fetched.notArrived, [])
    }

    func testCutOffBetweenTheOriginals() async throws {
        for (moment, request) in [(WatchedStore.Moment.before, "/snapshots/"), (.after, "/snapshots/"), (.before, "copy "), (.after, "copy ")] {
            for crashes in [false, true] {
                try await begin()
                let (_, other) = try await book(), copy = try await duplicate(other), isCut = Locked(false), about = "\(moment) \(request) \(crashes)"
                copy.store.step = { now, asked in
                    if isCut.value || (now == moment && asked.contains(request) && (asked.hasPrefix("put ") || asked.hasPrefix("copy "))) {
                        isCut.change { $0 = true }
                        throw SyncStoreError(.unavailable)
                    }
                }
                _ = try? await copy.engine.start()
                XCTAssertTrue(isCut.value, about)
                let noted = try await copy.record
                XCTAssertNotNil(noted.copiedFrom, about)
                if crashes { try await copy.open() } else { copy.store.step = { _, _ in } }
                try await inSync(copy.engine.sync())
                let there = try await originals(of: copy), all = try await keys(copy), after = try await copy.record
                XCTAssertEqual(there, all, about)
                XCTAssertNil(after.copiedFrom, about)
            }
        }
    }

    func testWhatIsNotedOfTheBook() async throws {
        let (one, _) = try await book(), bookID = try await XCTUnwrapped(one.session.bookID), synced = try await one.record
        // As Electron writes it (`syncStateSchema`).
        let copy = try await duplicate(one)
        let file = try object(await XCTUnwrapped(copy.session.withState { try $0.bytes(PullPlan.recordName) }))
        XCTAssertEqual(file, ["version": 1, "copiedFrom": ["bookId": bookID, "remoteId": try XCTUnwrap(synced.remoteID),
                                                            "originals": texts.mapValues { ["digest": SyncDigest.of(Data($0.utf8)), "ext": ".jpg"] }] as [String: Any]] as NSDictionary)
        // A damaged one is no reason not to sync.
        try await copy.set(record: ["version": 1, "copiedFrom": ["bookId": 1]])
        let damaged = try await copy.record
        XCTAssertNil(damaged.copiedFrom)
        try await inSync(copy.engine.start())
        // Of a book that does not sync, nothing is known.
        try await one.session.change(syncRecord: .stop)
        let quiet = try await duplicate(one), nothing = try await quiet.session.withState { try $0.bytes(PullPlan.recordName) }
        XCTAssertNil(nothing)
    }
}
