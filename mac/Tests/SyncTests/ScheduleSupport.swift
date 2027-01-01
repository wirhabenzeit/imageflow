import XCTest
@testable import ImageFlowBook
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule

/// The time of the scheduler, which stands still until a test moves it.
final class ManualTime: @unchecked Sendable {
    private let lock = NSLock(), dates: TestClock
    private var time: TimeInterval = 0
    private var sleepers: [UUID: (until: TimeInterval, wake: CheckedContinuation<Void, Never>)] = [:]
    init(_ dates: TestClock) { self.dates = dates }

    var clock: SyncClock { SyncClock(now: { self.now }, date: { self.dates.now }, sleep: { try await self.sleep($0) }) }
    var now: TimeInterval { lock.withLock { time } }
    func hasSleeper(until end: TimeInterval) -> Bool { lock.withLock { sleepers.values.contains { $0.until == end } } }
    func advance(_ seconds: TimeInterval) {
        dates.wait(seconds)
        let woken = lock.withLock {
            time += seconds
            let due = sleepers.filter { $0.value.until <= time }
            for id in due.keys { sleepers[id] = nil }
            return due.values.map(\.wake)
        }
        for one in woken { one.resume() }
    }
    private func sleep(_ until: TimeInterval) async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                let isOver: Bool = lock.withLock {
                    if until <= time || Task.isCancelled { return true }
                    sleepers[id] = (until, wake)
                    return false
                }
                if isOver { wake.resume() }
            }
        } onCancel: { lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume() }
        try Task.checkCancellation()
    }
}

final class FakeSignals: SyncSignals {
    private let stream: AsyncStream<SyncSignal>, sender: AsyncStream<SyncSignal>.Continuation
    init() { (stream, sender) = AsyncStream.makeStream() }
    func signals() -> AsyncStream<SyncSignal> { stream }
    func send(_ signal: SyncSignal) { sender.yield(signal) }
}

extension SyncScheduler {
    /// How many syncs have begun.
    func runs(_ id: OpenBookID) -> Int { books[id]?.begun ?? 0 }
    /// What a user is asked about who is asked now.
    var asked: SyncStorageID { storage.id ?? SyncStorageID(remote: SyncRemote(MemoryStore()), account: nil) }
    var waitingFolders: Set<URL> { closedFolders }
    func isConnected(_ id: OpenBookID) -> Bool { books[id]?.engine != nil || books[id]?.saves != nil }
    func hearsSaves(_ id: OpenBookID) -> Bool { books[id]?.saves.map { !$0.isCancelled } ?? false }
    /// One after the other, before anything else has its turn.
    func use(_ storages: [SyncStorage]) { for storage in storages { use(storage) } }
    func plan(_ id: OpenBookID) -> SyncPlan? { books[id]?.plan }
    /// Nothing runs; and what is waited for next.
    func rest(_ id: OpenBookID) -> (isResting: Bool, until: TimeInterval?) {
        guard let book = books[id] else { return (true, nil) }
        let next = book.plan.next?.at
        return (book.run == nil && book.originals == nil && book.requests == 0 && book.engine != nil && (next == nil || book.timer != nil), next)
    }
}

/// The app on one Mac, as far as sync knows it.
final class App: @unchecked Sendable {
    let mac: Mac, time: ManualTime, signals = FakeSignals(), scheduler: SyncScheduler
    private(set) var id: OpenBookID!

    init(_ mac: Mac, _ time: ManualTime, _ storage: SyncStorage? = nil, _ timing: SyncTiming = SyncTiming()) {
        (self.mac, self.time) = (mac, time)
        scheduler = SyncScheduler(storage ?? .ready(SyncRemote(mac.store), account: "one"), locations: mac.locations, mac: mac.name, signals: signals, timing: timing, clock: time.clock) { _ in
            SyncableBook(session: try await mac.opened().0, pictures: mac.pictures)
        }
    }
    func open() async throws {
        let opening = await scheduler.willOpen(mac.folder)
        try await mac.open()
        id = await scheduler.opened(opening, SyncableBook(session: mac.session, pictures: mac.pictures))
    }
    func close() async {
        await scheduler.willClose(id)
        let result = await mac.session.close()
        XCTAssertEqual(result, .closed)
        await scheduler.closed(id)
    }
    var status: BookSyncStatus { get async { await scheduler.status(of: id) ?? BookSyncStatus(.unavailable(reason: "closed")) } }
    var state: BookSyncState { get async { await status.state } }
    var isInSync: Bool { get async { if case .inSync = await state { return true }; return false } }
    var divergence: SyncDivergence? { get async { if case .diverged(let divergence) = await state { return divergence }; return nil } }
    var closed: BookSyncStatus? { get async { await scheduler.current.closed.first?.value } }
    /// Counted from here on.
    func runs() async -> Int { await scheduler.runs(id) }

    /// Returns when nothing runs, and the scheduler waits for the time.
    func rest(line: UInt = #line) async {
        await eventually("rest", line: line) {
            let (isResting, until) = await self.scheduler.rest(self.id)
            return isResting && (until.map { self.time.hasSleeper(until: $0) } ?? true)
        }
    }
    /// An edit, saved, that the scheduler has heard of.
    func title(_ title: String, line: UInt = #line) async throws {
        try await mac.title(title)
        try await save(line: line)
    }
    func save(line: UInt = #line) async throws {
        let now = time.now
        try await mac.session.save()
        await eventually("the save was heard", line: line) { await self.scheduler.plan(self.id)?.lastSave == now }
    }
}

/// Waits for what another task does. The limit only ends a test that hangs.
func eventually(_ what: String, within seconds: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(3))
    }
    XCTFail("Not in time: " + what, file: file, line: line)
}

class ScheduleTestCase: EngineTestCase {
    private(set) var time: ManualTime!
    private var apps: [App] = []
    override func setUp() async throws {
        try await super.setUp()
        time = ManualTime(clock)
    }
    override func tearDown() async throws {
        // Whatever a test holds up is let go of.
        for app in apps { app.mac.store.step = { _, _ in } }
        for app in apps { _ = Task { await app.scheduler.shutDown() } }
        apps = []
        try await super.tearDown()
    }
    func app(_ mac: Mac, _ storage: SyncStorage? = nil, _ timing: SyncTiming = SyncTiming()) -> App {
        let app = App(mac, time, storage, timing)
        apps.append(app)
        return app
    }
    /// A Mac with its book open, and at rest after the first sync.
    func running(_ mac: Mac) async throws -> App {
        let app = app(mac)
        try await app.open()
        await app.rest()
        _ = mac.store.requests()
        return app
    }
    /// Lets the time pass, and waits for what comes of it.
    func pass(_ seconds: TimeInterval, _ apps: App..., line: UInt = #line) async {
        time.advance(seconds)
        for app in apps { await app.rest(line: line) }
    }
    /// Requests of a kind wait until the test lets them go.
    func hold(_ mac: Mac, _ request: String) -> Gate {
        let gate = Gate()
        mac.store.step = { now, asked in if now == .before, asked.contains(request) { try await gate.pass() } }
        return gate
    }
}
final class Gate: Sendable {
    private let held = Locked(0), isOpen = Locked(false)
    /// How many have come there.
    var count: Int { held.value }
    func open() { isOpen.change { $0 = true } }
    func pass() async throws {
        held.change { $0 += 1 }
        while !isOpen.value { try await Task.sleep(for: .milliseconds(3)) }
    }
}
