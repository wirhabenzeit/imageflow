import Synchronization

/// One question that whoever asks may give up: to the document rules, when the caller is cancelled or the book closes, to the disk, which may hang, or to another program. The first answer
/// counts, and one that comes later is ignored. No task group: that would wait for the question, too.
///
/// Several may wait for it. They all hear the same: one of them that is cancelled gives the question up for the others, too.
public final class FirstAnswer<Answer: Sendable>: Sendable {
    private struct State {
        var result: Result<Answer, any Error>?
        var waiting: [CheckedContinuation<Answer, any Error>] = []
    }
    private let state = Mutex(State())

    public init() {}

    /// The first end counts. False for a later one, which nobody hears of.
    @discardableResult
    public func end(_ given: Result<Answer, any Error>) -> Bool {
        let (isFirst, waiting) = state.withLock { state -> (Bool, [CheckedContinuation<Answer, any Error>]) in
            guard state.result == nil else { return (false, []) }
            state.result = given
            defer { state.waiting = [] }
            return (true, state.waiting)
        }
        for one in waiting { one.resume(with: given) }
        return isFirst
    }

    private func wait(_ continuation: CheckedContinuation<Answer, any Error>) {
        let given = state.withLock { state in
            if state.result == nil { state.waiting.append(continuation) }
            return state.result
        }
        if let given { continuation.resume(with: given) }
    }

    /// Ends at once when the asking task is cancelled, and cancels the question.
    public func run(_ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task.detached {
            do { self.end(.success(try await question())) } catch { self.end(.failure(error)) }
        }
        defer { task.cancel() }
        return try await answer()
    }

    /// The first end; at once when the asking task is cancelled.
    public func answer() async throws -> Answer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wait($0) }
        } onCancel: { end(.failure(CancellationError())) }
    }

    /// The same, and throws `NoAnswer` after `patience`. Only the question is cancelled then: a task it waits for, which others may wait for as well, goes on.
    public static func answer(within patience: Duration, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try await answer(by: .now + patience, question)
    }
    public static func answer(by end: ContinuousClock.Instant, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let call = FirstAnswer()
        let limit = Task.detached {
            try await Task.sleep(until: end, clock: .continuous)
            call.end(.failure(NoAnswer()))
        }
        defer { limit.cancel() }
        return try await call.run(question)
    }
}

/// Nothing came in time.
public struct NoAnswer: Error { public init() {} }
