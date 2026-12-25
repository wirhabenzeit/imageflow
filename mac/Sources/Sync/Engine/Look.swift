import Foundation

/// What the next sync of a book would do, as far as that can be told without doing it.
public enum SyncLook: Sendable {
    /// It would do nothing.
    case inSync
    case takes, sends
    /// Both sides have changed, and it would join them by itself. With the time at which the latest version of the remote was sent.
    case joins(Date?)
    /// It would begin with something that a look cannot do: put files back that are gone here, or send the end of a merge that was cut off. Only it can tell what comes after that.
    case settlesFirst
    /// It would end with this: a divergence to decide, or something that keeps the book from syncing.
    case ends(SyncOutcome.Result)
}
/// Ends a look where a sync would begin to send, or to change the book.
struct WouldWrite: Error { let look: SyncLook }

extension SyncEngine {
    /// Compares the saved book with the remote (`previewSyncConflicts` of desktop/sync-engine.ts). A divergence that it finds is the one that a sync would find, and can be decided with `resolve` or
    /// `keepBoth` like that.
    ///
    /// Nothing is sent, not even the identity of a new remote, and no version is taken in: one that is only partly in place stays so (`stuck`). What the user has edited and not saved yet is saved, as with any
    /// `savedBook`: a look, like a sync, is about the book on the disk.
    public func look() async throws -> SyncLook {
        try await turns.wait(for: "")
        defer { turns.end("") }
        (stagesAll, bases, joinedTexts) = (false, [:], [:])
        var request = Request.look, outcome = SyncOutcome()
        do {
            guard case .done(let result) = try await step(&request, &outcome) else { throw SyncEngineError.neverAtRest }
            if case .diverged(let divergence) = result { lastDivergence = divergence }
            return .ends(result)
        } catch let found as WouldWrite { return found.look }
    }
}
