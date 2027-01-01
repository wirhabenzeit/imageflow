import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// One open book: the committed state, its revision, Undo, saving, and changes from outside.
///
/// **Edits do not wait for the disk.** `apply`, `undo` and the like change the book in memory and answer. The session saves it
/// later by itself (`BookSaving`), the latest state only, or when asked (`save`). `BookDurability` says which revision is safe.
///
/// There are two queues, each first come, first served. Whatever changes the book in memory takes its turn in `edits`: an edit is
/// computed, committed and answered before the next begins. Whatever reads or writes the folder takes its turn in `files`: one save
/// at a time, and none beside a look for changes from outside. Who has a turn in `files` may ask for one in `edits`, never the other
/// way round. A save writes the snapshot it found when it began, and vouches for that one only.
///
/// File work runs off the main thread.
///
/// Here are its state, what it tells of it, and its turns. What it does is in the files `BookSession+….swift`, which are of this actor as well.
public actor BookSession {
    /// Changes and problems from outside. Each call is a listener of its own, which first hears what is wrong now: a conflict, a missing or
    /// unreadable folder, a save that failed. The first one also hears the notices since the book was opened; so
    /// do not ask for it without listening. Ends when the book closes. Of more than 1000 that wait to be heard, the oldest are dropped.
    public nonisolated var events: AsyncStream<BookEvent> { report.stream() }
    nonisolated let report = Listeners<BookEvent>()
    /// `current.durability`, and then each change of it, in order; the same again when the session has changed the folder without an edit
    /// (`current.folderModified`). Each call is a listener of its own. Ends when the book closes.
    public nonisolated var durability: AsyncStream<BookDurability> { durabilityReport.stream() }
    nonisolated let durabilityReport: Listeners<BookDurability>
    /// Every change of the book and of its history, whoever made it, for whoever shows the book elsewhere. Each call is a listener of its own,
    /// which begins with the present state and later gets the latest one only. Ends when the book closes.
    public nonisolated var updates: BookUpdates { BookUpdates(updateReport) }
    nonisolated let updateReport: UpdateReport

    let rules: any BookRules
    let access: BookAccess
    public nonisolated var isReadOnly: Bool { access == .readOnly }
    let saving: BookSaving
    /// What opening the book did or found that the user may want to know.
    public nonisolated let openNotices: [BookNotice]
    /// Whether this is a book that this Mac knows, if that cannot be told: for `answer`.
    public internal(set) var question: BookQuestion?
    /// The `bookId` the state on this Mac is kept under. `project.json` may not have it before the first save; whoever tells
    /// books apart (sync, an agent's handles) asks here. nil when the book is open read-only.
    public internal(set) var bookID: String?
    /// Where that state is: approvals, where linked files are, and what 1.0 left of history and sync. nil when the book is open read-only and has none.
    public var stateFolder: URL? { state?.url }
    /// Which sites the user allowed this folder, and of a book of formats 1 to 7 which linked originals and folders, as `approvals.json` or 1.0 has it, read when
    /// the book was opened or a question answered.
    public internal(set) var approvals: Data?
    /// Where the linked sources are on this Mac, and that the book may read them.
    public internal(set) var sourceLocations: SourceLocations
    let locations: BookLocations
    var state: StateFolder?
    var handle: FolderHandle
    var identity: FolderIdentity
    var home: BookHome?
    var lock: FileLock?
    /// The lock of the folder across both apps (BridgeLock.swift), held as long as `lock`.
    var acrossApps: FolderLock?
    /// The access to the folder, where a sandbox keeps it from the app. The session reads and writes as long as it is open, so it has it as long as that.
    var folderAccess: FileAccess?
    let outsideChanges: OutsideChanges
    /// Looks whenever something in the folder changes (`OutsideChanges.watched`).
    var watcher: Task<Void, Never>?
    var coordination = Coordinated()
    let edits = Turns()
    let files = Turns()

    var snapshot: BookSnapshot
    /// The folder as the session last read or wrote it. Edits are unsaved where `snapshot` differs, and a file on disk was
    /// changed outside where it differs.
    var disk: BookDisk
    /// The documents that Revert to Last Opened goes back to. A synced version replaces those it changed.
    var opened: [String: Data]
    var history = BookHistory()
    /// What `updateReport` has not been told yet: the book before, and what has changed since.
    var untold: (before: BookSnapshot, paths: Set<String>)?
    private var toldHistory = BookHistory().state
    var templateDigest: (stamps: [String: FileStamp], digest: String)?
    /// The change that waits for a decision, and the folder as it was found with it.
    var outside: (change: OutsideChange, found: BookDisk)?
    /// Whether the rules have a newer format for this book than it has. Rules that have none are never asked about twice.
    var converts = false
    /// Which revision is known to be a legacy one, or not to be.
    var format: (revision: BookRevision, isLegacy: Bool)?
    /// The last conversion: an edit that was chosen against the book before it is one of the book after it.
    var conversionStep: (before: BookRevision, after: BookRevision)?
    var foundConversion: (revision: BookRevision, conversion: BookConversion?)?
    /// What a save is writing. Until it ends, what is on disk is not known.
    var writing: BookSnapshot?
    /// What a save was writing that could neither end nor be taken back. What is on disk is not known until the next look.
    var interrupted: BookSnapshot?
    /// The files that save was to change. Those it did change may not be flushed.
    var interruptedPaths: Set<String> = []
    var durable: BookRevision?
    var shown: BookDurability
    /// Why the last save failed, how often it has in a row, and what was said of it.
    var saveProblem: BookError?
    var failures = 0
    var reported: Substring?
    /// How many callers are closing the book, which then takes no more edits. One that has prepared to is among them.
    var closing = 0 {
        didSet {
            // From here on an edit that waits for the book to go on is not waited for in turn.
            if closing > 0 { for call in draining.values { call.end(.success(())) } }
            if closing == 0 { letIn() }
        }
    }
    /// Those who have edits for the book in a queue of their own.
    nonisolated let queues = EditQueues()
    /// Whoever closes the book waits here for these edits.
    var draining: [UUID: FirstAnswer<Void>] = [:]
    /// Those who wait until the book takes edits again, or is closed. No `StateChanges`, which a task that is cancelled does not wait for: an edit that was made is carried out all the same.
    var atTheDoor: [CheckedContinuation<Void, Never>] = []
    var isPrepared = false
    var closed = false
    /// `abandon` closed the book while something was unsaved.
    var dropped = false
    /// The session itself, while it has edits that it is to save, or the only good version of the book: who opened it may have let go of it.
    /// The app finds it by `BookSession.session(at:)` and `live`.
    var keeper: BookSession?
    /// Whether the system was told not to end the process.
    private var holdsProcess = false
    var folderModified: Date?
    var ending: Task<Void, Never>?
    var lost = false
    /// Whether a task looks for the lost folder every two seconds.
    var searching = false
    var lastFailure: BookError?
    var lookPending = false
    /// Edits whose line in the history of saves is not written yet, in order: those a full disk had no room for, then those that are not on disk. The oldest go where the
    /// history can never be written.
    var unrecorded: [BookCheckpoint] = []
    static let maximumUnrecorded = 1000
    /// Those the user dropped for the version on disk, which never were in it; Undo of that has them (`BookStep.dropped`).
    var discarded: Set<String> = []
    /// The digests of the last manifests: what one edit left is what the next begins with.
    private var digests = RecentAnswers<Data, String>()
    func digest(_ bytes: Data) -> String { digests.answer(to: bytes, BookFiles.digest) }
    /// What was learned of pictures and is not in `assets-meta.json` yet; nil for one that the book has no more.
    var pictureFacts: [String: Data?] = [:]
    /// Files that were copied into the book and that the book on disk does not list yet.
    var imports: [BookImport] = []
    /// A synced version that is only partly on disk, with the contents of its documents: `takeIn` marked it and could not end. Until it is in place no edit
    /// is taken, nothing is saved and the folder is not looked at: what is there is neither version. It was marked with nothing unsaved.
    /// `problem` is what stopped the last try, as whoever asks for something meanwhile is told it.
    var pull: (plan: PullPlan, marker: Data, documents: [String: Data?], problem: BookError)?
    var pullFailures = 0
    var pullRetry: Task<Void, Never>?
    var takesIn = false
    nonisolated let openEdits = OpenEdits()
    /// Tests stop saves with it.
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    var way: BookSaver.Way?
    func setWay(_ way: BookSaver.Way?) { self.way = way }
    func setProbe(_ probe: @escaping @Sendable (SaveStep) throws -> Void) { self.probe = probe }
    /// How many wait for their turn.
    var waiting: (edits: Int, files: Int) { (edits.count(), files.count()) }
    /// How many wait for the book to take edits again, and for an update.
    var waitingElsewhere: (door: Int, updates: Int) { (atTheDoor.count, updateReport.waiting) }
    func holds(_ identity: FolderIdentity) -> Bool { !closed && self.identity == identity }
    var waitsForOthers: Bool { coordination.waits.isAnyone }
    func setCoordinationPatience(_ patience: TimeInterval) { coordination.patience = patience }

    /// Versions of `project.json` with the book's id in them.
    struct Named: Equatable { let id: String, project: Data }
    var named = RecentAnswers<Named, Data>()
    /// The book that was found valid last, to be taken in.
    var validated: HeldBook?
    var places = SourcePlaces()
    var timers = SaveTimers()
    /// A save of the session's own waits for its turn. It will write whatever is there by then.
    var queued = false
    /// Names that `drop` takes away, until the session has looked at the folder: a step of Undo or Redo that comes before that is not to count on them.
    var leaving: Set<String> = []
    /// Gives up each call that runs, with an error for whoever waits.
    var calls: [UUID: (forEdit: Bool, end: @Sendable (Error) -> Void)] = [:]

    init(_ opened: Opened, _ snapshot: BookSnapshot, _ rules: any BookRules, _ outsideChanges: OutsideChanges, _ access: BookAccess, _ locations: BookLocations,
         _ saving: BookSaving, _ folderAccess: FileAccess) {
        self.folderAccess = folderAccess
        (handle, state, home, lock, disk) = (opened.handle, opened.state, opened.home, opened.lock, opened.disk)
        acrossApps = opened.acrossApps
        (openNotices, approvals, identity, self.locations, self.outsideChanges) = (opened.notices, opened.allowed.approvals, opened.identity, locations, outsideChanges)
        sourceLocations = Self.sourceLocations(opened.allowed, of: snapshot.documents)
        (question, bookID) = (opened.home?.question, opened.bookID)
        (self.snapshot, self.rules, self.access) = (snapshot, rules, access)
        (self.opened, self.saving, durable) = (snapshot.documents, saving, snapshot.revision)
        shown = BookDurability(current: snapshot.revision, durable: snapshot.revision, writing: nil, pending: [], hasUnsavedEdits: false, problem: nil)
        (durabilityReport, folderModified) = (Listeners([shown]), opened.disk.modified)
        updateReport = UpdateReport(snapshot, history.state)
    }

    deinit {
        watcher?.cancel()
        if holdsProcess { saving.holdsProcess(false) }
        if !closed, !saving.automatic, shown.hasUnsavedEdits {
            assertionFailure("A book that saves on request only was let go of with unsaved edits.")
        }
        report.end()
        durabilityReport.end()
        updateReport.end()
    }

    /// The document that stands for this book in the app. Without it the system asks the document to save while the store
    /// saves, and each waits for the other.
    public func setPresenter(_ presenter: BookPresenter?) { coordination.presenter = presenter }

    // MARK: - Reading

    public var current: BookState {
        BookState(snapshot: snapshot, history: history.state, number: updateReport.number, durability: shown, outsideChange: outside?.change,
                  folderModified: folderModified)
    }

    /// An id that the book on disk still lacks is saved with the next edit, and is none itself.
    var unsaved: Set<String> { changes(from: disk.documents, to: snapshot.documents) }

    func changes(from old: [String: Data], to new: [String: Data]) -> Set<String> {
        var paths = Self.differing(old, new)
        if paths.contains(BookPath.project), let a = old[BookPath.project], let b = new[BookPath.project], keepingID(a) == keepingID(b) {
            paths.remove(BookPath.project)
        }
        return paths
    }

    static func differing<Value: Equatable>(_ a: [String: Value], _ b: [String: Value]) -> Set<String> {
        Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    // MARK: - What is told of the book

    var hasUnsavedEdits: Bool {
        // While a save is under way, and until an interrupted one is settled, the disk may get what it writes, also when those edits
        // were taken back since.
        !unsaved.isEmpty || writing != nil || interrupted != nil
    }

    /// Says what is safe now, if that is something else than before, and sees to the next save. Follows every change of the
    /// book, of what is known of the disk, and of the saves.
    func changed(edited: Bool = false) {
        guard !closed else { return }
        if untold != nil || history.state != toldHistory {
            updateReport.tell(snapshot, history.state, untold.map { BookUpdate.Step(before: $0.before, after: snapshot, paths: $0.paths.sorted()) })
            (untold, toldHistory) = (nil, history.state)
        }
        let (unsaved, hasUnsavedEdits) = (self.unsaved, self.hasUnsavedEdits)
        if !hasUnsavedEdits && outside == nil && !lost && pull == nil { durable = snapshot.revision }
        if !hasUnsavedEdits { (saveProblem, failures, reported) = (nil, 0, nil) }
        let begun = writing ?? interrupted
        var pending = begun.map { unsaved.union(changes(from: $0.documents, to: snapshot.documents)) } ?? unsaved
        // The manifests on disk are no book, or nobody knows what is there.
        let onlyHere = access == .edit && (lost || outside?.change.problem != nil)
        if onlyHere { pending.formUnion(lost ? Array(snapshot.documents.keys) : Array(BookPath.manifests)) }
        let problem = outside.map { .unresolvedConflict($0.change.paths) } ?? (lost ? BookError.missing : pull?.problem ?? saveProblem)
        let now = BookDurability(current: snapshot.revision, durable: lost ? nil : durable, writing: begun?.revision, pending: pending.sorted(),
                                 hasUnsavedEdits: hasUnsavedEdits || onlyHere, problem: problem)
        keeper = now.hasUnsavedEdits && saving.automatic && access == .edit ? self : nil
        hold(now.hasUnsavedEdits)
        let wrong: [BookEvent?] = [outside.map { .conflict($0.change) }, lost ? .missing : nil, lastFailure.map { .failed($0) }, saveProblem.map { .saveFailed($0) }]
        report.greet(wrong.compactMap { $0 })
        if now != shown {
            shown = now
            durabilityReport.tell(now) { _ in [now] }
        }
        schedule(edited)
        schedulePull()
    }

    /// Tells the listeners. One that comes before `changed` has said how things stand hears it, too.
    func say(_ event: BookEvent) {
        switch event {
        case .conflict, .missing, .failed, .saveFailed: report.tell(event) { $0.contains(event) ? $0 : $0 + [event] }
        case .notice: report.tell(event, keeps: true)
        default: report.tell(event)
        }
    }

    func hold(_ holds: Bool) {
        guard holds != holdsProcess else { return }
        holdsProcess = holds
        saving.holdsProcess(holds)
    }

    // MARK: - Asking the rules

    func ask<Answer: Sendable>(forEdit: Bool = true, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let (id, call) = (UUID(), FirstAnswer<Answer>())
        calls[id] = (forEdit, { call.end(.failure($0)) })
        defer { calls[id] = nil }
        let answer = try await call.run(question)
        guard !closed else { throw BookError.closed }
        return answer
    }

    // MARK: - Turns

    /// An edit whose caller is cancelled before its turn is not made.
    func editing<T>(_ body: () async throws -> T) async throws -> T {
        try await edits.wait()
        defer { edits.end() }
        guard !closed, closing == 0 else { throw BookError.closed }
        guard access == .edit else { throw BookError.readOnly }
        if let pull { throw pull.problem }
        return try await body()
    }

    /// Also for a caller who is cancelled: what is unsaved is saved all the same.
    func withFiles<T>(_ body: () async throws -> T) async throws -> T {
        await files.enter()
        defer { files.end() }
        guard !closed else { throw BookError.closed }
        return try await body()
    }

    /// Returns when the edits that were asked for before have been committed or refused.
    func editsAskedFor() async {
        await edits.enter()
        edits.end()
    }
}
