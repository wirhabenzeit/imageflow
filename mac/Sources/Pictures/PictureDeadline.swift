import Foundation
import ImageFlowConcurrency
import Synchronization

struct PictureTimeout: LocalizedError { var errorDescription: String? { "It did not answer in time." } }

/// The answer of `body`, or `PictureTimeout` once it showed no sign of life for `time`: it calls its argument to show one.
/// It is cancelled then, but not waited for: what hangs in a system framework need not hear a cancel.
func withPictureDeadline<Value: Sendable>(_ time: Duration, _ body: @escaping @Sendable (_ alive: @escaping @Sendable () -> Void) async throws -> Value) async throws -> Value {
    let call = FirstAnswer<Value>(), last = Mutex(ContinuousClock.now)
    let work = Task { @Sendable in
        do { call.end(.success(try await body { last.withLock { $0 = .now } })) } catch { call.end(.failure(error)) }
    }
    let timer = Task {
        while true {
            let until = last.withLock { $0 } + time
            if until <= .now { break }
            try await Task.sleep(until: until, clock: .continuous)
        }
        call.end(.failure(PictureTimeout()))
        work.cancel()
    }
    defer { timer.cancel() }
    // A caller who is cancelled cancels the work, and waits for what it says to that: in a task of its own, as the wait would else end at once.
    return try await withTaskCancellationHandler { try await Task { try await call.answer() }.value } onCancel: { work.cancel() }
}
