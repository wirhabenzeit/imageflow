import Synchronization

/// Lets tasks wait until a state has changed, in place of looking every few milliseconds. Whoever waits looks at the state in a loop, and calls `next` while it is not as wanted:
///
///     while !isReady { try await changes.next() }
///
/// Whoever changes the state calls `note` then. The state belongs to an actor, as the main one, and both happen there: `next` runs where its caller does, so nothing comes between the look and the wait,
/// and no change is missed.
///
/// A task that is cancelled does not wait on: `next` throws a `CancellationError` at once, also when it was cancelled before. The others that wait hear nothing of it. What has to go on
/// waiting all the same, as an edit that was made does (`BookSession.takesEdits`), is not for this.
public final class StateChanges: Sendable {
    private struct Waiting {
        let told: CheckedContinuation<Void, Never>, timer: Task<Void, any Error>?
        func end() {
            timer?.cancel()
            told.resume()
        }
    }
    private let state = Mutex<(last: Int, waiting: [Int: Waiting])>((0, [:]))

    public init() {}

    /// Those that wait look again, once whoever changes the state is done with it.
    public func note() {
        let woken = state.withLock { state in
            defer { state.waiting = [:] }
            return state.waiting
        }
        for one in woken.values { one.end() }
    }

    /// Returns after the next change, or when the time is up. Throws once the task is cancelled.
    public func next(within limit: Duration? = nil, isolation: isolated (any Actor)? = #isolation) async throws {
        let id = state.withLock { state in
            state.last += 1
            return state.last
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { told in
                let waits = state.withLock { state in
                    // Looked at with the lock: one cancelled later finds itself among those who wait.
                    if Task.isCancelled { return false }
                    // A timer that is over at once waits for the lock, too.
                    state.waiting[id] = Waiting(told: told, timer: limit.map { limit in
                        Task.detached {
                            try await Task.sleep(for: limit)
                            self.wake(id)
                        }
                    })
                    return true
                }
                if !waits { told.resume() }
            }
        } onCancel: { wake(id) }
        try Task.checkCancellation()
    }
    /// Returns whether it is so: at once, after the change that made it so, or false when the time is up. Throws once the task is cancelled.
    public func wait(within limit: Duration, isolation: isolated (any Actor)? = #isolation, until isSo: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + limit
        while !isSo() {
            let left = end - .now
            guard left > .zero else { return false }
            try await next(within: left)
        }
        return true
    }
    private func wake(_ id: Int) { state.withLock { $0.waiting.removeValue(forKey: id) }?.end() }

    /// How many wait.
    package var count: Int { state.withLock { $0.waiting.count } }
}
