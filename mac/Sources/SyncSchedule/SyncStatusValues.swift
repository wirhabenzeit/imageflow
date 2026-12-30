import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowSync

/// An open book, for the scheduler.
public struct OpenBookID: Hashable, Sendable {
    let id = UUID()
}

/// How a book stands with the remote.
public enum BookSyncState: Sendable {
    public enum Off: Equatable, Sendable {
        case neverStarted, stopped
        /// It synced with another remote than the one there is now: other storage, or that of another account.
        case otherRemote
        /// It synced under another account while the app was running.
        case otherAccount
    }
    /// No sync, for the reason the app gave.
    case unavailable(reason: String)
    /// It does not sync on this Mac. `SyncScheduler.turnOn` begins.
    case off(Off)
    /// Nothing is known yet: its first sync since it was opened has not ended.
    case notYetKnown
    /// As of `BookSyncStatus.lastSynced`. `hasEdits` says whether something waits.
    case inSync
    /// Nothing is sent or fetched until the network is back.
    case waitingForNetwork
    /// The user has to sign in to the storage's account.
    case signInNeeded
    /// The book itself does not fit. Originals that do not are in `BookSyncStatus.originalsHaveNoRoom`.
    case storageFull
    /// A newer ImageFlow syncs it. Nothing more happens until the user has updated, or asks.
    case needsUpdate
    /// The app has to settle first which book this is (`BookSession.answer`), and then calls `questionAnswered`.
    case question(BookQuestion)
    /// Another Mac has converted the book, and this one has edits that no other has. The user is asked (`BookToConvert`), and a sync goes on once they have said that it may be converted here, too.
    case convertedElsewhere
    /// `SyncScheduler.resolve` or `keepBoth` goes on.
    case diverged(SyncDivergence)
    /// On another Mac, from sync. The book here stays. nil when it is not known when.
    case deleted(at: Date?)
    /// A version of another Mac waits until the user has finished what is open in the book. Edits made here are sent after it.
    case waitingForUser
    /// The remote lacks a version this Mac knows of: the files of another Mac are still arriving, or it was put back from a backup.
    case remoteBehind
    /// A synced version is only partly in place, and why.
    case stuck(BookError, repairs: [SyncRepair])
    case templateMissing
    /// Tried again by itself, at `BookSyncStatus.retriesAt`.
    case failed(String)

    /// Whether nothing goes on without the user.
    public var needsUser: Bool {
        switch self {
        case .signInNeeded, .storageFull, .needsUpdate, .question, .convertedElsewhere, .diverged, .deleted, .stuck, .templateMissing: return true
        case .off(let why): return why == .otherRemote || why == .otherAccount
        case .unavailable, .notYetKnown, .inSync, .waitingForNetwork, .waitingForUser, .remoteBehind, .failed: return false
        }
    }

    public init(_ error: any Error) {
        switch error {
        case let error as SyncStoreError:
            switch error.kind {
            case .offline: self = .waitingForNetwork
            case .signIn: self = .signInNeeded
            case .accountChanged: self = .off(.otherAccount)
            case .full: self = .storageFull
            default: self = .failed(error.message)
            }
        case SyncRemoteError.newerFormat, SyncFormatError.newer: self = .needsUpdate
        case SyncRemoteError.bookDeleted: self = .deleted(at: nil)
        case SyncEngineError.heldBack: self = .waitingForUser
        case SyncEngineError.templateMissing: self = .templateMissing
        default: self = .failed(error.localizedDescription)
        }
    }
    public init(_ result: SyncOutcome.Result) {
        switch result {
        case .inSync: self = .inSync
        case .diverged(let divergence): self = .diverged(divergence)
        case .deleted(let at): self = .deleted(at: SyncTime.date(at))
        case .remoteBehind: self = .remoteBehind
        case .convertedElsewhere: self = .convertedElsewhere
        case .question(let question): self = .question(question)
        case .stuck(let cause): self = .stuck(cause, repairs: SyncRepair.after(BookError.syncStuck(cause)))
        case .off(.neverStarted): self = .off(.neverStarted)
        case .off(.stopped): self = .off(.stopped)
        case .off(.otherRemote): self = .off(.otherRemote)
        }
    }
}

