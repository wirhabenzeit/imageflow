import Foundation

/// One question to something that may hang or be gone: the document rules, or the disk (`BookSession.save(within:)`). Whoever
/// asks gets an answer or an error in time; an answer that comes later is ignored.
final class RulesCall<Answer: Sendable>: @unchecked Sendable {
    private let mutex = NSLock()
    private var result: Result<Answer, Error>?
    private var waiting: CheckedContinuation<Answer, Error>?

    /// The first end counts. False for a later one, which nobody hears of.
    @discardableResult
    func end(_ given: Result<Answer, Error>) -> Bool {
        mutex.lock()
        guard result == nil else {
            mutex.unlock()
            return false
        }
        result = given
        let waiting = self.waiting
        self.waiting = nil
        mutex.unlock()
        waiting?.resume(with: given)
        return true
    }

    private func wait(_ continuation: CheckedContinuation<Answer, Error>) {
        mutex.lock()
        if result == nil { waiting = continuation }
        let given = result
        mutex.unlock()
        if let given { continuation.resume(with: given) }
    }

    /// Ends with `rulesSilent` after `patience` seconds, and at once when the asking task is cancelled.
    func run(within patience: TimeInterval, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task.detached {
            do { self.end(.success(try await question())) } catch { self.end(.failure(error)) }
        }
        let limit = DispatchWorkItem { self.end(.failure(BookError.rulesSilent)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience, execute: limit)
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

    static func answer(within patience: TimeInterval, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        try await RulesCall().run(within: patience, question)
    }
}
