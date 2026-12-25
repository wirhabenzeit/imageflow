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

    func testABurstIsOneSync() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        await pass(10, app)
        let runs = await app.runs(), gate = hold(one, "get remote")
        for _ in 0..<5 { app.signals.send(.woke); app.signals.send(.remoteChanged) }
        await eventually("one is under way") { gate.count == 1 }
        for _ in 0..<5 { app.signals.send(.woke); app.signals.send(.becameActive(app.id)); app.signals.send(.remoteChanged) }
        try await app.title("Saved meanwhile")
        time.advance(20)
        // They have all been heard, and none began.
        app.signals.send(.resignedActive)
        await eventually("all are heard") { await app.scheduler.plan(app.id)?.isActive == false }
        XCTAssertEqual(gate.count, 1, "never two at once")
        gate.open()
        await eventually("one more") { await app.runs() == runs + 2 }
        await app.rest()
        let now = await app.runs()
        XCTAssertEqual(now, runs + 2)
        let titles = try await tips().map(\.title.text)
        XCTAssertEqual(titles, ["Saved meanwhile"])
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

    func testKeepingBoth() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await app.title("Mine")
        await pass(8, app)
        let found = await app.divergence, divergence = try XCTUnwrap(found)
        try await inSync(app.scheduler.keepBoth(app.id, divergence.id))
        let status = await app.status
        XCTAssertEqual(status.conflictCopies, try copies(one))
        XCTAssertEqual(status.conflictCopies.count, 1)
        XCTAssertEqual(try one.title(), "Theirs")
    }

    /// A version of another Mac waits for the user only so long. Then the sync ends, and says that something waits; when the user has finished, it goes on, with what was edited here.
    func testAVersionThatWaitsForTheUser() async throws {
        let (one, other) = try await pair()
        var timing = SyncTiming()
        timing.heldBack = 0
        let app = app(one, nil, timing)
        try await app.open()
        await app.rest()
        let typing = try one.session.beginEdit()
        try await other.caption("segla", "Theirs")
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await app.title("Mine")
        await pass(8, app)
        guard case .waitingForUser = await app.state else { return await XCTFail("\(app.state)") }
        var status = await app.status, runs = await app.runs()
        XCTAssertFalse(status.isSyncing)
        XCTAssertNil(status.retriesAt, "it is no failure")
        XCTAssertNotEqual(try one.caption("segla"), "Theirs")
        XCTAssertEqual(try one.title(), "Mine")
        // The user may ask, which changes nothing about it.
        await app.scheduler.syncNow(app.id)
        await eventually("asked again") { await app.runs() == runs + 1 }
        await app.rest()
        runs = await app.runs()
        typing.end()
        app.signals.send(.userFinished(app.id))
        await eventually("it goes on") { await app.isInSync }
        await app.rest()
        status = await app.status
        XCTAssertEqual(try one.caption("segla"), "Theirs")
        XCTAssertEqual(try one.title(), "Mine")
        try await inSync(other.engine.sync())
        XCTAssertEqual(try other.title(), "Mine")
        let now = await app.runs()
        XCTAssertEqual(now, runs + 1)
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

    func testOriginalsThatFailedAreTriedAgain() async throws {
        let (one, _) = try await pair(), app = try await running(one), kind = Locked(SyncStoreError.Kind.unavailable), tries = Locked(0)
        one.store.step = { now, asked in
            guard now == .before, asked.hasPrefix("put"), asked.contains("/originals/") else { return }
            tries.change { $0 += 1 }
            throw SyncStoreError(kind.value)
        }
        _ = try await one.export("segla", "a large original")
        try await app.title("With a photo")
        await pass(8, app)
        var status = await app.status
        XCTAssertEqual([status.originalsLeft, tries.value], [1, 1])
        XCTAssertNotNil(status.leftBecause)
        let isInSync = await app.isInSync
        XCTAssertTrue(isInSync, "the book is there")
        // An edit does not try them before their time.
        try await app.title("Edited")
        await pass(8, app)
        XCTAssertEqual(tries.value, 1)
        kind.change { $0 = .full }
        await pass(22, app)
        XCTAssertEqual(tries.value, 2)
        status = await app.status
        XCTAssertTrue(status.originalsHaveNoRoom)
        await pass(600, app)
        XCTAssertEqual(tries.value, 2, "there is no more room by itself")
        one.store.step = { _, _ in }
        await app.scheduler.syncNow(app.id)
        await eventually("sent") { await app.status.originalsLeft == 0 }
        await app.rest()
        status = await app.status
        XCTAssertFalse(status.originalsHaveNoRoom)
        XCTAssertNil(status.leftBecause)
    }

    func testWithoutAStorage() async throws {
        let (one, _) = try await pair(), app = app(one, .some(.none(reason: "No iCloud here.")))
        let opening = await app.scheduler.willOpen(one.folder)
        _ = await app.scheduler.failedToOpen(opening, BookError.missing)
        await app.scheduler.syncClosed([one.folder])
        try await app.open()
        _ = one.store.requests()
        app.signals.send(.woke)
        time.advance(600)
        guard case .unavailable("No iCloud here.") = await app.state else { return XCTFail("it syncs") }
        let overview = await app.scheduler.current
        XCTAssertEqual(overview.summary, .unavailable(reason: "No iCloud here."))
        do { _ = try await app.scheduler.remoteBooks(); XCTFail("a list") } catch { XCTAssertEqual(error as? SyncScheduleError, .unavailable(reason: "No iCloud here.")) }
        do { try await app.scheduler.turnOn(app.id, on: app.scheduler.asked); XCTFail("it began") } catch { XCTAssertEqual(error as? SyncScheduleError, .unavailable(reason: "No iCloud here.")) }
        XCTAssertEqual(one.store.requests(), [])
        // The user signs in.
        await app.scheduler.use(.ready(SyncRemote(one.store), account: "one"))
        await eventually("it syncs") { await app.isInSync }
        await app.rest()
        await app.scheduler.use(.none(reason: "Signed out."))
        await eventually("it does not") { if case .unavailable("Signed out.") = await app.state { return true }; return false }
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
    /// The record of a book says whose remote it began to sync with, also after a new launch. Nothing is asked of the other.
    func testAnotherAccountIsKnownAfterALaunch() async throws {
        let one = try await first(), before = app(one)
        try await before.open()
        try await inSync(before.scheduler.turnOn(before.id, on: before.scheduler.asked))
        await before.close()
        let theirs = WatchedStore(MemoryStore()), app = app(one, .ready(SyncRemote(theirs), account: "two"))
        try await app.open()
        await eventually("it stops") { if case .off(.otherAccount) = await app.state { return true }; return false }
        XCTAssertEqual(theirs.requests(), [])
        var record = try await one.record
        XCTAssertEqual(record.account, "one")
        await app.scheduler.use(.ready(SyncRemote(one.store), account: "one"))
        await eventually("it goes on") { await app.isInSync }
        // It is of the remote it stands beside. One without accounts has none.
        try await one.session.change(syncRecord: .stop)
        record = try await one.record
        XCTAssertEqual([record.account, record.isEnabled.map { "\($0)" }], ["one", "false"])
        try await one.session.change(syncRecord: .start(remoteID: "another"))
        record = try await one.record
        XCTAssertEqual([record.remoteID, record.account], ["another", nil])
    }
    /// Of a book whose record does not name an account, as Electron's do, only the identity of the remote tells, and nothing of the book goes there.
    func testAnotherAccountAfterALaunch() async throws {
        let (one, _) = try await pair(), theirs = WatchedStore(MemoryStore()), app = app(one, .ready(SyncRemote(theirs), account: "two"))
        try await app.open()
        await eventually("it stops") { if case .off(.otherRemote) = await app.state { return true }; return false }
        await pass(600, app)
        XCTAssertEqual(theirs.requests().filter { $0.contains("books/") }, [])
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
        var saving = BookSaving.onRequest
        saving.watches = false
        let session = try await BookSession.open(copy, locations: BookLocations(books: work.appendingPathComponent("Unseen/state")), rules: one.rules, saving: saving)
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

    func testANoticeIsShownOnce() async throws {
        let (one, _) = try await pair()
        let abandoned: [String: Any] = ["targetCommit": "c", "error": "No space", "at": "2026-12-01T10:00:00.000Z", "atOpen": true]
        let record: [String: Any] = ["version": 1, "remoteId": "r", "enabled": false, "abandoned": abandoned]
        try await one.set(record: record)
        let app = app(one)
        try await app.open()
        var status = await app.status
        XCTAssertEqual(status.notice?.error, "No space")
        try await app.scheduler.noticeWasShown(app.id)
        status = await app.status
        XCTAssertNil(status.notice)
        try await app.open()
        status = await app.status
        XCTAssertNil(status.notice)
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

    /// Whoever watches hears of the changes, and of the end.
    func testTheStreams() async throws {
        let (one, _) = try await pair(), app = app(one)
        try await app.open()
        let id: OpenBookID = app.id
        let heard = Task { () -> Int in
            var count = 0
            for await _ in await app.scheduler.statuses(of: id) { count += 1 }
            return count
        }
        let overviews = Task { () -> SyncOverview? in
            var last: SyncOverview?
            for await overview in await app.scheduler.overviews() { last = overview }
            return last
        }
        await app.rest()
        await pass(60, app)
        await app.close()
        let count = await heard.value
        XCTAssertGreaterThan(count, 0)
        await app.scheduler.shutDown()
        let last = await overviews.value
        XCTAssertEqual(last?.open.count, 0)
    }
}
