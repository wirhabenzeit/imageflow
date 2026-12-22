import Foundation

/// An open book with its history: the states Undo and Redo go back to, one step for each batch of commands.
///
/// Nothing is written to disk here and nothing put into bytes: `book.projectFile()` gives the file when it is to be
/// saved, which may be after several edits.
public struct LiveSession: Sendable {
    private struct Step { let book: LiveBook, label: String, written: [ParameterAddress] }

    public private(set) var book: LiveBook
    private var past: [Step] = [], future: [Step] = []
    private let historyLimit: Int

    public init(book: LiveBook, historyLimit: Int = 100) { self.book = book; self.historyLimit = historyLimit }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    /// What the next Undo and Redo name the step they are about.
    public var undoLabel: String? { past.last?.label }
    public var redoLabel: String? { future.last?.label }

    /// Carries out one batch: all of it, or none of it when it throws. A batch that changes nothing is no step.
    @discardableResult
    public mutating func apply(_ operations: JSON, label: String = "Book edit", random: RandomBytes = .system, makeID: () -> String = { UUID().uuidString.lowercased() }) throws -> LiveEdit {
        let edit = try book.applying(operations, random: random, makeID: makeID)
        if !edit.change.isEmpty {
            past.append(Step(book: book, label: label, written: edit.written))
            if past.count > historyLimit { past.removeFirst() }
            future = []
            book = edit.book
        }
        return edit
    }

    /// Takes the last step back; nil when there is none.
    @discardableResult
    public mutating func undo() throws -> LiveChange? { try step(from: \.past, to: \.future) }
    /// Repeats the last step taken back; nil when there is none.
    @discardableResult
    public mutating func redo() throws -> LiveChange? { try step(from: \.future, to: \.past) }

    private mutating func step(from source: WritableKeyPath<LiveSession, [Step]>, to target: WritableKeyPath<LiveSession, [Step]>) throws -> LiveChange? {
        guard let step = self[keyPath: source].last else { return nil }
        let next = try step.book.restored(over: book)
        let change = LiveChange(from: book, to: next, written: step.written)
        self[keyPath: source].removeLast()
        self[keyPath: target].append(Step(book: book, label: step.label, written: step.written))
        book = next
        return change
    }
}
