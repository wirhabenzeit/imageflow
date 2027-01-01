import ImageFlowConcurrency
import XCTest

/// Work that is done one after the other, and a continuation that several callbacks try.
@MainActor
final class OneByOneTests: XCTestCase {
    private struct Broken: Error {}

    func testEachPieceHasItsTurnWhateverBecameOfTheOneBefore() async throws {
        var turns = OneByOne(), done: [String] = []
        let goOn = FirstAnswer<Void>()
        await turns.ended()
        let first = turns.add {
            try? await goOn.answer()
            done.append("first")
            return 1
        }
        let broken = turns.attempt { () async throws -> Int in
            done.append("broken")
            throw Broken()
        }
        // Cancelled before its turn, it still has it, and only it hears of that.
        turns.add { done.append(Task.isCancelled ? "cancelled" : "not cancelled") }
        turns.cancelNewest()
        turns.add { done.append(Task.isCancelled ? "cancelled, too" : "last") }
        // Who waits and gives up takes nothing from it.
        let waiting = Task { await first.value }
        waiting.cancel()
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(done, [])
        goOn.end(.success(()))
        let value = await first.value
        XCTAssertEqual(value, 1)
        await turns.ended()
        XCTAssertEqual(done, ["first", "broken", "cancelled", "last"])
        do { _ = try await broken.value; XCTFail("It failed.") } catch { XCTAssertTrue(error is Broken) }
        // Nothing is kept of what is done, and the next piece begins at once.
        let next = await turns.add { "next" }.value
        XCTAssertEqual(next, "next")
    }

    /// Of work that can fail, too, it is what it returned that is looked at: the test runner itself keeps an error that was thrown in it, which a program of its own does not.
    func testNothingIsKeptOfWhatIsDone() async {
        final class Kept: Sendable {}
        var turns = OneByOne()
        weak var added: Kept?, attempted: Kept?
        do {
            let value = Kept()
            added = value
            turns.add { value }
        }
        await turns.ended()
        for _ in 0..<20 where added != nil { await Task.yield() }
        XCTAssertNil(added, "what the newest piece returned is kept after it is done")
        do {
            let value = Kept()
            attempted = value
            turns.attempt { () async throws -> Kept in value }
        }
        await turns.ended()
        for _ in 0..<20 where attempted != nil { await Task.yield() }
        XCTAssertNil(attempted, "what the newest piece that could fail returned is kept after it is done")
        // Cancelling when all is done does nothing, and the next piece is not cancelled by it.
        turns.cancelNewest()
        let cancelled = await turns.add { Task.isCancelled }.value
        XCTAssertFalse(cancelled)
    }

    func testTheFirstOfSeveralCallbacksCounts() async throws {
        let value = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
            let once = Once(continuation)
            DispatchQueue.concurrentPerform(iterations: 8) { _ in once.resume(with: .success(7)) }
            once.resume(with: .failure(Broken()))
        }
        XCTAssertEqual(value, 7)
    }

    func testAllWhoWaitForOneAnswerHearIt() async throws {
        let call = FirstAnswer<Int>()
        let waiting = (0..<3).map { _ in Task { try await call.answer() } }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(call.end(.success(7)))
        XCTAssertFalse(call.end(.success(8)))
        for one in waiting { let value = try await one.value; XCTAssertEqual(value, 7) }
        // One that is cancelled gives the question up for all.
        let other = FirstAnswer<Int>(), first = Task { try await other.answer() }, second = Task { try await other.answer() }
        for _ in 0..<20 { await Task.yield() }
        first.cancel()
        do { _ = try await second.value; XCTFail("It was given up.") } catch { XCTAssertTrue(error is CancellationError) }
    }
}
