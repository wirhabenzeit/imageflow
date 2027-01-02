import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import Synchronization

/// A version of the book as a sync has it, and the rules by which versions are compared. The store holds files as bytes and digests; what is in a
/// manifest, and what a state revision counts, is the document core's: `SyncedSnapshot`. Tests of the store have versions of their own.
public protocol SyncedBook: Sendable {
    /// The digest of each text, file and template file the version has, by its path in the book.
    var content: [String: String] { get }
    /// The manifests as this Mac writes them for the version: with this Mac's own paths of what is linked. Bytes that say the same as `project` or `photos`
    /// come back unchanged, so that nothing is written for them.
    func manifests(project: Data, photos: Data) throws -> (project: Data, photos: Data)
    /// The texts and files that a `project.json` has in the book's folder, linked ones left out.
    func ownedFiles(_ project: Data) throws -> [String]
    /// The state revision of a book. `files` has every path of `ownedFiles`, `template` every file of the template. Throws if one could not be read.
    func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String
}

/// What this Mac last synced of a book: `lastSynced` of `sync.json`. The records are by photo id.
public struct SyncedRecord: Codable, Equatable, Sendable {
    public var commitId: String
    public var bookId: String?
    public var bookStateRevision: String
    public var stateDigest: String
    public var photoDigests: [String: String]
    public var localDigests: [String: String]
    public var localKeys: [String: String]
    /// Kept beside `sync.json`, in `sync-marks.json`, as Electron keeps it.
    public var localProps: [String: String]

    public init(commitId: String, bookId: String?, bookStateRevision: String, stateDigest: String, photoDigests: [String: String] = [:],
                localDigests: [String: String] = [:], localKeys: [String: String] = [:], localProps: [String: String] = [:]) {
        (self.commitId, self.bookId, self.bookStateRevision, self.stateDigest) = (commitId, bookId, bookStateRevision, stateDigest)
        (self.photoDigests, self.localDigests, self.localKeys, self.localProps) = (photoDigests, localDigests, localKeys, localProps)
    }

    /// Whether `sync.json` may say so: Electron refuses the whole file for one value of another form.
    var isWellFormed: Bool {
        func isDigest(_ text: String) -> Bool { PullPlan.isDigest(text) }
        let digests = [bookStateRevision, stateDigest] + [photoDigests, localDigests, localKeys, localProps].flatMap { Array($0.values) }
        return UUID(uuidString: commitId) != nil && bookId.map { UUID(uuidString: $0) != nil } != false && digests.allSatisfy(isDigest)
    }
}

/// A version that is downloaded and lies in `BookSession.stagingFolder`, for `BookSession.takeIn`.
public struct StagedVersion: Sendable {
    public let book: any SyncedBook
    /// The state revision of the book on this Mac that the version was made from: the local input of the merge, or the last synced state.
    public let basedOn: String
    /// What the book has last synced once it is this version.
    public let record: SyncedRecord
    /// The version's own state revision. nil: it is the synced one. A merge with edits of this Mac is another: the book then counts as edited since.
    public var stateRevision: String?
    public var previousCommit: String?
    /// Originals in `photos/` that the version replaced, with the digest each has here. They go, if they still have it: whoever names one knows that the
    /// new one can be had.
    public var staleOriginals: [String: String] = [:]
    /// Photos whose original changed on this Mac. Only noted in the marker, as Electron does.
    public var keepLocal: [String] = []
    /// What becomes known of the pictures with this version, by photo: its entry of `assets-meta.json` as JSON, nil for one that goes.
    public var pictureFacts: [String: Data?] = [:]

    public init(_ book: any SyncedBook, basedOn: String, record: SyncedRecord) { (self.book, self.basedOn, self.record) = (book, basedOn, record) }
}

/// Why a version was not taken in. Nothing was changed: neither the book, nor what the session has of it, nor the sync record.
public enum SyncRefusal: Error, Equatable, Sendable {
    /// The book cannot be written, or not now: closed, a conflict that waits for the user, a save that failed, a missing folder.
    case book(BookError)
    /// These files of the version are not in the staging folder, or have other contents than their digest says.
    case notStaged([String])
    /// The volume cannot hold these paths, or something that is no plain file of the book is in their place.
    case cannotHold([String])
    /// The version is of a book with another `bookId`.
    case otherBook
    /// The version is not what it says: its state revision is another one, or its record or a path has no valid form.
    case invalid(String)
    /// The user had something open for as long as the caller would wait.
    case heldBack
}

/// What came of `BookSession.takeIn`.
public enum SyncTaken: Sendable {
    /// The book is the version now, on disk and in memory, and that is recorded. `paths`: the files that changed; empty if it was that way already,
    /// and then the revision is the old one.
    case applied(BookSnapshot, paths: [String])
    /// The book is no longer what the version was made from. Nothing was changed. The book as it is, which is saved, and its state revision.
    case mergeAgain(BookSnapshot, stateRevision: String)
    /// Nothing was changed.
    case refused(SyncRefusal)
    /// The version is only partly in place, as the disk failed. What is missing is staged and recorded: the session goes on trying, takes no
    /// edits until it is done (`BookError.unfinishedSync`), and if it closes before, the next opening finishes it.
    case unfinished(BookError)
}

