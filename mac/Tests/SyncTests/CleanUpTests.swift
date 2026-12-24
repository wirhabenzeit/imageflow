import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// Over a folder, whose files can be made older.
final class CleanUpTests: EngineTestCase {
    private var shared: URL { work.appendingPathComponent("Shared", isDirectory: true) }
    private let old = SyncDigest.of(Data("nobody names this".utf8))
    private var book: String { "books/\(Self.bookID)/" }
    override func setUp() async throws {
        try await super.setUp()
        store = FolderStore(root: shared)
    }
    /// Everything but `except` was stored so many days ago.
    private func age(_ days: Double, _ keys: [String]? = nil) async throws {
        let all = try await store.list("").map(\.key)
        for key in keys ?? all { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86_400)], ofItemAtPath: shared.appendingPathComponent(key).path) }
    }
    private func keys() async throws -> Set<String> { Set(try await store.list("").map(\.key)) }
    private func orphans() -> [String] { ["originals/\(old).jpg", "proxies/\(old)-preview-v1.jpg", "covers/\(old).jpg"].map { book + $0 } }
    private func addOrphans() async throws { for key in orphans() { _ = try await store.putIfAbsent(key, .bytes(Data("nobody names this".utf8))) } }
    private func plan(line: UInt = #line, _ remote: SyncRemote? = nil) async throws -> CleanUpPlan { try await (remote ?? SyncRemote(store)).planCleanUp() }

    /// A photo's original was replaced, and then the photo was removed. Whatever version one goes back to has its originals.
    private func history() async throws -> Mac {
        let one = try await first()
        try await inSync(one.engine.start())
        for text in ["first", "second"] {
            clock.wait(60)
            _ = try await one.export("segla", text)
            await one.pictures.set(cover: jpeg(text))
            try await inSync(one.engine.sync())
        }
        clock.wait(60)
        await one.pictures.set(cover: jpeg("without it"))
        try await one.removeLastSpread()
        try await inSync(one.engine.sync())
        return one
    }

    func testOnlyWhatNoVersionNamesGoes() async throws {
        _ = try await history()
        let used = try await keys()
        XCTAssertEqual(used.filter { $0.contains("/originals/") }.count, 2)
        XCTAssertEqual(used.filter { $0.contains("/covers/") }.count, 3)
        try await addOrphans()

        let busy = try await plan()
        XCTAssertEqual(busy.objects, 0)
        XCTAssertEqual(busy.skipped, [Self.bookID: .inUse])
        try await age(6)
        let young = try await plan()
        XCTAssertEqual(young.objects, 0)
        XCTAssertEqual(young.skipped, [:])
        try await age(8)
        let found = try await plan()
        XCTAssertEqual(Set(found.books.flatMap(\.objects).map(\.key)), Set(orphans()))
        XCTAssertEqual(found.bytes, 3 * "nobody names this".utf8.count)
        let still = try await keys()
        XCTAssertEqual(still, used.union(orphans()), "a plan deletes nothing")

        let freed = try await SyncRemote(store).cleanUp(found)
        XCTAssertEqual([freed.objects, freed.bytes], [found.objects, found.bytes])
        let after = try await keys()
        XCTAssertEqual(after, used)
        let again = try await plan()
        XCTAssertEqual(again.objects, 0)
    }

    /// Another Mac names something old between the plan and the clean-up; then in the moment before it is deleted.
    func testAPushMeanwhile() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        try await addOrphans()
        try await age(8)
        let watched = WatchedStore(store), cleaner = SyncRemote(watched), found = try await cleaner.planCleanUp()
        XCTAssertEqual(found.objects, 3)
        // It is there already, so nothing is sent but the commit.
        _ = try await one.export("segla", "nobody names this")
        try await inSync(one.engine.sync())
        try await age(8)
        try await cleaner.cleanUp(found)
        let original = orphans()[0]
        var isThere = try await store.head(original) != nil
        XCTAssertTrue(isThere)

        // A photo that comes back in the very moment.
        let late = SyncDigest.of(Data("late".utf8)), key = book + "originals/\(late).jpg"
        try await store.putIfAbsent(key, .bytes(Data("late".utf8)))
        try await age(8)
        let second = try await cleaner.planCleanUp()
        XCTAssertEqual(second.books.flatMap(\.objects).map(\.key), [key])
        watched.step = { now, request in
            guard now == .before, request.hasPrefix("delete"), !request.contains("probes/") else { return }
            _ = try await one.export("shore", "late")
            let sent = try await one.engine.sync()
            XCTAssertEqual([sent.pushed.count, sent.originalsLeft], [1, 0])
        }
        try await cleaner.cleanUp(second)
        isThere = try await store.head(key) != nil
        XCTAssertFalse(isThere)
        // The Mac that named it sees that, and sends it again.
        try await inSync(one.engine.sync())
        isThere = try await store.head(key) != nil
        XCTAssertTrue(isThere)
    }

    /// All that a push has to store is there, so nothing says that it is under way; and right before its commit the clean-up takes it.
    func testAPushThatFindsEverythingThere() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        let digest = SyncDigest.of(Data("photo".utf8)), picture = jpeg("cover")
        let cover = book + "covers/\(SyncDigest.of(picture)).jpg", preview = book + "proxies/\(digest)-preview-v1.jpg"
        try await store.putIfAbsent(cover, .bytes(picture))
        try await store.putIfAbsent(preview, .bytes(Data("made by another Mac".utf8)))
        try await age(8)
        let cleaner = SyncRemote(store), plan = try await cleaner.planCleanUp()
        _ = try await one.export("segla", "photo")
        await one.pictures.set(cover: picture)
        try await at(one, .after, "/covers/") { _ = try await cleaner.cleanUp(plan) }
        try await inSync(one.engine.sync())
        let gone = try await store.head(preview)
        XCTAssertNil(gone)
        for _ in 0..<3 { try await inSync(one.engine.sync()) }
        let there = try await [store.head(cover) != nil, store.head(preview) != nil]
        XCTAssertEqual(there, [true, true])
        // The preview is what the latest version says it is, so another Mac can take it.
        let tip = try await XCTUnwrapped(tips().last), bytes = try await XCTUnwrapped(store.get(book + "content/" + tip.stateDigest)), stored = try await XCTUnwrapped(store.get(preview))
        XCTAssertEqual(try StateBlob.read(Array(bytes), digest: tip.stateDigest).previews[digest]?.sha256, SyncDigest.of(stored))
        let quiet = try await inSync(one.engine.sync())
        XCTAssertEqual(quiet.pushed, [])
    }

    /// The Mac that sees it has drawn the cover a little differently.
    func testACoverThatIsGoneIsReplaced() async throws {
        let one = try await first()
        await one.pictures.set(cover: jpeg("a cover"))
        try await inSync(one.engine.start())
        try await store.delete([book + "covers/\(SyncDigest.of(jpeg("a cover"))).jpg"])
        await one.pictures.set(cover: jpeg("drawn again"))
        for _ in 0..<3 {
            clock.wait(60)
            try await inSync(one.engine.sync())
        }
        let remote = SyncRemote(store), shown = try await remote.cover(of: XCTUnwrapped(remote.library().first)), count = try await commits().count
        XCTAssertEqual(shown, jpeg("drawn again"))
        XCTAssertEqual(count, 2)
    }

    /// A commit that was written down and not sent is sent weeks later, when the cover it names was cleaned up and the book has another.
    func testALateCommitNamesNoCoverThatIsGone() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        try await one.title("Edited")
        await one.pictures.set(cover: jpeg("a cover"))
        _ = cut(one, .before, "/snapshots/")
        await assertFails(one)
        try await age(8)
        let plan = try await plan()
        XCTAssertEqual(plan.objects, 1)
        try await SyncRemote(store).cleanUp(plan)
        await one.pictures.set(cover: nil)
        try await one.open()
        clock.wait(60)
        try await inSync(one.engine.sync())
        let latest = try await tips(), tip = try XCTUnwrap(latest.last)
        XCTAssertEqual([latest.count, tip.title.text == "Edited" ? 1 : 0], [1, 1])
        if let digest = tip.coverDigest {
            let there = try await store.head(book + "covers/\(digest).jpg")
            XCTAssertNotNil(there, "it names a cover that is gone")
        }
    }

    /// Only the clock of the store counts.
    func testAMacWhoseClockIsWrong() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        try await addOrphans()
        // As a Mac sees it that is eight days ahead.
        let watched = WatchedStore(store), remote = SyncRemote(watched), all = try await keys()
        watched.clock = -8 * 86_400
        let found = try await remote.planCleanUp()
        XCTAssertEqual(found.objects, 0)
        XCTAssertEqual(found.skipped, [Self.bookID: .inUse])
        let after = try await keys()
        XCTAssertEqual(after, all, "nothing stays of asking for the time")
    }

    /// Without the time of the store no book is cleaned up, and what a clean-up that was cut off has left of asking goes later.
    func testWithoutTheTimeNothingIsCleanedUp() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        try await addOrphans()
        try await age(8)
        let watched = WatchedStore(store), remote = SyncRemote(watched), found = try await remote.planCleanUp(), all = try await keys()
        XCTAssertEqual(found.objects, 3)
        watched.step = { now, request in if now == .before, request.hasPrefix("put"), request.contains("probes/") { throw SyncStoreError(.full) } }
        let full = try await remote.planCleanUp(), freed = try await remote.cleanUp(found)
        XCTAssertEqual(full.skipped, [Self.bookID: .full])
        XCTAssertEqual([full.objects, freed.objects], [0, 0])
        watched.step = { _, request in if request.hasPrefix("head"), request.contains("probes/") { throw SyncStoreError(.unavailable) } }
        await assertThrows(.unavailable) { _ = try await remote.cleanUp(found) }
        let after = try await keys()
        XCTAssertEqual(after, all)
        watched.step = { _, _ in }
        let left = "probes/00000000-0000-4000-8000-000000000001"
        try await store.putIfAbsent(left, .bytes(Data("?".utf8)))
        try await age(8, [left])
        _ = try await remote.planCleanUp()
        let isThere = try await store.head(left) != nil
        XCTAssertFalse(isThere)
    }

    /// Of a push that is cut off or under way before its commit: only its snapshot is there.
    func testARecentSnapshotWithoutACommitCounts() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        try await addOrphans()
        _ = try await one.export("segla", "nobody names this")
        let before = try await keys()
        _ = cut(one, .before, "/snapshots/")
        await assertFails(one)
        let snapshot = try await keys().subtracting(before).filter { $0.contains("/content/") }
        XCTAssertEqual(snapshot.count, 1)
        try await age(8)
        try await age(2, Array(snapshot))
        let found = try await plan()
        XCTAssertEqual(found.books.flatMap(\.objects).map(\.key), [book + "covers/\(old).jpg"])
        // A week later nobody goes on with it.
        try await age(8)
        let later = try await plan()
        XCTAssertGreaterThanOrEqual(later.objects, 3)
        // It goes on all the same, from the note, and sends what it lacks.
        try await SyncRemote(store).cleanUp(later)
        try await one.open()
        try await inSync(one.engine.sync())
        let isThere = try await store.head(orphans()[0]) != nil
        XCTAssertTrue(isThere)
    }

    func testABookThatCannotBeReadWholeIsLeftAlone() async throws {
        _ = try await history()
        try await addOrphans()
        try await age(8)
        let whole = try await plan(), all = try await commits(), first = all[0], middle = all[1]
        XCTAssertEqual(whole.objects, 3)
        func file(_ commit: CommitHeader) -> String { book + "snapshots/\(commit.commitID).json" }
        let newer = String(decoding: try middle.stored(), as: UTF8.self).replacingOccurrences(of: "\"version\":2", with: "\"version\":9")
        let cases: [(String, Data?, CleanUpPlan.Skipped)] = [
            (file(middle), Data("{".utf8), .incomplete), (file(first), nil, .incomplete), (file(middle), Data(newer.utf8), .newerFormat),
            (book + "content/" + first.stateDigest, nil, .incomplete), (book + "content/" + first.stateDigest, Data("damaged".utf8), .incomplete)]
        for (key, bytes, reason) in cases {
            let place = shared.appendingPathComponent(key), before = try Data(contentsOf: place)
            try FileManager.default.removeItem(at: place)
            if let bytes { try bytes.write(to: place) }
            try await age(8)
            let found = try await plan()
            XCTAssertEqual(found.skipped, [Self.bookID: reason], key)
            XCTAssertEqual(found.objects, 0, key)
            // Also with a plan that was made before.
            let freed = try await SyncRemote(store).cleanUp(whole)
            XCTAssertEqual(freed.objects, 0, key)
            try before.write(to: place)
        }
        try await age(8)
        let freed = try await SyncRemote(store).cleanUp(whole)
        XCTAssertEqual(freed.objects, 3)
    }

    func testACleanUpThatIsCutOffGoesOn() async throws {
        let one = try await history(), used = try await keys()
        try await addOrphans()
        try await age(8)
        for moment in [WatchedStore.Moment.before, .after] {
            let watched = WatchedStore(store), cleaner = SyncRemote(watched), found = try await cleaner.planCleanUp()
            watched.step = { now, request in if now == moment, request.hasPrefix("delete"), !request.contains("probes/") { throw SyncStoreError(.offline) } }
            await assertThrows(.offline) { try await cleaner.cleanUp(found) }
            let left = try await keys()
            XCTAssertEqual(left.subtracting(used).count, moment == .before ? 3 : 0)
            XCTAssertTrue(left.isSuperset(of: used))
        }
        let quiet = try await inSync(one.engine.sync())
        XCTAssertEqual(quiet.pushed, [])
    }

    /// A copy of a book that is still to take over an original from the one it was made of.
    func testWhatAnotherBookWaitsForStays() async throws {
        let one = try await first()
        _ = try await one.export("segla", "nobody names this")
        _ = cut(one, .before, "/originals/")
        try await inSync(one.engine.start())
        let elsewhere = "99999999-2222-4333-8444-555555555555", tip = try await XCTUnwrapped(tips().last)
        // Another book, of which nothing is known but that it has this original.
        let key = "books/\(elsewhere)/originals/\(old).jpg", snapshot = try await XCTUnwrapped(store.get(book + "content/" + tip.stateDigest))
        try await store.putIfAbsent(key, .bytes(Data("nobody names this".utf8)))
        let empty = String(decoding: snapshot, as: UTF8.self).replacingOccurrences(of: old, with: SyncDigest.of(Data("something else".utf8)))
        let commit = try CommitHeader(commitID: UUID().uuidString.lowercased(), bookID: elsewhere, parents: [], bookStateRevision: tip.bookStateRevision, createdAt: tip.createdAt, title: "Other",
                                      stateDigest: SyncDigest.of(Data(empty.utf8)))
        try await SyncRemote(store).put(commit, state: Data(empty.utf8))
        try await age(8)
        let found = try await plan()
        XCTAssertEqual(found.books.flatMap(\.objects).map(\.key).filter { $0.contains("/originals/") }, [])
        // Once the first has it, too, the other's may go.
        try await store.putIfAbsent(orphans()[0], .bytes(Data("nobody names this".utf8)))
        try await age(8)
        let next = try await plan()
        XCTAssertEqual(next.books.flatMap(\.objects).map(\.key), [key])
    }

    // MARK: - Deleted books

    func testADeletedBook() async throws {
        let (one, other) = try await pair()
        _ = try await one.export("segla", "an original")
        try await inSync(one.engine.sync())
        try await one.engine.deleteFromRemote()
        let stopped = try await one.engine.sync()
        guard case .off(.stopped) = stopped.result else { return XCTFail("\(stopped.result)") }
        let tombstone = book + "deleted.json", marker = "deleted/\(Self.bookID).json"
        var left = try await keys()
        XCTAssertEqual(left.filter { $0.hasPrefix(book) }, [tombstone])

        // The other Mac keeps its book and sends nothing. What a push has left that raced the deletion goes with the clean-up, whatever its age.
        try await other.title("Edited after")
        let told = try await other.engine.sync()
        guard case .deleted = told.result else { return XCTFail("\(told.result)") }
        XCTAssertEqual(try other.title(), "Edited after")
        try await addOrphans()
        let found = try await plan()
        XCTAssertEqual(found.books.map(\.isDeleted), [true])
        XCTAssertEqual(found.objects, 3)
        try await SyncRemote(store).cleanUp(found)
        left = try await keys()
        XCTAssertEqual(left.filter { $0.hasPrefix(book) }, [tombstone])
        XCTAssertTrue(left.contains { $0.hasSuffix(marker) }, "\(left)")
    }

    /// Cut off at each request: the book syncs as before, or is deleted once it is asked for again.
    func testADeletionThatIsCutOff() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        var cuts = 0
        while cuts < 30 {
            let left = Locked(cuts), isCut = Locked(false)
            one.store.step = { now, _ in
                if now == .before, isCut.value || left.change({ $0 -= 1; return $0 }) < 0 {
                    isCut.change { $0 = true }
                    throw SyncStoreError(.offline)
                }
            }
            do { try await one.engine.deleteFromRemote(); break } catch {
                let isEnabled = try await one.record.isEnabled
                if case .deletionFailed(started: true, _)? = error as? SyncRemoteError { XCTAssertEqual(isEnabled, false) } else { XCTAssertEqual(isEnabled, true, "\(error)") }
            }
            try await one.open()
            cuts += 1
        }
        XCTAssertGreaterThan(cuts, 4)
        XCTAssertLessThan(cuts, 30)
        let states = try await SyncRemote(store).books().map(\.state)
        guard case .deleted? = states.first else { return XCTFail("\(states)") }
        XCTAssertNotNil(try one.title())
    }
}
