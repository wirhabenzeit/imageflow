import Foundation

/// One question to something that may hang or be gone: the document rules, or the disk (`BookSession.save(within:)`). Whoever
/// asks gets an answer or an error in time; an answer that comes later is ignored. No task group: that would wait for the question, too.
final class RulesCall<Answer: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Answer, Error>?
    private var waiting: CheckedContinuation<Answer, Error>?

    /// The first end counts. False for a later one, which nobody hears of.
    @discardableResult
    func end(_ given: Result<Answer, Error>) -> Bool {
        let (isFirst, waiting) = lock.withLock { () -> (Bool, CheckedContinuation<Answer, Error>?) in
            guard result == nil else { return (false, nil) }
            result = given
            defer { self.waiting = nil }
            return (true, self.waiting)
        }
        waiting?.resume(with: given)
        return isFirst
    }

    private func wait(_ continuation: CheckedContinuation<Answer, Error>) {
        let given = lock.withLock {
            if result == nil { waiting = continuation }
            return result
        }
        if let given { continuation.resume(with: given) }
    }

    /// Ends with `rulesSilent` after `patience` seconds, and at once when the asking task is cancelled. `timer` is only given by tests.
    func run(within patience: TimeInterval, timer: BookSaving.Timer = BookSaving.clock, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task.detached {
            do { self.end(.success(try await question())) } catch { self.end(.failure(error)) }
        }
        let limit = Task.detached { [end = timer(patience)] in
            try await end()
            self.end(.failure(BookError.rulesSilent))
        }
        defer {
            limit.cancel()
            task.cancel()
        }
        return try await answer()
    }

    /// The first end; at once when the asking task is cancelled.
    func answer() async throws -> Answer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wait($0) }
        } onCancel: { end(.failure(CancellationError())) }
    }

    static func answer(within patience: TimeInterval, timer: BookSaving.Timer = BookSaving.clock,
                       _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try await RulesCall().run(within: patience, timer: timer, question)
    }
}
