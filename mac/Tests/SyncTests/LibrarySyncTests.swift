import XCTest
import ImageFlowBookCore
@testable import ImageFlowLibrary
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule

/// When the library syncs.
final class LibrarySyncTests: XCTestCase {
    private var time: ManualTime!, mac: LibraryMac!, statuses = Locked<[LibrarySyncStatus]>([]), sync: LibrarySync!
    private var status: LibrarySyncStatus { statuses.value.last ?? LibrarySyncStatus() }

    override func setUp() async throws {
        time = ManualTime(TestClock())
        mac = try LibraryMac(try scratch(), MemoryStore())
        statuses = Locked([])
        let statuses = statuses
        sync = LibrarySync(mac.library, record: mac.record, clock: time.clock) { status in statuses.change { $0.append(status) } }
        let sync = sync!
        await mac.library.onChange { Task { await sync.saved() } }
    }
    override func tearDown() async throws {
        mac.store.step = { _, _ in }
        await sync.shutDown()
    }
    private var storage: SyncStorage { .ready(mac.remote, account: "one") }
    /// How often the library has been compared with the storage.
    private func passes() -> Int { mac.store.requests().filter { $0.hasPrefix("list templates/operations") || $0 == "failed" }.count }
    private func waits(until end: TimeInterval, line: UInt = #line) async { await eventually("waits until \(end)", within: 10, line: line) { self.time.hasSleeper(until: end) } }
    private func advance(_ seconds: TimeInterval) { time.advance(seconds) }

    func testItSyncsWhenSomethingHappensAndNowAndThen() async throws {
        try await mac.add("travel 1.0.0")
        await sync.use(storage)
        await waits(until: 60)
        XCTAssertEqual(passes(), 1)
        XCTAssertEqual(status.lastSynced, time.clock.date())
        XCTAssertTrue(status.isOn)
        XCTAssertFalse(status.isSyncing)
        advance(60)
        await waits(until: 120)
        XCTAssertEqual(passes(), 1)

        // Several changes at once are one.
        try await mac.add("travel 2.0.0")
        try await mac.add("coast 1.0.0")
        await waits(until: 60.5 + 0)
        advance(0.5)
        await waits(until: 120.5)
        XCTAssertEqual(passes(), 1)
        var revisions = try await mac.store.store.revisions()
        XCTAssertEqual(revisions, [1, 1, 2])

        await sync.remoteChanged()
        await eventually("a notification") { self.passes() == 1 }
        await waits(until: 120.5)
        await sync.focused()
        await eventually("the app came to the front") { self.passes() == 1 }
        await waits(until: 120.5)
        await sync.focused()
        await waits(until: 120.5)
        XCTAssertEqual(passes(), 0)

        // Nothing by itself; but if the user asks.
        await sync.syncsAutomatically(false)
        try await mac.add("coast 2.0.0")
        advance(600)
        await sync.woke()
        XCTAssertEqual(passes(), 0)
        let done = await sync.syncNow()
        XCTAssertNil(done.problem)
        revisions = try await mac.store.store.revisions()
        XCTAssertEqual(revisions, [1, 1, 2, 2])
    }

    func testWhatFailsWaitsLongerEachTime() async throws {
        try await mac.add("travel 1.0.0")
        mac.store.step = { now, _ in if now == .before { throw SyncStoreError(.unavailable) } }
        await sync.use(storage)
        await waits(until: 30)
        XCTAssertEqual(status.problem, SyncStoreError(.unavailable).message)
        XCTAssertNil(status.pause)
        advance(30)
        await waits(until: 90)
        // Neither the front nor a notification tries sooner; the network does.
        await sync.focused()
        await sync.remoteChanged()
        await waits(until: 90)
        await sync.networkIs(false)
        advance(100)
        mac.store.step = { _, _ in }
        await sync.networkIs(true)
        await waits(until: 190)
        XCTAssertNil(status.problem)
        XCTAssertNotNil(status.lastSynced)
        let revisions = try await mac.store.store.revisions()
        XCTAssertEqual(revisions, [1])
    }

    func testSyncNowWaitsForAPassOfItsOwn() async throws {
        try await mac.add("travel 1.0.0")
        let gate = Gate()
        mac.store.step = { now, request in if now == .before, request.hasPrefix("list") { try await gate.pass() } }
        await sync.use(storage)
        await eventually("the first pass") { gate.count == 1 }
        let isDone = Locked(false), sync = sync!
        let asked = Task { await sync.syncNow(); isDone.change { $0 = true } }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(isDone.value)
        gate.open()
        await asked.value
        XCTAssertEqual(passes(), 2)
    }

    func testAnotherStorageWaitsForTheUser() async throws {
        try await mac.add("travel 1.0.0")
        await sync.use(storage)
        await waits(until: 60)
        // As when another account is signed in.
        let other = MemoryStore(), next = SyncStorage.ready(SyncRemote(other), account: "two")
        await sync.use(next)
        await eventually("the pause") { self.status.pause == .otherRemote }
        advance(1000)
        await sync.woke()
        await sync.focused()
        var stored = try await other.list("").count
        XCTAssertEqual(stored, 0)
        // Of the storage that the user saw, and no other.
        let old = await sync.syncHere(storage.id)
        XCTAssertEqual(old.pause, .otherRemote)
        let done = await sync.syncHere(next.id)
        XCTAssertNil(done.pause)
        XCTAssertNil(done.problem)
        stored = try await other.list(TemplateOperation.operations).count
        XCTAssertEqual(stored, 1)

        // Chosen in the settings: that says it.
        let third = MemoryStore()
        await sync.chosen()
        await sync.use(.none(reason: "asked"))
        await sync.use(.ready(SyncRemote(third), account: nil))
        await eventually("the chosen storage") { self.status.lastSynced != nil }
        XCTAssertNil(status.pause)
        stored = try await third.list(TemplateOperation.operations).count
        XCTAssertEqual(stored, 1)
    }

    /// A pass over the storage before does not go on, and says nothing of the new one.
    func testTheStorageChangesDuringAPass() async throws {
        try await mac.add("travel 1.0.0")
        let gate = Gate(), other = MemoryStore()
        mac.store.step = { now, request in if now == .before, request.hasPrefix("put templates/operations") { try await gate.pass() } }
        await sync.use(storage)
        await eventually("the pass") { gate.count == 1 }
        await sync.chosen()
        await sync.use(.ready(SyncRemote(other), account: nil))
        await eventually("the other storage") { self.status.lastSynced != nil }
        let first = try await mac.store.store.revisions(), second = try await other.revisions()
        XCTAssertEqual(first, [])
        XCTAssertEqual(second, [1])
    }

    func testAFullStorageIsLeftAloneForAWhile() async throws {
        try await mac.add("travel 1.0.0")
        mac.store.step = { now, request in if now == .before, request.hasPrefix("put templates/") { throw SyncStoreError(.full) } }
        await sync.use(storage)
        await waits(until: 900)
        XCTAssertEqual(status.failed.map(\.template), ["travel"])
        // Another one may fit.
        mac.store.step = { _, _ in }
        try await mac.add("travel 2.0.0")
        await waits(until: 0.5)
        advance(0.5)
        await waits(until: 60.5)
        XCTAssertEqual(status.failed, [])
    }

    /// The user hears of it until they were told, also if the pass failed after it.
    func testWhatLostIsSaid() async throws {
        let other = try LibraryMac(try scratch(), mac.store.store)
        for text in ["travel 1.0.0", "coast 1.0.0"] { try await other.add(text) }
        try await other.sync()
        try await other.add("coast 2.0.0")
        try await other.sync()
        try await mac.add("coast 9.0.0 mine")
        let coast = try await mac.store.store.list(TemplateOperation.archives).count
        XCTAssertEqual(coast, 3)
        let downloads = Locked(0)
        mac.store.step = { now, request in if now == .before, request.hasPrefix("download"), downloads.change({ $0 += 1; return $0 }) == 2 { throw SyncStoreError(.offline) } }
        await sync.use(storage)
        await waits(until: 30)
        XCTAssertEqual(status.lost, ["coast"])
        XCTAssertEqual(mac.trashed.value, ["coast 9.0.0 mine"])
        await sync.syncNow()
        XCTAssertEqual(status.lost, ["coast"])
        await sync.told()
        XCTAssertEqual(status.lost, [])
    }

    func testNothingGoesOnAfterTheEnd() async throws {
        try await mac.add("travel 1.0.0")
        let gate = Gate()
        mac.store.step = { now, request in if now == .before, request.hasPrefix("list") { try await gate.pass() } }
        await sync.use(storage)
        await eventually("the pass") { gate.count == 1 }
        await sync.shutDown()
        gate.open()
        await sync.syncNow()
        await sync.saved()
        let stored = try await mac.store.store.list("templates/").count
        XCTAssertEqual(stored, 0)
    }
}
