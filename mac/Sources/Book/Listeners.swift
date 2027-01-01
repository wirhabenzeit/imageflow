import Foundation
import Synchronization

/// Tells any number of listeners the same things in the same order. Each begins with `greeting`, how things stand when it comes.
/// One that does not listen misses the oldest of more than `most`, never the last.
final class Listeners<Value: Sendable>: Sendable {
    private struct State {
        var listeners: [UUID: AsyncStream<Value>.Continuation] = [:]
        var greeting: [Value]
        /// What was said before anybody listened and must be heard once.
        var unheard: [Value] = []
        var isFirst = true
        var ended = false
    }
    private let state: Mutex<State>

    static var most: Int { 1000 }

    init(_ greeting: [Value] = []) { state = Mutex(State(greeting: greeting)) }

    func stream() -> AsyncStream<Value> {
        let (stream, listener) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(Self.most))
        let id = UUID()
        // Later, not here: a task that is being cancelled holds a lock of its own meanwhile, for which `tell` may wait with ours.
        listener.onTermination = { [weak self] _ in DispatchQueue.global().async { [weak self] in self?.leave(id) } }
        let isOver = state.withLock { state -> Bool in
            for value in state.greeting + state.unheard { listener.yield(value) }
            (state.isFirst, state.unheard) = (false, [])
            if !state.ended { state.listeners[id] = listener }
            return state.ended
        }
        if isOver { listener.finish() }
        return stream
    }

    private func leave(_ id: UUID) { state.withLock { $0.listeners[id] = nil } }

    /// `greeting`: what a listener that comes after this begins with, from what it was. `keeps`: whether the first listener is to hear this
    /// even if there is none yet.
    func tell(_ value: Value, keeps: Bool = false, greeting change: ([Value]) -> [Value] = { $0 }) {
        state.withLock { state in
            guard !state.ended else { return }
            if keeps && state.isFirst { state.unheard = state.unheard.suffix(Self.most - 1) + [value] }
            state.greeting = change(state.greeting)
            for listener in state.listeners.values { listener.yield(value) }
        }
    }

    func greet(_ values: [Value]) { state.withLock { $0.greeting = values } }

    func end() {
        // A listener that ends calls `leave`.
        let all = state.withLock { state -> [AsyncStream<Value>.Continuation] in
            state.ended = true
            defer { state.listeners = [:] }
            return Array(state.listeners.values)
        }
        for listener in all { listener.finish() }
    }
}

/// The queues in front of a session (`BookSession.waitBeforeClosing`).
final class EditQueues: Sendable {
    private let waits = Mutex<[@Sendable () async -> Void]>([])
    var all: [@Sendable () async -> Void] { waits.withLock { $0 } }
    func add(_ wait: @escaping @Sendable () async -> Void) { waits.withLock { $0.append(wait) } }
    private let asks = Mutex<[@Sendable () -> Bool]>([])
    var isBusy: Bool { asks.withLock { $0 }.contains { $0() } }
    func add(isBusy ask: @escaping @Sendable () -> Bool) { asks.withLock { $0.append(ask) } }
}
