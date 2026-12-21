import Foundation

struct PictureTimeout: LocalizedError { var errorDescription: String? { "It did not answer in time." } }

/// The answer of `body`, or `PictureTimeout` once it showed no sign of life for `time`: it calls its argument to show one.
/// It is cancelled then, but not waited for: what hangs in a system framework need not hear a cancel.
func withPictureDeadline<Value: Sendable>(_ time: Duration, _ body: @escaping @Sendable (_ alive: @escaping @Sendable () -> Void) async throws -> Value) async throws -> Value {
    let state = PictureDeadline<Value>()
    let work = Task {
        do { state.end(.success(try await body { state.touch() })) } catch { state.end(.failure(error)) }
    }
    let timer = Task {
        while true {
            let until = state.last + time
            if until <= .now { break }
            try await Task.sleep(until: until, clock: .continuous)
        }
        state.end(.failure(PictureTimeout()))
        work.cancel()
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler { try await withCheckedThrowingContinuation { state.wait($0) } } onCancel: { work.cancel() }
}

private final class PictureDeadline<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?
    private var _last = ContinuousClock.now
    var last: ContinuousClock.Instant { lock.withLock { _last } }
    func touch() { lock.withLock { _last = .now } }
    func wait(_ continuation: CheckedContinuation<Value, Error>) {
        let done: Result<Value, Error>? = lock.withLock { if result == nil { waiter = continuation }; return result }
        if let done { continuation.resume(with: done) }
    }
    func end(_ own: Result<Value, Error>) {
        let waiting: CheckedContinuation<Value, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = own
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume(with: own)
    }
}
