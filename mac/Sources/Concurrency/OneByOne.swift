import Synchronization

/// Work that is done one after the other, in the order in which it was added. Each piece begins when the one before it has come to its end, whatever became of that.
///
/// Every piece is a task of its own: it is done whether or not anybody waits for it, and who waits and is cancelled takes nothing from it or from those behind it. Cancelling the task that `add`
/// returns cancels that piece alone, which still has its turn and sees for itself what to do then. It runs where whoever added it does.
public struct OneByOne: Sendable {
    private let newest = Newest()

    public init() {}

    @discardableResult
    public mutating func add<Value: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: @escaping () async -> Value) -> Task<Value, Never> {
        let before = newest.task
        let task = Task {
            _ = isolation
            await before?.value
            return await work()
        }
        newest.take(task)
        return task
    }

    /// For work that can fail. The next piece is done all the same.
    @discardableResult
    public mutating func attempt<Value: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: @escaping () async throws -> Value) -> Task<Value, any Error> {
        let before = newest.task
        let task = Task {
            _ = isolation
            await before?.value
            return try await work()
        }
        newest.take(task)
        return task
    }

    /// Returns when all that was added so far is done.
    public func ended() async { await newest.task?.value }
    /// Cancels the newest piece alone, as the task that `add` returned would.
    public func cancelNewest() { newest.task?.cancel() }
}

/// The newest piece, until it is done. Nothing is kept of what it returned or of how it failed, and nothing at all once no work is left.
private final class Newest: Sendable {
    private let state = Mutex<(number: Int, task: Task<Void, Never>?)>((0, nil))

    /// Ends with the newest piece, and cancels it when it is cancelled itself.
    var task: Task<Void, Never>? { state.withLock { $0.task } }

    func take<Value, Failure>(_ piece: Task<Value, Failure>) {
        state.withLock { state in
            state.number += 1
            let number = state.number
            state.task = Task {
                await withTaskCancellationHandler { _ = await piece.result } onCancel: { piece.cancel() }
                // Not before `take` has set it: it waits for the lock.
                self.forget(number)
            }
        }
    }
    private func forget(_ number: Int) { state.withLock { if $0.number == number { $0.task = nil } } }
}
