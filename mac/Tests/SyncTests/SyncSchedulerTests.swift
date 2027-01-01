import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule

/// Open books: when they sync, and what the app hears of it.
final class SyncSchedulerTests: ScheduleTestCase {
    func testEachTriggerIsOneSync() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        var runs = await app.runs()
        XCTAssertEqual(runs, 1, "it was opened")
        var isInSync = await app.isInSync
        XCTAssertTrue(isInSync)
        /// Exactly one more, `after` so many seconds and not before.
        func syncs(_ what: String, after seconds: TimeInterval = 0, line: UInt = #line, _ trigger: () async throws -> Void) async throws {
            try await trigger()
            if seconds > 0 {
                await app.rest(line: line)
                await pass(seconds - 0.5, app, line: line)
                let now = await app.runs()
                XCTAssertEqual(now, runs, "\(what), too early", line: line)
                time.advance(0.5)
            }
            await eventually(what, line: line) { await app.runs() == runs + 1 }
            await app.rest(line: line)
            runs += 1
            let now = await app.runs()
            XCTAssertEqual(now, runs, what, line: line)
        }
        try await syncs("the poll", after: 60) {}
        await pass(6, app)
        try await syncs("in front") { app.signals.send(.becameActive(app.id)) }
        try await syncs("the poll of the book in front", after: 15) {}
        app.signals.send(.resignedActive)
        await eventually("not in front") { await app.scheduler.plan(app.id)?.isActive == false }
        try await syncs("woke") { app.signals.send(.woke) }
        app.signals.send(.networkChanged(isOnline: false))
        await eventually("offline") { if case .waitingForNetwork = await app.state { return true }; return false }
        time.advance(600)
        await app.rest()
        let offline = await app.runs()
        XCTAssertEqual(offline, runs)
        try await syncs("the network is back") { app.signals.send(.networkChanged(isOnline: true)) }
        try await syncs("the remote has changed", after: 1) {
            app.signals.send(.remoteChanged)
            await eventually("heard") { await app.scheduler.plan(app.id)?.next?.at == self.time.now + 1 }
        }
        let before = try await commits().count
        try await syncs("saved, and at rest", after: 8) { try await app.title("Edited") }
        let after = try await commits().count
        XCTAssertEqual(after, before + 1)
        try await syncs("an agent is done", after: 1.5) {
            try await app.title("By an agent")
            app.signals.send(.agentFinished(app.id))
            await eventually("heard") { await app.scheduler.plan(app.id)?.next?.at == self.time.now + 1.5 }
        }
        isInSync = await app.isInSync
        XCTAssertTrue(isInSync)
    }

    /// Nothing is called here but the time.
    func testAnEditAppearsOnTheOtherMac() async throws {
        let (one, other) = try await pair(), app = try await running(one), theirs = try await running(other)
        try await app.title("From the studio")
        await pass(8, app)
        XCTAssertNotEqual(try other.title(), "From the studio")
        await pass(60, app, theirs)
        XCTAssertEqual(try other.title(), "From the studio")
        // The pull changed the book, too. That is not sent back, nor asked about.
        let count = try await commits().count
        _ = other.store.requests()
        await pass(8, theirs)
        XCTAssertEqual(other.store.requests(), [])
        try await theirs.title("And back")
        await pass(8, theirs)
        await pass(60, app, theirs)
        XCTAssertEqual(try one.title(), "And back")
        try await assertSame(one, other)
        let after = try await commits().count
        XCTAssertEqual(after, count + 1)
        let status = await app.status
        XCTAssertEqual(status.lastSynced, clock.now)
    }

    func testFailuresBackOffUntilTheNetworkIsBack() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        one.store.step = { _, _ in throw SyncStoreError(.offline) }
        await pass(60, app)
        var runs = await app.runs()
        for wait in [30.0, 60, 120] {
            let status = await app.status
            guard case .waitingForNetwork = status.state else { return XCTFail("\(status.state)") }
            XCTAssertEqual(status.retriesAt, clock.now.addingTimeInterval(wait))
            await pass(wait - 1, app)
            let early = await app.runs()
            XCTAssertEqual(early, runs)
            await pass(1, app)
            let now = await app.runs()
            XCTAssertEqual(now, runs + 1)
            runs = now
        }
        one.store.step = { _, _ in }
        app.signals.send(.networkChanged(isOnline: true))
        await eventually("it goes on") { await app.isInSync }
        await app.rest()
        let status = await app.status
        XCTAssertNil(status.retriesAt)
        await pass(60, app)
        let now = await app.runs()
        XCTAssertEqual(now, runs + 2)
    }

    func testAFullRemoteIsTriedWithTheNextSave() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        one.store.step = { now, request in if now == .before, request.hasPrefix("put") || request.hasPrefix("batch") { throw SyncStoreError(.full) } }
        try await app.title("Too much")
        await pass(8, app)
        guard case .storageFull = await app.state else { return XCTFail("not full") }
        let runs = await app.runs()
        await pass(600, app)
        var now = await app.runs()
        XCTAssertEqual(now, runs)
        one.store.step = { _, _ in }
        try await app.title("Less")
        await pass(8, app)
        now = await app.runs()
        let isInSync = await app.isInSync
        XCTAssertEqual(now, runs + 1)
        XCTAssertTrue(isInSync)
    }

    /// It is there until the user has decided, and costs a look now and then.
    func testADivergenceStaysUntilItIsResolved() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await app.title("Mine")
        await pass(8, app)
        let found = await app.divergence, divergence = try XCTUnwrap(found)
        XCTAssertEqual(divergence.conflicts.count, 1)
        let overview = await app.scheduler.current
        XCTAssertEqual(overview.summary, .needsUser(1))
        _ = one.store.requests()
        for _ in 0..<4 {
            await pass(60, app)
            let now = await app.divergence?.id
            XCTAssertEqual(now, divergence.id)
        }
        let asked = one.store.requests()
        XCTAssertFalse(asked.isEmpty)
        XCTAssertEqual(asked.filter { $0.contains("/content/") || $0.contains("/snapshots/") && $0.hasPrefix("get") || $0.hasPrefix("download") || $0.hasPrefix("put") }, [], "nothing is read or merged again")
        XCTAssertEqual(try one.title(), "Mine")

        // Of what is no more nothing is decided.
        try await app.title("Mine, again")
        let stale = try await app.scheduler.resolve(app.id, divergence.id, choices: MergeChoices(defaultSide: .local))
        let latest = try diverged(stale)
        XCTAssertNotEqual(latest.id, divergence.id)
        try await inSync(app.scheduler.resolve(app.id, latest.id, choices: MergeChoices(defaultSide: .local)))
        await app.rest()
        let isInSync = await app.isInSync
        XCTAssertTrue(isInSync)
        try await inSync(other.engine.sync())
        XCTAssertEqual(try other.title(), "Mine, again")
    }

    func testTurningSyncOnAndOff() async throws {
        let one = try await first(), app = app(one)
        try await app.open()
        guard case .off(.neverStarted) = await app.state else { return XCTFail("it syncs") }
        await pass(600, app)
        XCTAssertEqual(one.store.requests(), [])
        try await inSync(app.scheduler.turnOn(app.id, on: app.scheduler.asked))
        await app.rest()
        try await app.title("Sent")
        await pass(8, app)
        var count = try await commits().count
        XCTAssertEqual(count, 2)
        // Also from the middle of a sync.
        let gate = hold(one, "get remote")
        app.signals.send(.woke)
        await eventually("a sync is under way") { gate.count == 1 }
        try await app.scheduler.turnOff(app.id, on: app.scheduler.asked)
        one.store.step = { _, _ in }
        guard case .off(.stopped) = await app.state else { return XCTFail("it syncs still") }
        try await one.title("Not sent")
        try await one.session.save()
        app.signals.send(.woke)
        await pass(600, app)
        count = try await commits().count
        XCTAssertEqual(count, 2)
        try await inSync(app.scheduler.turnOn(app.id, on: app.scheduler.asked))
        count = try await commits().count
        XCTAssertEqual(count, 3)
    }

    func testDeletingFromTheRemote() async throws {
        let (one, other) = try await pair()
        _ = try await other.export("segla", "an original")
        try await inSync(other.engine.sync())
        let app = try await running(one), theirs = try await running(other)
        let warning = try await app.scheduler.deletionWarning(app.id, on: app.scheduler.asked)
        XCTAssertEqual(warning.originalsNotHere, ["segla"])
        XCTAssertEqual(warning.versionsNotHere.count, 0)
        let fetched = try await app.scheduler.fetchOriginals(app.id)
        XCTAssertEqual(fetched.placed, ["segla"])
        let after = try await app.scheduler.deletionWarning(app.id, on: app.scheduler.asked)
        XCTAssertEqual(after.originalsNotHere, [])
        try await app.scheduler.deleteFromRemote(app.id, after: app.scheduler.deletionWarning(app.id, on: app.scheduler.asked), on: app.scheduler.asked)
        guard case .off(.stopped) = await app.state else { return XCTFail("it syncs still") }
        await pass(60, app, theirs)
        guard case .deleted(let date?) = await theirs.state else { return XCTFail("not deleted") }
        XCTAssertLessThan(abs(date.timeIntervalSince(clock.now)), 120)
        // Nothing more is asked.
        _ = other.store.requests()
        await pass(600, theirs)
        XCTAssertEqual(other.store.requests(), [])
    }

    /// While originals go up, the next edit does.
    func testOriginalsHoldUpNothing() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        let gate = hold(one, "/originals/")
        // The listing is let through: only what is put waits.
        one.store.step = { now, asked in if now == .before, asked.hasPrefix("put"), asked.contains("/originals/") { try await gate.pass() } }
        _ = try await one.export("segla", "a large original")
        try await app.title("With a photo")
        time.advance(8)
        await eventually("it goes up") { gate.count == 1 }
        await eventually("the progress is told") { await app.status.sending?.total == 1 }
        try await app.title("The next edit")
        time.advance(8)
        await eventually("the edit is there") { (try? await self.tips().last?.title.text) == "The next edit" }
        let status = await app.status
        XCTAssertNotNil(status.sending)
        XCTAssertEqual(gate.count, 1)
        gate.open()
        await app.rest()
        let after = await app.status
        XCTAssertNil(after.sending)
        XCTAssertEqual(after.originalsLeft, 0)
        try await inSync(other.engine.sync())
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
    }

    func testAnotherAccount() async throws {
        let (one, _) = try await pair(), app = try await running(one), theirs = WatchedStore(MemoryStore())
        try await app.title("Not theirs")
        await app.scheduler.use(.ready(SyncRemote(theirs), account: "two"))
        await eventually("it stops") { if case .off(.otherAccount) = await app.state { return true }; return false }
        await pass(600, app)
        XCTAssertEqual(theirs.requests(), [])
        // The first one again.
        await app.scheduler.use(.ready(SyncRemote(one.store), account: "one"))
        await eventually("it goes on") { await app.isInSync }
        let title = try await tips().last?.title.text
        XCTAssertEqual(title, "Not theirs")
    }

    func testANewerImageFlow() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        one.store.step = { now, _ in if now == .before { throw SyncRemoteError.newerFormat } }
        await pass(60, app)
        guard case .needsUpdate = await app.state else { return XCTFail("it goes on") }
        let runs = await app.runs()
        app.signals.send(.woke)
        await pass(600, app)
        let now = await app.runs()
        XCTAssertEqual(now, runs)
        one.store.step = { _, _ in }
        await app.scheduler.syncNow(app.id)
        await eventually("the user asked") { await app.isInSync }
    }

    /// Which book it is comes first.
    func testAQuestionIsWaitedFor() async throws {
        let (one, _) = try await pair(), app = app(one)
        await one.session.abandon()
        let copy = work.appendingPathComponent("Unseen/Coast.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: one.folder, to: copy)
        let session = try await BookSession.open(copy, locations: BookLocations(books: work.appendingPathComponent("Unseen/state")), rules: one.rules, outsideChanges: .reportedByHost, saving: .onRequest)
        let opening = await app.scheduler.willOpen(copy)
        let id = await app.scheduler.opened(opening, SyncableBook(session: session, pictures: nil))
        guard case .question(let question)? = await app.scheduler.status(of: id)?.state else { return XCTFail("no question") }
        let isKnown = try await app.scheduler.isKnown(question.id), isOther = try await app.scheduler.isKnown(UUID().uuidString.lowercased())
        XCTAssertTrue(isKnown)
        XCTAssertFalse(isOther)
        _ = one.store.requests()
        app.signals.send(.woke)
        time.advance(600)
        await eventually("heard") { await app.scheduler.runs(id) > 0 }
        XCTAssertEqual(one.store.requests(), [])
        try await session.answer(.same)
        await app.scheduler.questionAnswered(id)
        guard case .off(.neverStarted)? = await app.scheduler.status(of: id)?.state else { return XCTFail("it is not settled") }
        await session.abandon()
    }

    func testABookOfTheRemoteIsDownloaded() async throws {
        let (one, _) = try await pair(), app = try await running(one), books = try await app.scheduler.remoteBooks()
        XCTAssertEqual(books.map(\.book.bookID), [Self.bookID])
        let third = work.appendingPathComponent("Third", isDirectory: true), place = third.appendingPathComponent("Coast.imageflow", isDirectory: true)
        try FileManager.default.createDirectory(at: third, withIntermediateDirectories: true)
        let signals = FakeSignals(), locations = BookLocations(books: third.appendingPathComponent("state"))
        let scheduler = SyncScheduler(.ready(SyncRemote(store), account: nil), locations: locations, mac: "Third", signals: signals, clock: time.clock) { _ in throw BookError.missing }
        try await scheduler.download(Self.bookID, to: place, staging: third.appendingPathComponent("downloads"))
        XCTAssertEqual(try one.title(in: place), try one.title())
        let plan = try await scheduler.planCleanUp(on: scheduler.asked)
        XCTAssertEqual(plan.objects, 0)
        let cleaned = try await scheduler.cleanUp(plan, on: scheduler.asked)
        XCTAssertEqual(cleaned.objects, 0)
        await scheduler.shutDown()
    }

    /// Each connects the book anew, and the last one counts: one sync, and not one for each.
    func testStoragesThatComeAtOnceConnectABookOnce() async throws {
        let (one, _) = try await pair(), app = app(one)
        try await app.open()
        await app.rest()
        let before = await app.runs(), remotes = (0..<3).map { _ in SyncRemote(one.store) }
        await app.scheduler.use(remotes.map { .ready($0, account: "one") })
        await app.rest()
        let runs = await app.runs(), isInSync = await app.isInSync
        XCTAssertEqual(runs, before + 1)
        XCTAssertTrue(isInSync)
    }

    func testNothingBeginsOnceItIsShutDown() async throws {
        let (one, _) = try await pair(), app = app(one)
        // At once, before anything that the scheduler began has run.
        await app.scheduler.shutDown()
        app.signals.send(.networkChanged(isOnline: false))
        try await app.open()
        try await one.title("Later")
        try await one.session.save()
        try await Task.sleep(for: .milliseconds(50))
        let (isOnline, isConnected, runs) = (await app.scheduler.isOnline, await app.scheduler.isConnected(app.id), await app.runs())
        XCTAssertTrue(isOnline)
        XCTAssertFalse(isConnected)
        XCTAssertEqual(runs, 0)
    }

    func testAnOpenBookIsLetGoOfAtShutDown() async throws {
        let (one, _) = try await pair(), app = app(one)
        try await app.open()
        await app.rest()
        await app.scheduler.shutDown()
        let hears = await app.scheduler.hearsSaves(app.id)
        XCTAssertFalse(hears)
    }

    func testASchedulerThatNobodyHasGoes() async throws {
        let signals = FakeSignals(), store = MemoryStore(), clock = ManualTime(clock).clock, locations = BookLocations(books: FileManager.default.temporaryDirectory)
        var scheduler: SyncScheduler? = SyncScheduler(.ready(SyncRemote(store), account: nil), locations: locations, mac: nil, signals: signals, clock: clock) { _ in throw CancellationError() }
        weak let left = scheduler
        signals.send(.networkChanged(isOnline: false))
        await eventually("it listens") { await left?.isOnline == false }
        scheduler = nil
        await eventually("it is gone") { left == nil }
    }
}
