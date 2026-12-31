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
        await waits(until: 60.5)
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

    func testAnotherStorageWaitsForTheUser() async throws {
        try await mac.add("travel 1.0.0")
        await sync.use(storage)
        await waits(until: 60)
        // As when another account is signed in.
        let other = MemoryStore(), watched = WatchedStore(other), isAway = Locked(false), next = SyncStorage.ready(SyncRemote(watched), account: "two")
        watched.step = { _, _ in if isAway.value { throw SyncStoreError(.offline) } }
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

        // Two templates with one ID: neither is touched until the user has chosen, also if the storage did not answer then.
        let away = try LibraryMac(try scratch(), other)
        try await away.add("coast 1.0.0")
        try await away.sync()
        try await mac.add("coast 1.0.0 mine")
        let asked = await sync.syncNow(), question = try XCTUnwrap(asked.last.questions.first)
        XCTAssertEqual(asked.last.questions.count, 1)
        XCTAssertEqual(asked.notices().map(\.answers), [[.ok], [.keepMine, .takeOther]].suffix(asked.lost.isEmpty ? 1 : 2))
        isAway.change { $0 = true }
        let failed = await sync.answer(question, keepsMine: true)
        XCTAssertNotNil(failed.problem)
        XCTAssertEqual(failed.last.questions, [question])
        isAway.change { $0 = false }
        let kept = await sync.syncNow()
        XCTAssertEqual([kept.last.sent, kept.last.questions.map(\.template)], [["coast"], []])
        XCTAssertEqual(mac.templates["coast"], "coast 1.0.0 mine")

        // Chosen in the settings: that says it.
        let third = MemoryStore()
        await sync.chosen()
        await sync.use(.none(reason: "asked"))
        await sync.use(.ready(SyncRemote(third), account: nil))
        await eventually("the chosen storage") { self.status.lastSynced != nil }
        XCTAssertNil(status.pause)
        stored = try await third.list(TemplateOperation.operations).count
        XCTAssertEqual(stored, 2)
    }

    /// The choice is made while a pass runs that began without it, and that ends with the same question.
    func testAChoiceDuringAPassCounts() async throws {
        try await mac.add("travel 1.0.0")
        await sync.use(storage)
        await waits(until: 60)
        // Another storage in the same place.
        try await mac.store.store.delete(try await mac.store.store.list("").map(\.key))
        let isHeld = Locked(true)
        mac.store.step = { now, request in
            while now == .before, request.hasPrefix("get "), isHeld.value { try await Task.sleep(for: .milliseconds(5)) }
        }
        await sync.remoteChanged()
        await eventually("a pass") { self.status.isSyncing }
        let sync = sync!, id = storage.id, chosen = Task { await sync.syncHere(id) }
        // The pass goes on only once the choice has been made.
        await eventually("the choice") { await sync.isAwaited }
        isHeld.change { $0 = false }
        let done = await chosen.value
        XCTAssertNil(done.pause)
        XCTAssertNil(done.problem)
        let stored = try await mac.store.store.list(TemplateOperation.operations).count
        XCTAssertEqual(stored, 1)
    }
}