/// All there is to show of the sync of one book.
public struct BookSyncStatus: Sendable {
    public internal(set) var state: BookSyncState
    /// Beside `state`, which stays what it was until the sync has ended. A sync waits while the user is in the middle of an edit.
    public internal(set) var isSyncing = false
    /// When the remote and this Mac last had the same book, since it was opened.
    public internal(set) var lastSynced: Date?
    /// When a sync last read the remote, and when one last took in a version of another Mac and sent one of this.
    public internal(set) var lastLooked: Date?, lastTook: Date?, lastSent: Date?
    /// Something was saved since the last sync began.
    public internal(set) var hasEdits = false
    /// How many syncs of the book have ended since it was opened: a state that one has found anew is told from one that is only still there.
    public internal(set) var syncs = 0
    /// When what failed is tried again.
    public internal(set) var retriesAt: Date?

    /// While originals go up, and while the user fetches some.
    public internal(set) var sending: SyncProgress?, fetching: SyncProgress?
    /// Originals this Mac has and the remote does not, and previews this Mac could not get, as the last sync left them, and why.
    public internal(set) var originalsLeft = 0, previewsLeft = 0, leftBecause: String?
    /// They wait until the user asks for a sync, or opens the book again.
    public internal(set) var originalsHaveNoRoom = false

    /// Versions that were kept beside the book since it was opened, and of the originals they lack, the photos.
    public internal(set) var conflictCopies: [URL] = [], missingInCopies: [URL: [String]] = [:]
    /// The divergence that was decided last by a request that failed only once the book had taken that in. It is not to be decided again.
    public internal(set) var decided: SyncDivergence.ID?
    /// A pull that was given up when the book was opened. The app tells the user once, and calls `noticeWasShown`.
    public internal(set) var notice: SyncRecord.Abandoned?

    init(_ state: BookSyncState) { self.state = state }

    /// What a sync says that has ended.
    mutating func take(_ outcome: SyncOutcome, at date: Date) {
        state = BookSyncState(outcome.result)
        if case .inSync = outcome.result { lastSynced = date }
        switch outcome.result {
        case .off, .question: break
        default: lastLooked = date
        }
        if !outcome.pulled.isEmpty { lastTook = date }
        if !outcome.pushed.isEmpty { lastSent = date }
        previewsLeft = outcome.previewsLeft
        take(copies: outcome.conflictCopies)
        missingInCopies.merge(outcome.missingInCopies) { $1 }
        syncs += 1
        if previewsLeft > 0 { leftBecause = outcome.leftBecause }
    }
    mutating func take(copies: [URL]) { for copy in copies where !conflictCopies.contains(copy) { conflictCopies.append(copy) } }
    mutating func takeOriginals(_ outcome: SyncOutcome) {
        originalsLeft = outcome.originalsLeft
        leftBecause = outcome.leftBecause
    }
}

/// All books at once.
public struct SyncOverview: Sendable {
    public enum Summary: Equatable, Sendable {
        case unavailable(reason: String)
        case syncing
        /// So many books wait for the user.
        case needsUser(Int)
        case waitingForNetwork
        /// Some could not be synced, and are tried again.
        case failing
        /// Also when no book syncs.
        case idle
    }
    /// Before the scheduler has said anything.
    public init() {}
    public internal(set) var unavailable: String?
    public internal(set) var open: [OpenBookID: BookSyncStatus] = [:]
    /// Books that synced, sync or wait to without being open, by the folder they were given with.
    public internal(set) var closed: [URL: BookSyncStatus] = [:]

    /// Something is sent or fetched, or is about to be: the app keeps the system from putting it to sleep meanwhile.
    public var isWorking: Bool { all.contains { $0.isSyncing || $0.sending != nil || $0.fetching != nil } }
    private var all: [BookSyncStatus] { Array(open.values) + Array(closed.values) }
    public var summary: Summary {
        if let unavailable { return .unavailable(reason: unavailable) }
        let waiting = all.filter(\.state.needsUser).count
        if waiting > 0 { return .needsUser(waiting) }
        if isWorking { return .syncing }
        func has(_ fits: (BookSyncState) -> Bool) -> Bool { all.contains { fits($0.state) } }
        if has({ if case .waitingForNetwork = $0 { return true }; return false }) { return .waitingForNetwork }
        if has({ if case .failed = $0 { return true }; return false }) { return .failing }
        return .idle
    }
}
