import Foundation
import Synchronization

/// What is shown and what is safe: the session changes the book in memory at once and saves it later.
public struct BookDurability: Equatable, Sendable {
    /// The revision that is shown.
    public let current: BookRevision
    /// The newest revision of which every document is known to be on disk: flushed by this store, or read from there as
    /// another program left it. `current` when nothing is unsaved. nil when no revision of this session is known to be there: another
    /// program changed the book beside unsaved edits or made it unreadable, or the folder is `missing`.
    public let durable: BookRevision?
    /// The revision that a save is writing now, or could not end writing (`BookError.saveInterrupted`). The disk holds `durable`, or
    /// this one, or some of each and the record from which the next save or opening finishes it. On HFS+ a file can be missing for an instant.
    public let writing: BookRevision?
    /// The documents whose present contents are not known to be on disk.
    public let pending: [String]
    /// Whether anything would be lost, or could be, if the process ended now. What the document's "edited" mark shows. Also true
    /// without an edit when the book in memory may be the only good one: its manifests on disk cannot be shown, or the folder is
    /// `missing`. Never for a book that is open read-only.
    public let hasUnsavedEdits: Bool
    /// Why the book cannot be saved at present, whether or not there are edits: the last save failed, the folder is `missing`, or
    /// another program's change has to be decided about (`unresolvedConflict`). nil again once that is over.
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
    /// False: only `save` and `close` save, and the caller must not let go of a session with unsaved edits before.
    public var automatic = true

    public init(pause: TimeInterval = 0.3, longest: TimeInterval = 2, retries: [TimeInterval] = [2, 5, 15, 60]) {
        (self.pause, self.longest, self.retries) = (pause, longest, retries)
    }
    /// How long to wait after so many failures in a row; nil where nothing is tried again.
    func wait(afterFailures failures: Int) -> TimeInterval? { retries.isEmpty ? nil : retries[min(max(failures, 1), retries.count) - 1] }

    /// Nothing is saved until the caller asks.
    public static let onRequest: BookSaving = {
        var saving = BookSaving()
        saving.automatic = false
        return saving
    }()

    /// Tests move the time themselves.
    /// It runs from the call on; what it returns waits for its end.
    var timer: Timer = BookSaving.clock
    typealias Timer = @Sendable (TimeInterval) -> @Sendable () async throws -> Void
    static let clock: Timer = { seconds in
        let end = ContinuousClock.now + .seconds(seconds)
        return { try await Task.sleep(until: end, clock: .continuous) }
    }
    /// While something is unsaved the system may not end or suspend the process without asking (`true`: from now on not; each is followed by a `false`). Called for each book by itself, on any
    /// thread. An app can have its own way, such as a background task of `UIApplication`.
    public var holdsProcess: @Sendable (Bool) -> Void = { holds in
        #if os(macOS)
        if holds { ProcessInfo.processInfo.disableSuddenTermination() } else { ProcessInfo.processInfo.enableSuddenTermination() }
        #else
        BackgroundTime.forSaving.hold(holds)
        #endif
    }
}

/// Keeps an app of iOS running for a while after the user has left it: a save that waits for its pause or for the disk is made then, and not when the user comes back, if the system has not
/// ended the app by then. The system gives some seconds and takes them back when it wants to.
///
/// The activity of `ProcessInfo` and not the background task of `UIApplication`, which an extension does not have and for which this module would need UIKit.
final class BackgroundTime: Sendable {
    /// As `ProcessInfo.performExpiringActivity`: runs the block on a thread of its own with `false`, and the activity lasts until it returns. With `true`, maybe at the same time, when the time is
    /// up, or at once where there is none.
    typealias Perform = @Sendable (_ reason: String, _ block: @escaping @Sendable (_ isExpired: Bool) -> Void) -> Void
    private struct State {
        /// How many hold the process.
        var holders = 0
        /// What the activity that runs waits for.
        var end: DispatchSemaphore?
    }
    private let state = Mutex(State()), perform: Perform

    init(_ perform: @escaping Perform) { self.perform = perform }

    #if !os(macOS)
    static let forSaving = BackgroundTime { ProcessInfo.processInfo.performExpiringActivity(withReason: $0, using: $1) }
    #endif

    func hold(_ holds: Bool) {
        guard holds else {
            let end: DispatchSemaphore? = state.withLock { state in
                state.holders -= 1
                guard state.holders == 0 else { return nil }
                defer { state.end = nil }
                return state.end
            }
            end?.signal()
            return
        }
        let end: DispatchSemaphore? = state.withLock { state in
            state.holders += 1
            guard state.end == nil else { return nil }
            state.end = DispatchSemaphore(value: 0)
            return state.end
        }
        guard let end else { return }
        perform("Saving the book") { [self] isExpired in
            guard isExpired else { return end.wait() }
            // The next one to hold the process asks anew.
            state.withLock { if $0.end === end { $0.end = nil } }
            end.signal()
        }
    }
}

/// What a save has put on disk.
public struct BookSaved: Equatable, Sendable {
    /// The revision that is safe. There may be newer edits.
    public let revision: BookRevision
    /// When the book folder was modified, read while the save still held it: `fileModificationDate` of an `NSDocument`, which else takes the
    /// save for a change by another program.
    public let folderModified: Date?
}

public enum BookCloseResult: Equatable, Sendable {
    /// The book is closed, and everything was saved.
    case closed
    /// The book is closed, but by `abandon`, which dropped edits.
    case abandoned
    /// The edits could not be saved, or not in time (`stillSaving`, `stillEditing`). The book is still open, with its edits, and goes on trying.
    /// The app asks the user: try again, save a copy, decide a conflict, or `abandon`.
    case notSaved(BookError)
}
