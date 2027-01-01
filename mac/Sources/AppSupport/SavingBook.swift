import Foundation

/// ⌘S: what the document answers AppKit when it is asked to save.
@MainActor
public enum SavingBook {
    /// nil once everything is saved, what was being typed too. `settle` has the book take that; when it could not, the user has been told, and the answer is
    /// that the save was cancelled, about which AppKit says nothing more. Nothing is saved then: a caller must not take the book for saved.
    public static func save(settle: () async -> Bool, save: () async throws -> Void) async -> Error? {
        guard await settle() else { return CocoaError(.userCancelled) }
        do { try await save() } catch { return error }
        return nil
    }
    /// Whether the user has yet to be told of this answer.
    public static func isNews(_ error: Error) -> Bool { (error as? CocoaError)?.code != .userCancelled }
}
