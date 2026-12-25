import Foundation

/// What the next sync of a book would do, as far as that can be told without changing anything.
public enum SyncLook: Sendable {
    /// It would do nothing.
    case inSync
    case takes, sends
    /// Both sides have changed, and it would join them by itself. With the time at which the latest version of the remote was sent.
    case joins(Date?)
    /// It would end with this: a divergence to decide, or something that keeps the book from syncing.
    case ends(SyncOutcome.Result)
}
/// Ends a look where a sync would begin to write.
struct WouldWrite: Error { let look: SyncLook }

extension SyncEngine {
    /// Compares the saved book with the remote (`previewSyncConflicts` of desktop/sync-engine.ts). Nothing is changed or sent. A divergence that it finds can be decided with `resolve` or `keepBoth`
    /// like that of a sync.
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
