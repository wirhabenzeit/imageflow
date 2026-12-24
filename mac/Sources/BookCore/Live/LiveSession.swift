import Foundation

/// An open book with its history: the states Undo and Redo go back to, one step for each batch of commands.
///
/// Nothing is written to disk here and nothing put into bytes: `book.projectFile()` gives the file when it is to be
/// saved, which may be after several edits.
public struct LiveSession: Sendable {
    private struct Step { let book: LiveBook, label: String, written: [ParameterAddress], membership: SourceMembership }

    public private(set) var book: LiveBook
    private var past: [Step] = [], future: [Step] = []
    private let historyLimit: Int

    public init(book: LiveBook, historyLimit: Int = 100) { self.book = book; self.historyLimit = historyLimit }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    /// What the next Undo and Redo name the step they are about.
    public var undoLabel: String? { past.last?.label }
    public var redoLabel: String? { future.last?.label }

    /// Carries out one batch: all of it, or none of it when it throws. A batch that changes nothing is no step. `limit` is
    /// the most operations it may have, `originals` what is known of the photos' originals (`LiveBook.applying`).
    @discardableResult
    public mutating func apply(_ operations: JSON, label: String = "Book edit", limit: Int? = LiveBook.agentBatchLimit, random: RandomBytes = .system,
                               originals: [ExactString: PhotoOriginal] = [:], makeID: () -> String = { UUID().uuidString.lowercased() }) throws -> LiveEdit {
        let edit = try book.applying(operations, limit: limit, random: random, originals: originals, makeID: makeID)
        if edit.relocates { book = edit.book } else if !edit.change.isEmpty { push(edit.book, label: label, written: edit.written, changesSources: edit.changesSources) }
        return edit
    }

    /// Takes over a state of the book that no command made (`ProjectSession.record`), as one step; nil when it is the same.
    ///
    /// `changesSources`: the step is an import or takes sources out, so Undo and Redo change what the book lists. Without
    /// it, a source that came with the step stays listed when it is undone. Not `isUndoable`: where a source is was put
    /// right, which is no step and stays whatever is undone.
    @discardableResult
    public mutating func record(_ next: LiveBook, label: String = "Book edit", changesSources: Bool = false, isUndoable: Bool = true) -> LiveChange? {
        let change = LiveChange(from: book, to: next)
        if change.isEmpty { return nil }
        if isUndoable { push(next, label: label, written: [], changesSources: changesSources) } else { book = next }
        return change
    }
    private mutating func push(_ next: LiveBook, label: String, written: [ParameterAddress], changesSources: Bool) {
        let membership = changesSources ? SourceMembership(between: book, and: next) : SourceMembership()
        past.append(Step(book: book, label: label, written: written, membership: membership))
        if past.count > historyLimit { past.removeFirst() }
        future = []
        book = next
    }

    /// Takes the last step back; nil when there is none.
    @discardableResult
    public mutating func undo() throws -> LiveChange? { try step(from: \.past, to: \.future) }
    /// Repeats the last step taken back; nil when there is none.
    @discardableResult
    public mutating func redo() throws -> LiveChange? { try step(from: \.future, to: \.past) }

    private mutating func step(from source: WritableKeyPath<LiveSession, [Step]>, to target: WritableKeyPath<LiveSession, [Step]>) throws -> LiveChange? {
        guard let step = self[keyPath: source].last else { return nil }
        let next = try step.book.restored(over: book, membership: step.membership)
        let change = LiveChange(from: book, to: next, written: step.written)
        self[keyPath: source].removeLast()
        self[keyPath: target].append(Step(book: book, label: step.label, written: step.written, membership: step.membership))
        book = next
        return change
    }
}
