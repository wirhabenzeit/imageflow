import Foundation

/// What a batch of commands did.
public struct LiveEdit: Sendable {
    /// The book afterwards; the one before is as it was.
    public let book: LiveBook
    public let change: LiveChange
    /// One message for each operation that changed something, as `apply_book_changes` answers.
    public let messages: [String]
    /// What operations asked for that the book had already, such as assigning a photo to the box that holds it.
    public let unchanged: [String]
    /// The spreads the operations were about, in book order; all of them for a parameter of the whole document. One that
    /// was removed stands where it was.
    public let affectedSpreads: [ExactString]
    public let affectsCover: Bool
    /// The texts have to be laid out again.
    public let reflow: Bool
    /// The other spreads whose page numbers changed: "3 spreads, now pages 12–17".
    public let renumbered: String?
    /// The spreads the operations made, in the order they were made, which the editor selects. One that a later operation
    /// of the batch removed is not among them.
    public let created: [ExactString]
    /// The IDs of new spreads by the names the operations gave them (`ref`), in the order of a JavaScript object.
    public let references: Record
    /// Photos, texts or files were added to the book's lists or taken out, which Undo has to take back (`LiveSession.record`).
    public let changesSources: Bool
    /// It only says where sources are now, which is no step of Undo and stays whatever is undone.
    public let relocates: Bool
    let written: [ParameterAddress]
}

extension LiveBook {
    /// The most operations a batch of an agent may have, as the TypeScript schema says.
    public static let agentBatchLimit = 100

    /// Carries out one batch, all of it or, when this throws, nothing. `makeID` names a book that
    /// has no ID yet, which its first change gives it.
    ///
    /// The schema that agents see refuses a batch of more than `agentBatchLimit` operations. The editor's own edits have no such
    /// limit, since they are one operation for each selected spread or placed photo: they pass nil for `limit`.
    ///
    /// `originals` is what the caller knows of the originals of the photos the batch names, by photo ID.
    ///
    /// `goesOn` is asked before each operation and before the result is put together: what it throws ends the batch, of which nothing is left.
    ///
    /// Throws a `CommandError`, or a `DocumentError` if the book would no longer be valid.
    public func applying(_ operations: [Record], limit: Int? = agentBatchLimit, random: RandomBytes = .system, originals: [ExactString: PhotoOriginal] = [:],
                         makeID: () -> String = { UUID().uuidString.lowercased() }, goesOn: () throws -> Void = {}) throws -> LiveEdit {
        try applying(JSON.list(operations.map { Self.written(.record($0)) }), limit: limit, random: random, originals: originals, makeID: makeID, goesOn: goesOn)
    }
    /// The value as it would be read from its own text, which has no number that is not finite and no -0.
    private static func written(_ value: Value) -> JSON {
        switch value {
        case .number(let number): return number.isFinite ? .number(number == 0 ? 0 : number) : .null
        case .list(let items): return .list(items.map(written))
        case .record(let record): return .record(record.fields.map { ($0.key, written($0.value)) })
        case .null, .bool, .text: return value.json
        }
    }
    func applying(_ operations: JSON, limit: Int? = agentBatchLimit, random: RandomBytes = .system, originals: [ExactString: PhotoOriginal] = [:],
                         makeID: () -> String = { UUID().uuidString.lowercased() }, goesOn: () throws -> Void = {}) throws -> LiveEdit {
        try applying(readOperations(operations, limit: limit), random: random, originals: originals, makeID: makeID, goesOn: goesOn)
    }
    func applying(_ commands: [any BookCommand], random: RandomBytes, originals: [ExactString: PhotoOriginal] = [:], makeID: () -> String, goesOn: () throws -> Void = {}) throws -> LiveEdit {
        var run = CommandRun(self, random: random, originals: originals)
        let relocates = commands.contains { $0 is RelocateSources }
        if relocates && !commands.allSatisfy({ $0 is RelocateSources }) { throw CommandError(invalid: "relocate_sources is no step of Undo and cannot be in a batch with other operations.") }
        for (index, command) in commands.enumerated() {
            try goesOn()
            do { try command.run(in: &run) } catch var error as CommandError {
                error.operationIndex = index
                throw error
            }
        }
        try goesOn()
        return try run.finished(relocates: relocates, makeID: makeID)
    }
}
