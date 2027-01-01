/// Work that is done one after the other, in the order in which it was added. Each piece begins when the one before it has come to its end, whatever became of that.
///
/// Every piece is a task of its own: it is done whether or not anybody waits for it, and who waits and is cancelled takes nothing from it or from those behind it. Cancelling the task that `add`
/// returns cancels that piece alone, which still has its turn and sees for itself what to do then. It runs where whoever added it does.
public struct OneByOne: Sendable {
    /// Ends with the newest piece, and cancels it when it is cancelled itself. It keeps the piece only until that is done, and so nothing of what the piece returned or of how it failed.
    private var last: Task<Void, Never>?

    public init() {}

    @discardableResult
    public mutating func add<Value: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: @escaping () async -> Value) -> Task<Value, Never> {
        let before = last
        let task = Task {
            _ = isolation
            await before?.value
            return await work()
        }
        last = Task { await withTaskCancellationHandler { _ = await task.result } onCancel: { task.cancel() } }
        return task
    }

    /// For work that can fail. The next piece is done all the same.
    @discardableResult
    public mutating func attempt<Value: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: @escaping () async throws -> Value) -> Task<Value, any Error> {
        let before = last
        let task = Task {
            _ = isolation
            await before?.value
            return try await work()
        }
        last = Task { await withTaskCancellationHandler { _ = await task.result } onCancel: { task.cancel() } }
        return task
    }

    /// Returns when all that was added so far is done.
    public func ended() async { await last?.value }
    /// Cancels the newest piece alone, as the task that `add` returned would.
    public func cancelNewest() { last?.cancel() }
}
