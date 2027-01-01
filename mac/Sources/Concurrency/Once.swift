import Synchronization

/// A continuation for callbacks that may come more than once, or from several sides: the first counts.
public final class Once<Value: Sendable>: Sendable {
    private let waiting: Mutex<CheckedContinuation<Value, any Error>?>
    public init(_ waiting: CheckedContinuation<Value, any Error>) { self.waiting = Mutex(waiting) }
    public func resume(with result: Result<Value, any Error>) { waiting.withLock { waiting in defer { waiting = nil }; return waiting }?.resume(with: result) }
}
