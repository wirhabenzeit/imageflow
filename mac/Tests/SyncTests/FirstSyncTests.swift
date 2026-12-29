import XCTest
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

/// The previews of a book go in as few requests as the store allows. The requests are counted, so that it shows without iCloud if they do no longer.
final class FirstSyncTests: EngineTestCase {
    override func newStorage() -> TestStorage {
        let store = MemoryStore(.likeCloudKit)
        return TestStorage { store }
    }
    private let proxies = "books/\(EngineTestCase.bookID)/proxies/"
    private func stored() async throws -> Set<String> { Set(try await store.list(proxies).map(\.key)) }
    /// How many previews each batch had, and how many went alone.
    private func sent(_ requests: [String]) -> (batches: [Int], single: Int) {
        // The snapshot goes with its commit, as a batch of two, and is the last.
        (requests.filter { $0.hasPrefix("batch ") }.compactMap { Int($0.dropFirst(6)) }.dropLast(), requests.filter { $0.hasPrefix("put " + proxies) }.count)
    }
    /// What the latest version names is what is stored.
    private func assertNamed(_ count: Int, line: UInt = #line) async throws {
        let tip = try await XCTUnwrapped(tips().first), remote = SyncRemote(store), bytes = try await XCTUnwrapped(remote.blob(.content(Self.bookID, digest: tip.stateDigest)))
        let named = try StateBlob.read(Array(bytes), digest: tip.stateDigest).previews.entries
        XCTAssertEqual(named.count, count, line: line)
        for (digest, preview) in named {
            let there = try await remote.blob(.proxy(Self.bookID, originalDigest: digest, ext: preview.type.rawValue), sha256: preview.sha256)
            XCTAssertNotNil(there, line: line)
        }
    }

    func testPreviewsGoTogetherByNumberAndBySize() async throws {
        let mac = try await first()
        try await inSync(mac.engine.start())
        _ = mac.store.requests()
        try await mac.addPictures(120, of: 100)
        try await inSync(mac.engine.sync())
        let small = sent(mac.store.requests())
        XCTAssertEqual(small.batches, [50, 50, 20])
        XCTAssertEqual(small.single, 0)
        // Ten of these fill a batch. One that is too large for any goes alone.
        try await mac.addPictures(25, of: 100_000, named: "large")
        try await mac.addPictures(1, of: MemoryStore.batchLimit + 1, named: "huge")
        _ = mac.store.requests()
        try await inSync(mac.engine.sync())
        let large = sent(mac.store.requests())
        // The large one is offered as a batch, too, and declined. Where it comes among the others is chance, and it may leave one of them alone.
        XCTAssertEqual(large.batches.reduce(0, +), 26)
        XCTAssertLessThanOrEqual(large.batches.count, 5)
        XCTAssertLessThanOrEqual(large.batches.max() ?? 0, 10)
        XCTAssertEqual(large.single, 1)
        try await assertNamed(146)
        // Nothing of it is sent, or read, again.
        try await mac.title("Another")
        _ = mac.store.requests()
        try await inSync(mac.engine.sync())
        XCTAssertFalse(mac.store.requests().contains { $0.contains("/proxies/") })
    }
    /// And as the store of iCloud does it: each batch is one request that saves records.
    func testOverCloudKit() async throws {
        let fake = FakeCloudKit()
        store = CloudKitSyncStore(fake)
        let mac = try await first()
        try await mac.addPictures(120, of: 100)
        _ = await fake.takeCalls()
        try await inSync(mac.engine.start())
        let creates = await fake.takeCalls().filter { $0 == .create }.count
        // The identity, the files of the book, three of previews, the commit.
        XCTAssertEqual(creates, 6)
        try await assertNamed(120)
    }

    /// CloudKit may take less than this store thinks: then the batches get smaller, down to one alone.
    func testBatchesThatCloudKitFindsTooLarge() async throws {
        for most in [7, 1] {
            try await begin()
            let fake = FakeCloudKit()
            await fake.configure { $0.recordLimit = most }
            store = CloudKitSyncStore(fake)
            let mac = try await first()
            try await mac.addPictures(20, of: 100)
            try await inSync(mac.engine.start())
            try await assertNamed(20)
        }
    }

    /// Cancelled while the last one that was begun arrives: those that were not begun are not passed over, as a copy that is made next would never get them.
    func testACancelledFetchForACopyIsNoSuccess() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        let other = try await second("Laptop", of: one)
        try await one.addPictures(10, of: 100)
        try await inSync(one.engine.sync())
        let tip = try await XCTUnwrapped(tips().first)
        let proxies = proxies, running = Locked<Task<Void, any Error>?>(nil)
        other.store.step = { moment, request in
            guard moment == .after, request.hasPrefix("get " + proxies) else { return }
            while running.value == nil { await Task.yield() }
            running.value?.cancel()
        }
        let task = Task { try await other.engine.keepPreviews(of: tip) }
        running.change { $0 = task }
        do { try await task.value; XCTFail("as if all were there") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let arrived = await other.pictures.previews.count
        XCTAssertEqual(arrived, 1)
    }

