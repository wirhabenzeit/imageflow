import Foundation

/// Tells any number of listeners the same things in the same order. Each begins with `greeting`, how things stand when it comes.
/// One that does not listen misses the oldest of more than `most`, never the last.
final class Listeners<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: AsyncStream<Value>.Continuation] = [:]
    private var greeting: [Value]
    /// What was said before anybody listened and must be heard once.
    private var unheard: [Value] = []
    private var isFirst = true
    private var ended = false

    static var most: Int { 1000 }

    init(_ greeting: [Value] = []) { self.greeting = greeting }

    func stream() -> AsyncStream<Value> {
        let (stream, listener) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(Self.most))
        let id = UUID()
        // Later, not here: a task that is being cancelled holds a lock of its own meanwhile, for which `tell` may wait with ours.
        listener.onTermination = { [weak self] _ in DispatchQueue.global().async { [weak self] in self?.leave(id) } }
        let isOver = lock.withLock { () -> Bool in
            for value in greeting + unheard { listener.yield(value) }
            (isFirst, unheard) = (false, [])
            if !ended { listeners[id] = listener }
            return ended
        }
        if isOver { listener.finish() }
        return stream
    }

    private func leave(_ id: UUID) { lock.withLock { listeners[id] = nil } }

    /// `greeting`: what a listener that comes after this begins with, from what it was. `keeps`: whether the first listener is to hear this
    /// even if there is none yet.
    func tell(_ value: Value, keeps: Bool = false, greeting change: ([Value]) -> [Value] = { $0 }) {
        lock.withLock {
            guard !ended else { return }
            if keeps && isFirst { unheard = unheard.suffix(Self.most - 1) + [value] }
            greeting = change(greeting)
            for listener in listeners.values { listener.yield(value) }
        }
    }

    func greet(_ values: [Value]) { lock.withLock { greeting = values } }

    func end() {
        // A listener that ends calls `leave`.
        let all = lock.withLock { () -> [AsyncStream<Value>.Continuation] in
            ended = true
            defer { listeners = [:] }
            return Array(listeners.values)
        }
        for listener in all { listener.finish() }
    }
}

/// The queues in front of a session (`BookSession.waitBeforeClosing`).
final class EditQueues: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [@Sendable () async -> Void] = []
    var all: [@Sendable () async -> Void] { lock.withLock { waits } }
    func add(_ wait: @escaping @Sendable () async -> Void) { lock.withLock { waits.append(wait) } }
    private var asks: [@Sendable () -> Bool] = []
    var isBusy: Bool { lock.withLock { asks }.contains { $0() } }
    func add(isBusy ask: @escaping @Sendable () -> Bool) { lock.withLock { asks.append(ask) } }
}
