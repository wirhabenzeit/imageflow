import Foundation

/// What the jobs of the book, its checks and its exports, need of those that show it.
extension BookEditing {
    /// Before a job that a user asks for, a check or an export: has everything in the book that is typed for it in any window, and in the windows of its texts, and has its linked files read as they are now. What
    /// is then in the book is what the job is of. Throws what is not saved, did not go in or cannot be read: nothing typed is dropped for it, and no other version of a file written over. One that
    /// nobody asked for does without: it takes the book as it is.
    ///
    /// One at a time. Who is cancelled, also while they wait for their turn, has nothing more entered from then on: what is just going into the book gets there, and the turns of the others are theirs.
    func prepareForJob() async throws {
        let turn = preparing.attempt { [weak self] in
            for _ in 0..<3 {
                guard let self, !hasClosed else { throw CancellationError() }
                try Task.checkCancellation()
                try await settleWindows?()
                try Task.checkCancellation()
                // The pages know of a linked text that was just saved only when the system tells of it.
                let unread = await pictures?.readLinked().first
                try Task.checkCancellation()
                if let unread { throw unread }
                // While one window is settled, and while files are read, the user can go on in another.
                guard running > 0 || observers.contains(where: { $0.participant.hasInput?() == true }) else { return }
            }
            throw SourceFailure(errorDescription: "The book is still being edited. Finish what you are typing, and try again.")
        }
        try await withTaskCancellationHandler { try await turn.value } onCancel: { turn.cancel() }
    }
    /// The same before a check, and waits until what was entered is drawn: a drawing that comes once the check runs would have the same book checked again.
    func prepareForCheck() async throws {
        try await prepareForJob()
        _ = await drawings.shows(queue.current().number)
    }
    /// The template may not reach its sites any more. The pages of a check or an export that runs could go on doing so: both end (docs/decisions/0006). A check that a user asked for is made again.
    public func sitesWithdrawn() {
        exports.sitesWithdrawn()
        checks.sitesWithdrawn()
        pages.endJobs()
    }
}

/// What the user is in the middle of in a window (`BookParticipant.work`).
public struct WindowWork {
    /// Something is open on the page, or is typed or dragged there.
    public var isEditing = false
    /// The window is not open yet, an editor opens or leaves a sheet, or pictures are drawn.
    public var isDrawing = false

    public init(isEditing: Bool = false, isDrawing: Bool = false) { (self.isEditing, self.isDrawing) = (isEditing, isDrawing) }
}

/// How far the files of an import, or of Copy into Book, are on their way into the book.
@MainActor @Observable
public final class CopyProgress {
    /// nil while none are.
    public internal(set) var now: (done: Int, total: Int, stage: BookEditing.CopyStage)?
}