    /// Another Mac has stored one of them, with bytes of its own: that one is named as it is there, and the others are stored.
    func testOneThatIsThereAlready() async throws {
        for isKnown in [false, true] {
            try await begin()
            let mac = try await first()
            try await inSync(mac.engine.start())
            try await mac.addPictures(20, of: 100)
            let digest = try await XCTUnwrapped(mac.pictures.previews.keys.sorted().dropFirst(7).first), key = "\(proxies)\(digest)-preview-v1.jpg", store = store
            if isKnown { try await store.putIfAbsent(key, .bytes(Data("theirs".utf8))) } else {
                // In the moment before, so that the index does not have it.
                let isDone = Locked(false)
                mac.store.step = { moment, request in
                    guard moment == .before, request == "batch 20", !isDone.change({ let was = $0; $0 = true; return was }) else { return }
                    try await store.putIfAbsent(key, .bytes(Data("theirs".utf8)))
                }
            }
            _ = mac.store.requests()
            try await inSync(mac.engine.sync())
            XCTAssertEqual(mac.store.requests().filter { $0 == "get " + key }.count, 1, "it is read back")
            let theirs = try await store.get(key)
            XCTAssertEqual(theirs, Data("theirs".utf8))
            try await assertNamed(20)
        }
    }

    /// Cut off in the middle: before a batch, after one whose answer is lost, and by cancelling. What is stored is not sent again.
    func testAFirstSyncThatIsCutOffGoesOn() async throws {
        for (moment, cancels) in [(WatchedStore.Moment.before, false), (.after, false), (.before, true), (.after, true)] {
            try await begin()
            let mac = try await first()
            try await mac.addPictures(120, of: 100)
            let batches = Locked(0), running = Locked<Task<SyncOutcome, any Error>?>(nil)
            mac.store.step = { now, request in
                guard request == "batch 50" else { return }
                if now == .before { batches.change { $0 += 1 } }
                guard batches.value == 2, now == moment else { return }
                guard cancels else { throw SyncStoreError(.unavailable) }
                while running.value == nil { await Task.yield() }
                running.value?.cancel()
                try Task.checkCancellation()
            }
            let task = Task { try await mac.engine.start() }
            running.change { $0 = task }
            do { _ = try await task.value; XCTFail("not cut off") } catch { XCTAssertEqual(error is CancellationError, cancels, "\(error)") }
            let (there, commits) = (try await stored(), try await commits())
            XCTAssertEqual(there.count, moment == .before ? 50 : 100)
            XCTAssertEqual(commits.count, 0, "nothing refers to them yet")

            try await mac.open()
            _ = mac.store.requests()
            try await inSync(mac.engine.sync())
            XCTAssertEqual(sent(mac.store.requests()).batches.reduce(0, +), 120 - there.count)
            try await assertNamed(120)
        }
    }

    /// The other Mac gets them a few at a time, and stops when the store is away.
    func testTheyArriveAFewAtATime() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        let other = try await second("Laptop", of: one)
        try await one.addPictures(40, of: 100)
        try await inSync(one.engine.sync())
        let proxies = proxies, running = Locked(0), most = Locked(0), asked = Locked(0)
        other.store.step = { moment, request in
            guard request.hasPrefix("get " + proxies) else { return }
            guard moment == .before else { running.change { $0 -= 1 }; return }
            let now = running.change { $0 += 1; return $0 }
            most.change { $0 = max($0, now) }
            try await Task.sleep(for: .milliseconds(2))
            if asked.change({ $0 += 1; return $0 }) > 20 { running.change { $0 -= 1 }; throw SyncStoreError(.offline) }
        }
        let cut = try await inSync(other.engine.sync()), some = await other.pictures.previews.count
        XCTAssertEqual(some, 20)
        XCTAssertEqual(cut.previewsLeft, 20)
        XCTAssertEqual((cut.leftError as? SyncStoreError)?.kind, .offline)
        XCTAssertLessThanOrEqual(asked.value, 26, "the others are not tried")
        XCTAssertTrue((2...6).contains(most.value), "\(most.value) at once")
        other.store.step = { _, _ in }
        _ = other.store.requests()
        let rest = try await inSync(other.engine.sync()), (all, mine) = (await other.pictures.previews, await one.pictures.previews)
        XCTAssertEqual(rest.previewsLeft, 0)
        XCTAssertEqual(all, mine)
        XCTAssertEqual(other.store.requests().filter { $0.hasPrefix("get " + proxies) }.count, 20)
    }
}

private extension SyncEngine {
    /// What a copy of this version needs.
    func keepPreviews(of tip: CommitHeader) async throws { try await keepPreviews(localBook(), snapshot(tip).blob) }
}
