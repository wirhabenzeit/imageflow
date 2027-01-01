import Foundation
import Synchronization

/// How an open book stands, for whoever keeps up with it (`BookSession.updates`): the latest state, and what led to it since the one
/// heard before.
public struct BookUpdate: Sendable {
    /// One change of the book, whoever made it: an edit, Undo, another program, a decided conflict.
    public struct Step: Sendable {
        public let before: BookSnapshot
        public let after: BookSnapshot
        /// The files that are others, also those the session does not hold (`BookSnapshot.resources`).
        public let paths: [String]
    }
    /// Grows with every change of the book and of what Undo offers, in the order in which the session made them. Of two states of one
    /// session the one with the higher number is the later one. It starts anew when the book is opened again.
    public let number: Int
    public let snapshot: BookSnapshot
    public let history: BookHistoryState
    /// Empty when only the history changed. nil when that is not known: for the first update a listener gets, and when it missed too many.
    public let steps: [Step]?
}

/// One listener. It is told of the latest state only, so it can be as slow as it likes: what it missed is in `BookUpdate.steps`.
public final class BookUpdates: AsyncSequence, AsyncIteratorProtocol, Sendable {
    public typealias Element = BookUpdate
    private let report: UpdateReport
    private let id = UUID()

    init(_ report: UpdateReport) {
        self.report = report
        report.join(id)
    }
    deinit { report.leave(id) }

    /// Waits for an update the listener has not had; the first is there at once. nil when the book is closed, and when the waiting task is
    /// cancelled: that takes nothing from the listener, which can go on with another task. One call at a time: another one ends the first with nil.
    public func next() async -> BookUpdate? {
        let call = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { report.wait(id, call, $0) }
        } onCancel: { report.giveUp(id, call) }
    }
    public func makeAsyncIterator() -> BookUpdates { self }
}

final class UpdateReport: Sendable {
    /// So many changes are kept for a listener that is behind; beyond that it only learns that it missed some.
    static let mostSteps = 20
    private struct Listener {
        var steps: [BookUpdate.Step]?
        var isBehind = true
        var waiting: (call: UUID, answer: CheckedContinuation<BookUpdate?, Never>)?
    }
    private typealias Answer = (to: CheckedContinuation<BookUpdate?, Never>, update: BookUpdate?)
    private struct State {
        var listeners: [UUID: Listener] = [:]
        var latest: (number: Int, snapshot: BookSnapshot, history: BookHistoryState)
        var ended = false

        /// Sends the listener that waits away with nil.
        mutating func end(_ id: UUID) -> [Answer] {
            guard let waiting = listeners[id]?.waiting else { return [] }
            listeners[id]?.waiting = nil
            return [(waiting.answer, nil)]
        }
        mutating func take(_ id: UUID) -> BookUpdate {
            let steps = listeners[id]?.steps
            listeners[id]?.steps = []
            listeners[id]?.isBehind = false
            return BookUpdate(number: latest.number, snapshot: latest.snapshot, history: latest.history, steps: steps)
        }
    }
    private let state: Mutex<State>

    init(_ snapshot: BookSnapshot, _ history: BookHistoryState) { state = Mutex(State(latest: (1, snapshot, history))) }

    var number: Int { state.withLock { $0.latest.number } }
    var waiting: Int { state.withLock { $0.listeners.values.filter { $0.waiting != nil }.count } }

    func join(_ id: UUID) { state.withLock { $0.listeners[id] = Listener(isBehind: !$0.ended) } }
    func leave(_ id: UUID) { state.withLock { $0.listeners[id] = nil } }

    /// Nobody is answered while the state is locked: a task that is being cancelled holds a lock of its own while `giveUp` waits for this one, and an answer
    /// to that task waits for the task's.
    private func answering(_ body: (inout State) -> [Answer]) {
        for answer in state.withLock({ body(&$0) }) { answer.to.resume(returning: answer.update) }
    }

    func wait(_ id: UUID, _ call: UUID, _ answer: CheckedContinuation<BookUpdate?, Never>) {
        answering { state in
            var answers = state.end(id)
            // Whoever is cancelled later comes to `giveUp` after this.
            if Task.isCancelled || state.listeners[id] == nil { answers.append((answer, nil)) } else if state.listeners[id]?.isBehind == true { answers.append((answer, state.take(id))) } else if state.ended {
                answers.append((answer, nil))
            } else { state.listeners[id]?.waiting = (call, answer) }
            return answers
        }
    }
    func giveUp(_ id: UUID, _ call: UUID) { answering { $0.listeners[id]?.waiting?.call == call ? $0.end(id) : [] } }

    /// `step` is nil when only the history changed.
    func tell(_ snapshot: BookSnapshot, _ history: BookHistoryState, _ step: BookUpdate.Step?) {
        answering { state in
            state.latest = (state.latest.number + 1, snapshot, history)
            var answers: [Answer] = []
            for id in Array(state.listeners.keys) {
                if let step {
                    state.listeners[id]?.steps?.append(step)
                    if state.listeners[id]?.steps?.count ?? 0 > Self.mostSteps { state.listeners[id]?.steps = nil }
                }
                state.listeners[id]?.isBehind = true
                guard let waiting = state.listeners[id]?.waiting else { continue }
                state.listeners[id]?.waiting = nil
                answers.append((waiting.answer, state.take(id)))
            }
            return answers
        }
    }
    /// The same state at another place, which is no change of the book.
    func moved(_ snapshot: BookSnapshot) { state.withLock { $0.latest.snapshot = snapshot } }

    func end() {
        answering { state in
            state.ended = true
            return Array(state.listeners.keys).flatMap { state.end($0) }
        }
    }
}
