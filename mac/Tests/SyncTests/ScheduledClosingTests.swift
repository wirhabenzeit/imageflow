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
        let missing = try await other.engine.originalsNotHere()
        XCTAssertEqual(missing, ["segla"])
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
    }
}
