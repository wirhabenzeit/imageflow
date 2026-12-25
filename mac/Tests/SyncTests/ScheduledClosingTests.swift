import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule

/// Books that are opened and closed, and those without a window.
final class ScheduledClosingTests: ScheduleTestCase {
    private func title() async throws -> String? { try await tips().last?.title.text }

    func testTheLastEditIsSentAsTheBookCloses() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        try await app.title("The last edit")
        await app.close()
        let sent = try await title()
        XCTAssertEqual(sent, "The last edit")
        // So there is no reason to open it again.
        let closed = await app.closed
        XCTAssertNil(closed)
        try await one.open()
    }

    /// The window does not wait for a remote that does not answer; the rest goes once it is closed.
    func testClosingTakesNoLongerThanItMay() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        try await app.title("The last edit")
        let gate = hold(one, "/snapshots/"), start = time.now
        let closing = Task { await app.close() }
        await eventually("it is being sent") { gate.count > 0 && self.time.hasSleeper(until: start + 5) }
        time.advance(5)
        await closing.value
        var sent = try await title()
        XCTAssertNotEqual(sent, "The last edit")
        gate.open()
        await eventually("it is sent without a window") { if case .inSync? = await app.closed?.state { return true }; return false }
        sent = try await title()
        XCTAssertEqual(sent, "The last edit")
        let count = try await commits().count
        XCTAssertEqual(count, 2, "it was sent once")
        try await app.open()
        await app.rest()
        let closed = await app.closed
        XCTAssertNil(closed, "it is open now")
    }

    func testAClosingThatWasCancelledGoesOn() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        await app.scheduler.willClose(app.id)
        app.signals.send(.woke)
        time.advance(100)
        await app.scheduler.closeWasCancelled(app.id)
        await eventually("it syncs again") { await app.runs() == 2 }
        await app.rest()
        try await app.title("Edited after that")
        await pass(8, app)
        let sent = try await title()
        XCTAssertEqual(sent, "Edited after that")
        // Also when the storage became another one meanwhile.
        await app.scheduler.willClose(app.id)
        await app.scheduler.use(.ready(SyncRemote(one.store), account: "one"))
        await app.scheduler.closeWasCancelled(app.id)
        await eventually("it syncs with that") { await app.isInSync }
    }

    /// The window is there while the last edit is sent. What the user does then is not on the remote yet when the book has closed.
    func testAnEditWhileTheBookClosesIsSentAfterIt() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        try await app.title("The last edit")
        await app.scheduler.willClose(app.id)
        var sent = try await title()
        XCTAssertEqual(sent, "The last edit")
        try await one.title("Later still")
        let result = await one.session.close()
        XCTAssertEqual(result, .closed)
        await app.scheduler.closed(app.id)
        await eventually("it is sent without a window", within: 10) { (try? await self.title()) == "Later still" }
        sent = try await title()
        XCTAssertEqual(sent, "Later still")
    }

    /// What a closing that was cancelled had sent says nothing of a later one.
    func testAnEditAfterACancelledClosingIsSentAfterTheNext() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        await app.scheduler.willClose(app.id)
        await app.scheduler.closeWasCancelled(app.id)
        await eventually("it syncs again") { await app.runs() == 2 }
        await app.rest()
        one.store.step = { _, _ in throw SyncStoreError(.offline) }
        try await app.title("Not sent")
        await pass(8, app)
        guard case .waitingForNetwork = await app.state else { return XCTFail("it was sent") }
        await app.close()
        one.store.step = { _, _ in }
        app.signals.send(.woke)
        await eventually("it is sent without a window", within: 10) { (try? await self.title()) == "Not sent" }
    }

    /// Originals that an earlier launch left. Nothing is known of them until a sync gets that far, so a book that is closed before goes on without a window.
    func testOriginalsLeftFromEarlierAreSentAfterAClosingWithoutEdits() async throws {
        let (one, other) = try await pair(), digest = try await one.export("segla", "a large original")
        _ = cut(one, .before, "/originals/")
        try await inSync(one.engine.sync())
        one.store.step = { _, _ in }
        try await inSync(other.engine.sync())
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        clock.wait(1)
        var timing = SyncTiming()
        timing.heldBack = 0
        let app = app(one, nil, timing), opening = await app.scheduler.willOpen(one.folder)
        try await one.open()
        // The first sync ends before the originals: a version waits for the user.
        let typing = try one.session.beginEdit()
        let id = await app.scheduler.opened(opening, SyncableBook(session: one.session, pictures: one.pictures))
        await eventually("it waits for the user", within: 10) { if case .waitingForUser? = await app.scheduler.status(of: id)?.state { return true }; return false }
        typing.end()
        let waits = await app.scheduler.willClose(id), key = "books/\(Self.bookID)/originals/\(digest).jpg"
        XCTAssertTrue(waits)
        let result = await one.session.close()
        XCTAssertEqual(result, .closed)
        var isThere = try await store.head(key) != nil
        XCTAssertFalse(isThere)
        await app.scheduler.closed(id)
        await eventually("it goes up without a window", within: 10) { (try? await self.store.head(key)) != nil }
        isThere = try await store.head(key) != nil
        XCTAssertTrue(isThere)
    }
    func testABookThatDoesNotSyncIsNotWaitedFor() async throws {
        let one = try await first(), app = try await running(one)
        let waits = await app.scheduler.willClose(app.id)
        XCTAssertFalse(waits)
    }

    /// Start Syncing, and what the user is told of its end.
    private func start(_ id: OpenBookID, _ scheduler: SyncScheduler) -> Locked<String?> {
        let ended = Locked<String?>(nil)
        Task {
            do {
                let result = try await scheduler.turnOn(id, on: scheduler.asked).result
                ended.change { $0 = "\(result)" }
            } catch {
                let words = error is CancellationError ? "cancelled" : "\(error)"
                ended.change { $0 = words }
            }
        }
        return ended
    }
    /// The first upload of a book takes longer than closing its window may.
    func testABookIsClosedDuringItsFirstUpload() async throws {
        let one = try await first(), app = app(one)
        try await app.open()
        let gate = hold(one, "/snapshots/"), begun = time.now, id = app.id!, scheduler = app.scheduler
        let ended = start(id, scheduler)
        await eventually("it is being sent") { gate.count > 0 }
        let closing = Task { await app.close() }
        await eventually("closing waits for it", within: 5) { self.time.hasSleeper(until: begun + 5) }
        time.advance(5)
        await closing.value
        await eventually("nobody is there to be told", within: 5) { ended.value == "cancelled" }
        gate.open()
        await eventually("it is sent without a window") { if case .inSync? = await app.closed?.state { return true }; return false }
        let count = try await commits().count
        XCTAssertEqual(count, 1)
    }
    /// It is waited for as any last edit is, and goes on if the book stays open after all.
    func testAFirstUploadThatEndsWhileTheBookCloses() async throws {
        let one = try await first(), app = app(one)
        try await app.open()
        let gate = hold(one, "/snapshots/"), start = time.now, id = app.id!, scheduler = app.scheduler
        let starting = Task { try await scheduler.turnOn(id, on: scheduler.asked) }
        await eventually("it is being sent") { gate.count > 0 }
        let closing = Task { await scheduler.willClose(id) }
        await eventually("closing waits for it") { self.time.hasSleeper(until: start + 5) }
        gate.open()
        await closing.value
        try await inSync(starting.value)
        await scheduler.closeWasCancelled(id)
        await eventually("it syncs") { await app.isInSync }
        await app.rest()
        await app.close()
        let closed = await app.closed, count = try await commits().count
        XCTAssertNil(closed, "nothing is left to send")
        XCTAssertEqual(count, 1)
    }

    /// Settings → Sync while a book begins to sync: nothing more goes to the storage before, and the book may begin with the next.
    func testAStartEndsWithItsStorage() async throws {
        let one = try await first(), app = app(one), theirs = WatchedStore(MemoryStore())
        try await app.open()
        let gate = hold(one, "/snapshots/"), id = app.id!, scheduler = app.scheduler
        let ended = start(id, scheduler)
        await eventually("it is being sent") { gate.count > 0 }
        await scheduler.use(.ready(SyncRemote(theirs), account: "two"))
        await eventually("it ends", within: 5) { ended.value == "cancelled" }
        gate.open()
        await eventually("it is off", within: 5) { if case .off(.neverStarted) = await app.state { return true }; return false }
        await app.rest()
        var count = try await commits().count
        XCTAssertEqual(count, 0)
        try await inSync(scheduler.turnOn(id, on: scheduler.asked))
        count = try await SyncRemote(theirs).commits(Self.bookID).count
        XCTAssertEqual(count, 1)
        count = try await commits().count
        XCTAssertEqual(count, 0)
    }

    /// At launch: what was saved and not sent goes, also without anybody opening the book.
    func testBooksAreSyncedAtLaunch() async throws {
        let (one, _) = try await pair()
        try await one.title("Not sent yet")
        let result = await one.session.close()
        XCTAssertEqual(result, .closed)
        let app = app(one)
        await app.scheduler.syncClosed([one.folder])
        await eventually("in sync") { if case .inSync? = await app.closed?.state { return true }; return false }
        let sent = try await title()
        XCTAssertEqual(sent, "Not sent yet")
        // A failure is tried again when the network is back.
        try await one.open()
        try await one.title("Offline")
        await one.session.close()
        one.store.step = { _, _ in throw SyncStoreError(.offline) }
        await app.scheduler.syncClosed([one.folder])
        await eventually("offline") { if case .waitingForNetwork? = await app.closed?.state { return true }; return false }
        let overview = await app.scheduler.current
        XCTAssertEqual(overview.summary, .waitingForNetwork)
        one.store.step = { _, _ in }
        app.signals.send(.networkChanged(isOnline: true))
        await eventually("it goes on") { (try? await self.title()) == "Offline" }
    }

    /// Whoever opens a book does not wait for a sync of it that hangs, and none begins until it is closed.
    func testABookIsOpenedWhileItSyncs() async throws {
        let (one, _) = try await pair()
        await one.session.close()
        let app = app(one), gate = hold(one, "get remote")
        await app.scheduler.syncClosed([one.folder])
        await eventually("it syncs") { gate.count == 1 }
        // Neither the gate opens nor the time passes.
        let opening = await app.scheduler.willOpen(one.folder)
        one.store.step = { _, _ in }
        let session = try await one.opened().0
        await app.scheduler.syncClosed([one.folder])
        await session.close()
        _ = one.store.requests()
        // It could not be opened after all.
        let repairs = await app.scheduler.failedToOpen(opening, BookError.unfinishedSync)
        XCTAssertEqual(repairs, [.fetchLostFiles, .copyUnfinished])
        XCTAssertEqual(one.store.requests(), [])
        app.signals.send(.woke)
        await eventually("now it may") { if case .inSync? = await app.closed?.state { return true }; return false }
    }

    func testAConflictOfAClosedBookIsShown() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await one.title("Mine")
        await one.session.close()
        let app = app(one)
        await app.scheduler.syncClosed([one.folder])
        await eventually("a conflict") { if case .diverged? = await app.closed?.state { return true }; return false }
        let overview = await app.scheduler.current
        XCTAssertEqual(overview.summary, .needsUser(1))
        try await app.open()
        await app.rest()
        // Closing it again changes nothing about it.
        let divergence = await app.divergence
        XCTAssertNotNil(divergence)
        await app.close()
        guard case .diverged? = await app.closed?.state else { return XCTFail("it is forgotten") }
    }

    func testABookThatDoesNotSyncIsNotShown() async throws {
        let one = try await first()
        await one.session.close()
        let app = app(one)
        await app.scheduler.syncClosed([one.folder])
        await eventually("nothing to say") { await app.scheduler.waitingFolders.isEmpty }
        let closed = await app.closed
        XCTAssertNil(closed)
        XCTAssertEqual(one.store.requests(), [])
    }

    /// A commit that is on its way is never cut off, so the end of the app does not wait for it for ever.
    func testQuittingIsBounded() async throws {
        let (one, other) = try await pair()
        try await one.title("On its way")
        await one.session.close()
        let app = app(one), isFree = Locked(false), isThere = Locked(false)
        one.store.step = { now, request in
            guard now == .before, request.hasPrefix("put"), request.contains("/snapshots/") else { return }
            isThere.change { $0 = true }
            while !isFree.value { try? await Task.sleep(for: .milliseconds(3)) }
        }
        await app.scheduler.syncClosed([one.folder])
        await eventually("it is on its way") { isThere.value }
        let start = time.now, quitting = Task { await app.scheduler.shutDown() }
        await eventually("it waits") { self.time.hasSleeper(until: start + 5) }
        time.advance(5)
        let isInTime = await quitting.value
        XCTAssertFalse(isInTime)
        isFree.change { $0 = true }

        // With nothing under way it ends at once.
        let theirs = try await running(other)
        let isDone = await theirs.scheduler.shutDown()
        XCTAssertTrue(isDone)
        let runs = await theirs.runs()
        time.advance(600)
        let now = await theirs.runs()
        XCTAssertEqual(now, runs)
    }
}

