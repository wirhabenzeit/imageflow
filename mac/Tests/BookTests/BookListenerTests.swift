import XCTest
@testable import ImageFlowBook

/// Listeners that are cancelled at the instant they are told something: the two may not wait for each other.
final class BookListenerTests: XCTestCase {
    private static let rounds = 20_000

    /// Runs `round` often on threads of its own; a round that never ends fails.
    private func often(_ what: String, _ round: @escaping @Sendable (Int) -> Void) async {
        let call = RulesCall<Void>()
        Thread.detachNewThread {
            for n in 0..<Self.rounds { round(n) }
            call.end(.success(()))
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { call.end(.failure(BookError.rulesSilent)) }
        do { try await call.answer() } catch { XCTFail("\(what) hangs") }
    }

    func testCancellingAListenerOfUpdates() async {
        let book = BookSnapshot(revision: .next(), folder: URL(fileURLWithPath: "/"), documents: [:]), history = BookHistory().state
        let report = UpdateReport(book, history)
        await often("cancelling") { _ in
            let updates = BookUpdates(report), task = Task { while await updates.next() != nil {} }
            while report.waiting == 0 { sched_yield() }
            DispatchQueue.concurrentPerform(iterations: 2) { $0 == 0 ? task.cancel() : report.tell(book, history, nil) }
        }
    }

    func testCancellingAListenerOfEvents() async {
        let listeners = Listeners<Int>([0])
        await often("cancelling") { n in
            let stream = listeners.stream(), listens = DispatchSemaphore(value: 0), task = Task { for await _ in stream { listens.signal() } }
            listens.wait()
            DispatchQueue.concurrentPerform(iterations: 2) { $0 == 0 ? task.cancel() : listeners.tell(n) }
        }
    }
}
