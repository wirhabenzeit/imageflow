import Foundation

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

    /// Nothing is saved until the caller asks.
    public static let onRequest: BookSaving = {
        var saving = BookSaving()
        saving.automatic = false
        return saving
    }()

    /// Tests move the time themselves, and look for changes from outside only when they say so.
    /// It runs from the call on; what it returns waits for its end.
    var timer: Timer = BookSaving.clock
    var watches = true
    /// The same for the time that a call of the rules may take.
    var rulesTimer: Timer = BookSaving.clock
    typealias Timer = @Sendable (TimeInterval) -> @Sendable () async throws -> Void
    static let clock: Timer = { seconds in
        let end = ContinuousClock.now + .seconds(seconds)
        return { try await Task.sleep(until: end, clock: .continuous) }
    }
    /// While something is unsaved the system may not end the process without asking (`true`: from now on not; each is followed by a `false`).
    var holdsProcess: @Sendable (Bool) -> Void = { holds in
        #if os(macOS)
        if holds { ProcessInfo.processInfo.disableSuddenTermination() } else { ProcessInfo.processInfo.enableSuddenTermination() }
        #endif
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

/// Lets one at a time through for each name, in the order they came. An actor alone does not give that: it lets others in at every `await`.
///
/// Whoever got a turn ends it with `end`. Both ways to wait run on the caller's actor, so that a turn that is free is taken without
/// letting anybody else in, and those of one actor are in the order in which they asked.
public final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    /// The names that are taken, with who waits for each. They are told whether they have the turn, or gave up.
    private var waiting: [String: [(id: UUID, told: CheckedContinuation<Bool, Never>)]] = [:]

    public init() {}

    /// Who is cancelled gives up at once, with a `CancellationError`, and has no turn to end. The others keep their places.
    public func wait(for name: String = "", isolation: isolated (any Actor)? = #isolation) async throws {
        let id = UUID()
        let hasTurn = await withTaskCancellationHandler {
            await turn(name, id, givesUp: true, isolation: isolation)
        } onCancel: {
            let told: CheckedContinuation<Bool, Never>? = lock.withLock {
                guard let at = waiting[name]?.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting[name]?.remove(at: at).told
            }
            told?.resume(returning: false)
        }
        guard hasTurn else { throw CancellationError() }
    }

    /// Waits also when the task is cancelled: for what has to be done all the same, such as a save.
    public func enter(_ name: String = "", isolation: isolated (any Actor)? = #isolation) async {
        _ = await turn(name, UUID(), givesUp: false, isolation: isolation)
    }

    private func turn(_ name: String, _ id: UUID, givesUp: Bool, isolation: isolated (any Actor)?) async -> Bool {
        await withCheckedContinuation { told in
            let answer: Bool? = lock.withLock {
                // Looked at with the lock: one cancelled later finds itself among those who wait.
                if givesUp && Task.isCancelled { return false }
                guard waiting[name] != nil else { waiting[name] = []; return true }
                waiting[name]?.append((id, told))
                return nil
            }
            if let answer { told.resume(returning: answer) }
        }
    }

    /// Gives the turn to the next.
    public func end(_ name: String = "") {
        let next: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard waiting[name]?.isEmpty == false else { waiting[name] = nil; return nil }
            return waiting[name]?.removeFirst().told
        }
        next?.resume(returning: true)
    }

    /// How many wait.
    func count(for name: String = "") -> Int { lock.withLock { waiting[name]?.count ?? 0 } }
}