/// What the engine does for the scheduler.
final class ScheduledEngineTests: EngineTestCase {
    func testWhetherABookHasEdits() async throws {
        let one = try await first()
        var hasEdits = try await one.engine.hasEdits()
        XCTAssertTrue(hasEdits, "it never synced")
        try await inSync(one.engine.start())
        _ = one.store.requests()
        hasEdits = try await one.engine.hasEdits()
        XCTAssertFalse(hasEdits)
        try await one.title("Edited")
        hasEdits = try await one.engine.hasEdits()
        XCTAssertTrue(hasEdits)
        XCTAssertEqual(one.store.requests(), [])
    }

    func testOriginalsThatAreMovedApart() async throws {
        let (one, other) = try await pair()
        var options = SyncEngine.Options(mac: "Studio")
        options.movesOriginals = false
        let engine = SyncEngine(one.session, one.remote, pictures: one.pictures, options: options)
        _ = try await one.export("segla", "an original")
        try await inSync(engine.sync())
        XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") && $0.contains("/originals/") }, [])
        let moved = await engine.moveOriginals()
        XCTAssertEqual(moved?.originalsLeft, 0)
        let again = await engine.moveOriginals()
        XCTAssertNil(again)
        try await inSync(other.engine.sync())
        let missing = try await other.engine.deletionWarning().originalsNotHere
        XCTAssertEqual(missing, ["segla"])
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
    }
}
