import Foundation

/// What a batch of commands did.
public struct LiveEdit: Sendable {
    /// The book afterwards; the one before is as it was.
    public let book: LiveBook
    public let change: LiveChange
    /// One message for each operation that changed something, as `apply_book_changes` answers.
    public let messages: [String]
    /// The spreads the operations were about, in book order; all of them for a parameter of the whole document.
    public let affectedSpreads: [ExactString]
    public let affectsCover: Bool
    /// The texts have to be laid out again.
    public let reflow: Bool
    /// The other spreads whose page numbers changed: "3 spreads, now pages 12–17".
    public let renumbered: String?
    let written: [ParameterAddress]
}

extension LiveBook {
    /// `applyProjectCommands`: carries out one batch, all of it or, when this throws, nothing. `makeID` names a book that
    /// has no ID yet, which its first change gives it.
    ///
    /// Throws a `CommandError`, or a `DocumentError` if the book would no longer be valid.
    public func applying(_ operations: JSON, random: RandomBytes = .system, makeID: () -> String = { UUID().uuidString.lowercased() }) throws -> LiveEdit {
        let commands = try readOperations(operations)
        var run = CommandRun(self, random: random)
        for (index, command) in commands.enumerated() {
            do { try command.run(in: &run) } catch var error as CommandError {
                error.operationIndex = index
                throw error
            }
        }
        return run.finished(makeID: makeID)
    }
}