/// Something the user has begun and not entered yet: a text that is open, a crop, a field of a panel. `BookSession.beginEdit` makes it.
public final class OpenEdit: Sendable {
    private let edits: OpenEdits
    private let id: UUID
    init(_ edits: OpenEdits) throws { (self.edits, id) = (edits, try edits.begin()) }
    /// It was entered, or given up. What it became, if anything, was handed to the book before. More than once does nothing.
    public func end() { edits.end(id) }
    deinit { end() }
}

/// Those there are, from any thread.
final class OpenEdits: Sendable {
    private struct State {
        var open: Set<UUID> = []
        /// Each until it has its answer, or has given up.
        var waiting: [UUID: FirstAnswer<Void>] = [:]
        /// While a synced version is being put in place none can be begun, and this is what is said: `syncing`, or why it cannot be finished yet.
        var held: BookError?
        /// Each until that is over, or has given up.
        var waitingToBegin: [UUID: FirstAnswer<Void>] = [:]
        var whenLetGo: (@Sendable () -> Void)?
    }
    private let state = Mutex(State())
    /// Tests look here at what there is when the first can be begun again.
    var whenLetGo: (@Sendable () -> Void)? {
        get { state.withLock { $0.whenLetGo } }
        set { state.withLock { $0.whenLetGo = newValue } }
    }
    var isEmpty: Bool { state.withLock { $0.open.isEmpty } }
    /// How many wait until none is open; for tests.
    var waiting: Int { state.withLock { $0.waiting.count } }
    /// How many wait until one can be begun; for tests.
    var waitingToBegin: Int { state.withLock { $0.waitingToBegin.count } }

    fileprivate func begin() throws -> UUID {
        let id = UUID()
        try state.withLock {
            if let held = $0.held { throw held }
            $0.open.insert(id)
        }
        return id
    }
    /// Lets none begin from here on, unless one is open. The look and the hold are one step.
    func hold() -> Bool {
        state.withLock {
            guard $0.open.isEmpty else { return false }
            $0.held = .syncing
            return true
        }
    }
    /// It takes longer: whoever wants to begin is told why.
    func stillHeld(_ reason: BookError) { state.withLock { if $0.held != nil { $0.held = reason } } }
    func letGo() {
        let ready = state.withLock { state -> [FirstAnswer<Void>] in
            state.held = nil
            defer { state.waitingToBegin = [:] }
            return Array(state.waitingToBegin.values)
        }
        for one in ready { one.end(.success(())) }
        whenLetGo?()
    }
    /// Returns when one can be begun. Throws `NoAnswer` at `end`, `CancellationError` at once when the asking task is cancelled, and `closed` with the book.
    func letGone(by end: ContinuousClock.Instant) async throws {
        let (id, call) = (UUID(), FirstAnswer<Void>())
        let isHeld = state.withLock {
            if $0.held != nil { $0.waitingToBegin[id] = call }
            return $0.held != nil
        }
        guard isHeld else { return }
        defer { state.withLock { $0.waitingToBegin[id] = nil } }
        try await FirstAnswer.answer(by: end) { try await call.answer() }
    }
    fileprivate func end(_ id: UUID) {
        let ready = state.withLock { state -> [FirstAnswer<Void>] in
            guard state.open.remove(id) != nil, state.open.isEmpty else { return [] }
            defer { state.waiting = [:] }
            return Array(state.waiting.values)
        }
        for one in ready { one.end(.success(())) }
    }
    /// Returns when none is open; throws `CancellationError` at once when the asking task is cancelled, and `closed` with the book.
    func ended() async throws {
        let (id, call) = (UUID(), FirstAnswer<Void>())
        let isEmpty = state.withLock {
            if !$0.open.isEmpty { $0.waiting[id] = call }
            return $0.open.isEmpty
        }
        guard !isEmpty else { return }
        defer { state.withLock { $0.waiting[id] = nil } }
        try await call.answer()
    }
    /// The same, and throws `SyncRefusal.heldBack` when one is open still at `end`.
    func ended(by end: ContinuousClock.Instant?) async throws {
        guard let end, !isEmpty else { return try await ended() }
        do { try await FirstAnswer.answer(by: end) { try await self.ended() } } catch is NoAnswer { throw SyncRefusal.heldBack }
    }
    func giveUp() {
        let all = state.withLock { state -> [FirstAnswer<Void>] in
            defer { (state.waiting, state.waitingToBegin) = ([:], [:]) }
            return Array(state.waiting.values) + state.waitingToBegin.values
        }
        for one in all { one.end(.failure(BookError.closed)) }
    }
}
