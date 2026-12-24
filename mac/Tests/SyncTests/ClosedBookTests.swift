import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// Books that sync without a window.
final class ClosedBookTests: EngineTestCase {
    private func syncs(_ macs: Mac..., limit: Duration = .seconds(60)) -> ClosedBookSyncs {
        ClosedBookSyncs(limit: limit) { folder in
            let mac = try XCTUnwrap(macs.first { $0.folder.lastPathComponent == folder.lastPathComponent && $0.folder.path == folder.path })
            let (session, engine, _) = try await mac.opened()
            return .init(session: session, engine: engine)
        }
    }
    private func close(_ mac: Mac) async { let result = await mac.session.close(); XCTAssertEqual(result, .closed) }
    /// The put of a commit waits until the test lets it go on. Returns when it has come there.
    private func hold(_ mac: Mac) -> (arrived: () async throws -> Void, letGo: () -> Void) {
        let (isThere, isFree) = (Locked(false), Locked(false))
        mac.store.step = { now, request in
            guard now == .before, request.hasPrefix("put"), request.contains("/snapshots/") else { return }
            isThere.change { $0 = true }
            while !isFree.value { try await Task.sleep(for: .milliseconds(5)) }
        }
        return ({ while !isThere.value { try await Task.sleep(for: .milliseconds(5)) } }, { isFree.change { $0 = true } })
    }

    func testAVersionThatWasSavedAsTheWindowClosedIsSent() async throws {
        let (one, other) = try await pair()
        try await one.title("The last edit")
        _ = try await one.export("segla", "an original")
        await close(one)
        let closed = syncs(one)
        await closed.sync(one.folder)
        await closed.finished(one.folder)
        guard case .ended(let outcome)? = await closed.state(of: one.folder) else { return XCTFail("no outcome") }
        XCTAssertEqual([outcome.pushed.count, outcome.originalsLeft], [1, 0])
        try await inSync(other.engine.sync())
        XCTAssertEqual(try other.title(), "The last edit")
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
        // It has let go of the book.
        try await one.open()
        try await assertSame(one, other)
    }

    func testAnOpenBookIsLeftToItsWindow() async throws {
        let (one, _) = try await pair(), before = try await commits().count
        try await one.title("Not saved yet")
        let closed = syncs(one)
        await closed.sync(one.folder)
        await closed.finished(one.folder)
        let (state, after) = (await closed.state(of: one.folder), try await commits().count)
        XCTAssertNil(state)
        XCTAssertEqual(after, before)
        try await inSync(one.engine.sync())
        XCTAssertEqual(try one.title(), "Not saved yet")
    }

    /// The book is opened while it is sent: what is there of the commit counts, and the window goes on.
    func testOpeningTheBookComesFirst() async throws {
        let (one, other) = try await pair()
        try await one.title("The last edit")
        await close(one)
        let closed = syncs(one), gate = hold(one)
        await closed.sync(one.folder)
        try await gate.arrived()
        let stopping = Task { await closed.stop(one.folder) }
        gate.letGo()
        await stopping.value
        let state = await closed.state(of: one.folder)
        XCTAssertNil(state)
        try await one.open()
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        XCTAssertEqual(try other.title(), "The last edit")
        try await assertSame(one, other)
        let count = try await commits().count
        XCTAssertEqual(count, 2, "it was sent once")
    }

    /// Whenever it is stopped, the book can be opened right after, also when it was only just being opened itself.
    func testItIsLetGoOfWheneverItIsStopped() async throws {
        let one = try await first()
        try await inSync(one.engine.start())
        await close(one)
        for wait in [0, 1, 3, 10, 20, 30, 40, 60] {
            let closed = syncs(one)
            await closed.sync(one.folder)
            try await Task.sleep(for: .milliseconds(wait))
            await closed.stop(one.folder)
            let (session, _, _) = try await one.opened()
            await session.close()
        }
    }

    func testItTakesNoLongerThanItMay() async throws {
        let (one, _) = try await pair()
        try await one.title("The last edit")
        await close(one)
        one.store.step = { now, request in if now == .before, request.hasPrefix("get") || request.hasPrefix("list") { try await Task.sleep(for: .seconds(100)) } }
        let closed = syncs(one, limit: .milliseconds(100))
        await closed.sync(one.folder)
        await closed.finished(one.folder)
        guard case .failed(let error)? = await closed.state(of: one.folder) else { return XCTFail("no error") }
        XCTAssertTrue(error is ClosedBookSyncs.Failure, "\(error)")
        try await one.open()
        let outcome = try await inSync(one.engine.sync())
        XCTAssertEqual(outcome.pushed.count, 1)
    }

    /// What needs the user waits for them, and nothing is changed.
    func testAConflictWaits() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        try await one.title("Mine")
        await close(one)
        let closed = syncs(one)
        await closed.sync(one.folder)
        await closed.finished(one.folder)
        guard case .ended(let outcome)? = await closed.state(of: one.folder), case .diverged = outcome.result else { return XCTFail("no conflict") }
        XCTAssertEqual(try one.title(), "Mine")
        await closed.shutDown()
        await closed.sync(one.folder)
        guard case .ended? = await closed.state(of: one.folder) else { return XCTFail("it began again") }
        try await one.open()
    }
}
