import Foundation

/// What is shown and what is safe: the session changes the book in memory at once and saves it later.
public struct BookDurability: Equatable, Sendable {
    /// The revision that is shown.
    public let current: BookRevision
    /// The newest revision of which every document is known to be on disk, flushed. `current` when nothing is unsaved.
    /// nil when no revision of this session is there: another program changed the book beside unsaved edits.
    public let durable: BookRevision?
    /// The revision that a save is writing now, or could not end writing (`BookError.saveInterrupted`). The disk holds `durable`, or
    /// this one, or some of each and the record from which the next save or opening finishes it.
    public let writing: BookRevision?
    /// The documents whose present contents are not known to be on disk.
    public let pending: [String]
    /// Whether anything would be lost if the process ended now. What the document's "edited" mark shows.
    public let hasUnsavedEdits: Bool
    /// Why the unsaved edits cannot be saved at present: the last save failed, the folder is `missing`, or another program's
    /// change has to be decided about (`unresolvedConflict`). nil again once a save succeeds.
    public let problem: BookError?
}

/// When the session saves by itself.
public struct BookSaving: Sendable {
    /// How long the book rests after an edit before it is saved.
    public var pause: TimeInterval
    /// How long an edit waits at most while others follow it.
    public var longest: TimeInterval
    /// How long to wait after a save that failed, by how often it has failed in a row; the last one repeats. Empty: only `save`
    /// tries again.
    public var retries: [TimeInterval]
    /// False: only `save` and `close` save.
    public var automatic = true

    public init(pause: TimeInterval = 0.3, longest: TimeInterval = 2, retries: [TimeInterval] = [2, 5, 15, 60]) {
        (self.pause, self.longest, self.retries) = (pause, longest, retries)
    }

    /// Nothing is saved until the caller asks.
    public static let onRequest: BookSaving = {
        var saving = BookSaving()
        saving.automatic = false
        return saving
    }()

    /// Tests move the time themselves, and look for changes from outside only when they say so.
    /// It runs from the call on; what it returns waits for its end.
    var timer: @Sendable (TimeInterval) -> @Sendable () async throws -> Void = { seconds in
        let end = ContinuousClock.now + .seconds(seconds)
        return { try await Task.sleep(until: end, clock: .continuous) }
    }
    var watches = true
}

public enum BookCloseResult: Equatable, Sendable {
    /// Everything was saved, and the book is closed.
    case closed
    /// The edits could not be saved, or not in time (`stillSaving`). The book is still open, with its edits, and goes on trying.
    /// The app asks the user: try again, save a copy, decide a conflict, or `abandon`.
    case notSaved(BookError)
}

/// First come, first served. An actor alone does not give that: it lets others in at every `await`.
final class Turns {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter(_ session: isolated BookSession) async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
}
