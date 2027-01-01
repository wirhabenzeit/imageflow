/// Work that is done one after the other, in the order in which it was added. Each piece begins when the one before it has come to its end, whatever became of that.
///
/// Every piece is a task of its own: it is done whether or not anybody waits for it, and who waits and is cancelled takes nothing from it or from those behind it. Cancelling the task that `add`
/// returns cancels that piece alone, which still has its turn and sees for itself what to do then. It runs where whoever added it does.
public struct OneByOne: Sendable {
    /// Ends with the newest piece. It does not keep what that returned.
    private var last: Task<Void, Never>?
    private var cancelLast: (@Sendable () -> Void)?

    public init() {}

    @discardableResult
    public mutating func add<Value: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: @escaping () async -> Value) -> Task<Value, Never> {
        let before = last
        let task = Task {
            _ = isolation
            await before?.value
            return await work()
        }
        (last, cancelLast) = (Task { _ = await task.value }, { task.cancel() })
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
        (last, cancelLast) = (Task { _ = await task.result }, { task.cancel() })
        return task
    }

    /// Returns when all that was added so far is done.
    public func ended() async { await last?.value }
    /// Cancels the newest piece alone, as the task that `add` returned would.
    public func cancelNewest() { cancelLast?() }
}
