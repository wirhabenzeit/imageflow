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

    func testTheFirstOfSeveralCallbacksCounts() async throws {
        let value = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
            let once = Once(continuation)
            DispatchQueue.concurrentPerform(iterations: 8) { _ in once.resume(with: .success(7)) }
            once.resume(with: .failure(Broken()))
        }
        XCTAssertEqual(value, 7)
    }
}
