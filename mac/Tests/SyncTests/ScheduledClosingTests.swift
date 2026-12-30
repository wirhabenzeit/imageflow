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

    /// Another Mac has converted the book, and this one has a change of its own: nothing happens to it until the user has answered, and it is no error.
    func testABookThatAnotherMacConvertedWaitsForItsUser() async throws {
        let (one, other) = try await pair(converts: true)
        try await other.session.convert(.convert)
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        await one.session.close()
        let file = one.folder.appendingPathComponent("project.json"), mine = try Data(String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\n}", with: ",\n  \"mine\": 1\n}").utf8)
        try mine.write(to: file)
        let app = app(one)
        await app.scheduler.syncClosed([one.folder])
        await eventually("it is known") { if case .convertedElsewhere? = await app.closed?.state { return true }; return false }
        let overview = await app.scheduler.current
        XCTAssertEqual(overview.summary, .needsUser(1))
        try await app.open()
        await app.rest()
        time.advance(3600)
        await app.rest()
        guard case .convertedElsewhere = await app.state else { return await XCTFail("\(app.state)") }
        XCTAssertEqual(try Data(contentsOf: file), mine)

        try await one.session.convert(.convert)
        await app.scheduler.syncNow(app.id)
        await eventually("it syncs") { await app.isInSync }
        await app.rest()
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertNotNil(try one.json("project.json")["mine"])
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
}
