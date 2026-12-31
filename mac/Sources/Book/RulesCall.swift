import Foundation

/// One question that whoever asks may give up: to the document rules, when the caller is cancelled or the book closes, or to the disk, which may hang (`BookSession.save(within:)`). An answer that comes
/// later is ignored. No task group: that would wait for the question, too.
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

    /// Ends at once when the asking task is cancelled, and cancels the question.
    func run(_ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task.detached {
            do { self.end(.success(try await question())) } catch { self.end(.failure(error)) }
        }
        defer { task.cancel() }
        return try await answer()
    }

    /// The first end; at once when the asking task is cancelled.
    func answer() async throws -> Answer {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wait($0) }
        } onCancel: { end(.failure(CancellationError())) }
    }

    /// The same, and throws `NoAnswer` after `patience` seconds.
    static func answer(within patience: TimeInterval, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let call = RulesCall()
        let limit = Task.detached {
            try await Task.sleep(for: .seconds(patience))
            call.end(.failure(NoAnswer()))
        }
        defer { limit.cancel() }
        return try await call.run(question)
    }
}

/// Nothing came in time.
struct NoAnswer: Error {}
