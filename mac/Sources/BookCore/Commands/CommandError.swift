import Foundation

/// Why a batch of commands was refused; the book is then as it was. Codes and messages are those of the TypeScript rules
/// (`ProjectCommandError`), which agents and the editor show.
public struct CommandError: Error, Equatable, LocalizedError {
    public let code: String
    public let message: String
    /// The operation of the batch it is about, from 0; nil when it is about the batch.
    public internal(set) var operationIndex: Int?

    /// Public for whoever stands before the core and refuses in its words.
    public init(_ code: String, _ message: String, operationIndex: Int? = nil) { self.code = code; self.message = message; self.operationIndex = operationIndex }
    /// An operation without the form its schema asks for.
    init(invalid message: String, operationIndex: Int? = nil) { self.init("INVALID_OPERATION", message, operationIndex: operationIndex) }
    public var errorDescription: String? { message }
}
