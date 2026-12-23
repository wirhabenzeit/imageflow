import Foundation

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

final class UpdateReport: @unchecked Sendable {
    /// So many changes are kept for a listener that is behind; beyond that it only learns that it missed some.
    static let mostSteps = 20
    private struct Listener {
        var steps: [BookUpdate.Step]?
        var isBehind = true
        var waiting: (call: UUID, answer: CheckedContinuation<BookUpdate?, Never>)?
    }
    private let lock = NSLock()
    private var listeners: [UUID: Listener] = [:]
    private var latest: (number: Int, snapshot: BookSnapshot, history: BookHistoryState)
    private var ended = false

    init(_ snapshot: BookSnapshot, _ history: BookHistoryState) { latest = (1, snapshot, history) }

    var number: Int { lock.withLock { latest.number } }
    var waiting: Int { lock.withLock { listeners.values.filter { $0.waiting != nil }.count } }

    func join(_ id: UUID) { lock.withLock { listeners[id] = Listener(isBehind: !ended) } }
    func leave(_ id: UUID) { lock.withLock { listeners[id] = nil } }

    func wait(_ id: UUID, _ call: UUID, _ answer: CheckedContinuation<BookUpdate?, Never>) {
        lock.withLock {
            listeners[id]?.waiting?.answer.resume(returning: nil)
            listeners[id]?.waiting = nil
            // Whoever is cancelled later comes to `giveUp` after this.
            guard !Task.isCancelled, let listener = listeners[id] else { return answer.resume(returning: nil) }
            if listener.isBehind { return answer.resume(returning: take(id)) }
            if ended { return answer.resume(returning: nil) }
            listeners[id]?.waiting = (call, answer)
        }
    }
    func giveUp(_ id: UUID, _ call: UUID) {
        lock.withLock {
            guard let waiting = listeners[id]?.waiting, waiting.call == call else { return }
            listeners[id]?.waiting = nil
            waiting.answer.resume(returning: nil)
        }
    }
    private func take(_ id: UUID) -> BookUpdate {
        let steps = listeners[id]?.steps
        listeners[id]?.steps = []
        listeners[id]?.isBehind = false
        return BookUpdate(number: latest.number, snapshot: latest.snapshot, history: latest.history, steps: steps)
    }

    /// `step` is nil when only the history changed.
    func tell(_ snapshot: BookSnapshot, _ history: BookHistoryState, _ step: BookUpdate.Step?) {
        lock.withLock {
            latest = (latest.number + 1, snapshot, history)
            for id in Array(listeners.keys) {
                if let step {
                    listeners[id]?.steps?.append(step)
                    if listeners[id]?.steps?.count ?? 0 > Self.mostSteps { listeners[id]?.steps = nil }
                }
                listeners[id]?.isBehind = true
                guard let waiting = listeners[id]?.waiting else { continue }
                listeners[id]?.waiting = nil
                waiting.answer.resume(returning: take(id))
            }
        }
    }
    /// The same state at another place, which is no change of the book.
    func moved(_ snapshot: BookSnapshot) { lock.withLock { latest.snapshot = snapshot } }

    func end() {
        lock.withLock {
            ended = true
            for id in Array(listeners.keys) {
                listeners[id]?.waiting?.answer.resume(returning: nil)
                listeners[id]?.waiting = nil
            }
        }
    }
}
