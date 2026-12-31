import Foundation
import ImageFlowLocations

public enum BookAccess: Sendable { case edit, readOnly }

/// A change made to the book by another program that the session has not taken in.
public struct OutsideChange: Equatable, Sendable, Identifiable {
    public let id: UUID
    /// The files it changed that wait for a decision.
    public let paths: [String]
    /// Why the book as it is on disk cannot be shown, if it cannot: a half-written `project.json`, say. nil for a change
    /// that conflicts with unsaved edits.
    public let problem: BookError?
}

/// What an open book reports without being asked.
public enum BookEvent: Equatable, Sendable {
    /// Another program changed the book and the session took it in, as this revision. Unsaved edits of other files stay.
    case reloaded(BookRevision, paths: [String])
    /// The session keeps its own version until `resolve`; what is on disk stays there.
    case conflict(OutsideChange)
    /// A synced version has put other facts of its pictures into `assets-meta.json`.
    case pictureFacts
    /// Other Macs' copies of these linked texts and parameter files are in `mirror/` now: by key, as `markdown:<id>`.
    case mirror(Set<String>)
    /// A reported conflict is gone: the files came back as they were, or can be read again.
    case conflictEnded
    /// The book folder was renamed or moved, and the session with it.
    case moved(URL)
    /// The folder is gone, or its volume. The session keeps the book in memory, and looks for the folder until it is back.
    case missing
    /// The folder is there again, at the URL.
    case found(URL)
    /// The book was converted to the newest format, or the user has said whether it may be (`BookSession.conversion`).
    case conversion
    /// The folder could not be read. The session keeps the last good book.
    case failed(BookError)
    /// Something a save did by itself; those of the opening are in `openNotices`.
    case notice(BookNotice)
    /// The session could not save by itself. It keeps the edits and tries again (`BookSaving.retries`). Said once, until the reason
    /// is another one or a save has succeeded; a conflict and a missing folder have events of their own.
    case saveFailed(BookError)
}

public struct BookState: Sendable {
    public let snapshot: BookSnapshot
    public let history: BookHistoryState
    /// Which of the session's states this is (`BookUpdate.number`).
    public let number: Int
    public var hasUnsavedEdits: Bool { durability.hasUnsavedEdits }
    public let durability: BookDurability
    public let outsideChange: OutsideChange?
    /// When the book folder was modified, as the session last left or read it.
    public let folderModified: Date?
}

/// What an edit, Undo or Redo left.
public struct BookCommit: Sendable {
    /// The book before and after. With `rulesState` in both, the rules can say what changed also for Undo, Redo and Revert,
    /// which the session does without them.
    public let before: BookSnapshot
    public let snapshot: BookSnapshot
    /// The documents it changed; empty when the book was that way already, and then the revision is the old one.
    public let paths: [String]
    public let reply: Data?
    /// What Undo and Redo offered right after it.
    public let history: BookHistoryState
    /// Which of the session's states it left (`BookUpdate.number`).
    public let number: Int
    /// What the history of saves calls it once it is on disk (`BookCheckpoint`); nil when it changed neither manifest.
    public let checkpoint: String?
}

/// Who asks for an edit, and whether it is still wanted when the rules have answered.
public struct EditTerms: Sendable {
    /// Asked with the reply of the rules, before anything is changed, also when the edit changes nothing. Says who the edit is by; what it throws refuses the edit.
    public var origin: @Sendable (_ reply: Data?) async throws -> BookCheckpoint.Origin
    /// The last word: nothing comes between its return and the commit. What it throws refuses the edit.
    public var mayCommit: @Sendable () throws -> Void
    /// Edits of the same documents with the same run, with none of another between them, are one step of Undo: what is typed is saved many times.
    public var run: String?
    public init(origin: @escaping @Sendable (_ reply: Data?) async throws -> BookCheckpoint.Origin = { _ in .app }, mayCommit: @escaping @Sendable () throws -> Void = {}, run: String? = nil) {
        (self.origin, self.mayCommit, self.run) = (origin, mayCommit, run)
    }
}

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
public actor BookSession {
    /// Changes and problems from outside. Each call is a listener of its own, which first hears what is wrong now: a conflict, a missing or
    /// unreadable folder, a save that failed. The first one also hears the notices since the book was opened; so
    /// do not ask for it without listening. Ends when the book closes. Of more than 1000 that wait to be heard, the oldest are dropped.
    public nonisolated var events: AsyncStream<BookEvent> { report.stream() }
    private nonisolated let report = Listeners<BookEvent>()
    /// `current.durability`, and then each change of it, in order; the same again when the session has changed the folder without an edit
    /// (`current.folderModified`). Each call is a listener of its own. Ends when the book closes.
    public nonisolated var durability: AsyncStream<BookDurability> { durabilityReport.stream() }
    nonisolated let durabilityReport: Listeners<BookDurability>
    /// Every change of the book and of its history, whoever made it, for whoever shows the book elsewhere. Each call is a listener of its own,
    /// which begins with the present state and later gets the latest one only. Ends when the book closes.
    public nonisolated var updates: BookUpdates { BookUpdates(updateReport) }
    private nonisolated let updateReport: UpdateReport

    let rules: any BookRules
    let access: BookAccess
    public nonisolated var isReadOnly: Bool { access == .readOnly }
    private let rulesPatience: TimeInterval
    private let saving: BookSaving
    /// What opening the book did or found that the user may want to know.
    public nonisolated let openNotices: [BookNotice]
    /// Whether this is a book that this Mac knows, if that cannot be told: for `answer`.
    public private(set) var question: BookQuestion?
    /// The `bookId` the state on this Mac is kept under. `project.json` may not have it before the first save; whoever tells
    /// books apart (sync, an agent's handles) asks here. nil when the book is open read-only.
    public private(set) var bookID: String?
    /// Where that state is: approvals, where linked files are, and what 1.0 left of history and sync. nil when the book is open read-only and has none.
    public var stateFolder: URL? { state?.url }
    /// Which sites the user allowed this folder, and of a book of formats 1 to 7 which linked originals and folders, as `approvals.json` or 1.0 has it, read when
    /// the book was opened or a question answered.
    public internal(set) var approvals: Data?
    /// Where the linked sources are on this Mac, and that the book may read them.
    public internal(set) var sourceLocations: SourceLocations
    let locations: BookLocations
    var state: StateFolder?
    private var handle: FolderHandle
    private var identity: FolderIdentity
    var home: BookHome?
    private var lock: FileLock?
    /// The lock of the folder across both apps (BridgeLock.swift), held as long as `lock`.
    private var acrossApps: FolderLock?
    private let outsideChanges: OutsideChanges
    #if os(macOS)
    private var watcher: BookWatcher?
    #endif
    var coordination = Coordinated()
    let edits = Turns()
    private let files = Turns()

    var snapshot: BookSnapshot
    /// The folder as the session last read or wrote it. Edits are unsaved where `snapshot` differs, and a file on disk was
    /// changed outside where it differs.
    var disk: BookDisk
    /// The documents that Revert to Last Opened goes back to. A synced version replaces those it changed.
    var opened: [String: Data]
    var history = BookHistory()
    /// What `updateReport` has not been told yet: the book before, and what has changed since.
    private var untold: (before: BookSnapshot, paths: Set<String>)?
    private var toldHistory = BookHistory().state
    private var templateDigest: (stamps: [String: FileStamp], digest: String)?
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
    private var writing: BookSnapshot?
    /// What a save was writing that could neither end nor be taken back. What is on disk is not known until the next look.
    var interrupted: BookSnapshot?
    /// The files that save was to change. Those it did change may not be flushed.
    private var interruptedPaths: Set<String> = []
    private var durable: BookRevision?
    var shown: BookDurability
    /// Why the last save failed, how often it has in a row, and what was said of it.
    private var saveProblem: BookError?
    private var failures = 0
    private var reported: Substring?
    /// How many callers are closing the book, which then takes no more edits. One that has prepared to is among them.
    private var closing = 0 {
        didSet {
            // From here on an edit that waits for the book to go on is not waited for in turn.
            if closing > 0 { for call in draining.values { call.end(.success(())) } }
            if closing == 0 { letIn() }
        }
    }
    /// Those who have edits for the book in a queue of their own.
    private nonisolated let queues = EditQueues()
    /// Whoever closes the book waits here for these edits.
    private var draining: [UUID: RulesCall<Void>] = [:]
    /// Those who wait until the book takes edits again, or is closed.
    private var atTheDoor: [CheckedContinuation<Void, Never>] = []
    private(set) var isPrepared = false
    var closed = false
    /// `abandon` closed the book while something was unsaved.
    private var dropped = false
    /// The session itself, while it has edits that it is to save, or the only good version of the book: who opened it may have let go of it.
    /// The app finds it by `BookSession.session(at:)` and `live`.
    private var keeper: BookSession?
    /// Whether the system was told not to end the process.
    private var holdsProcess = false
    private var folderModified: Date?
    private var ending: Task<Void, Never>?
    private var lost = false
    /// Whether a task looks for the lost folder every two seconds.
    private var searching = false
    var lastFailure: BookError?
    private var lookPending = false
    /// Edits whose line in the history of saves is not written yet, in order: those a full disk had no room for, then those that are not on disk. The oldest go where the
    /// history can never be written.
    var unrecorded: [BookCheckpoint] = []
    static let maximumUnrecorded = 1000
    /// Those the user dropped for the version on disk, which never were in it; Undo of that has them (`BookStep.dropped`).
    private var discarded: Set<String> = []
    /// The digests of the last manifests: what one edit left is what the next begins with.
    private var digests: [(bytes: Data, digest: String)] = []
    func digest(_ bytes: Data) -> String {
        if let known = digests.last(where: { $0.bytes == bytes }) { return known.digest }
        digests.append((bytes, BookFiles.digest(bytes)))
        if digests.count > 4 { digests.removeFirst() }
        return digests.last!.digest
    }
    /// What was learned of pictures and is not in `assets-meta.json` yet; nil for one that the book has no more.
    private var pictureFacts: [String: Data?] = [:]
    /// Files that were copied into the book and that the book on disk does not list yet.
    private var imports: [BookImport] = []
    /// A synced version that is only partly on disk, with the contents of its documents: `takeIn` marked it and could not end. Until it is in place no edit
    /// is taken, nothing is saved and the folder is not looked at: what is there is neither version. It was marked with nothing unsaved.
    /// `problem` is what stopped the last try, as whoever asks for something meanwhile is told it.
    var pull: (plan: PullPlan, marker: Data, documents: [String: Data?], problem: BookError)?
    private var pullFailures = 0
    private var pullRetry: Task<Void, Never>?
    private var takesIn = false
    private nonisolated let openEdits = OpenEdits()
    /// Tests stop saves with it.
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    private var way: BookSaver.Way?
    func setWay(_ way: BookSaver.Way?) { self.way = way }
    func setProbe(_ probe: @escaping @Sendable (SaveStep) throws -> Void) { self.probe = probe }
    /// How many wait for their turn.
    var waiting: (edits: Int, files: Int) { (edits.count(), files.count()) }
    /// How many wait for the book to take edits again, and for an update.
    var waitingElsewhere: (door: Int, updates: Int) { (atTheDoor.count, updateReport.waiting) }
    func holds(_ identity: FolderIdentity) -> Bool { !closed && self.identity == identity }
    var waitsForOthers: Bool { coordination.waits.isAnyone }
    func setCoordinationPatience(_ patience: TimeInterval) { coordination.patience = patience }

    // MARK: - Opening

    /// Opens the book at `folder`.
    ///
    /// For editing, it finds or makes the book's state on this Mac (`BookClaim`), takes its writer lock and finishes a
    /// save that was interrupted; otherwise nothing is written into the book. A book that has another book's `bookId`, or none,
    /// gets one of its own with its first save (`bookID`). Throws `notWritable` when the book can only be opened read-only.
    /// Read-only, it writes nothing anywhere, and refuses a book with an interrupted save.
    ///
    /// `finishingSyncHere`: the user has said that the book was moved to this folder, after an opening threw `unfinishedSyncElsewhere`. The pull is finished here, and this
    /// folder has the book's state from then on. Tell them before that the folder at the old place, if it comes back, is a copy that is not finished, and does
    /// not open by itself. Without such a pull it does nothing.
    ///
    /// `rulesPatience` is how long a call of the rules may take before it is given up. `saving` is when edits are saved.
    ///
    /// `outsideChanges`: who tells the session that another program changed the folder.
    public static func open(_ folder: URL, locations: BookLocations, rules: any BookRules, outsideChanges: OutsideChanges, access: BookAccess = .edit, finishingSyncHere: Bool = false,
                            rulesPatience: TimeInterval = 30, saving: BookSaving = BookSaving()) async throws -> BookSession {
        let opened = try await offMain { try Opened(folder, locations, access, finishingSyncHere, rules.stagedStates) }
        let snapshot = BookSnapshot(revision: .next(), folder: opened.folder, bookID: opened.bookID, documents: opened.disk.documents,
                                    resources: opened.disk.resources)
        try await RulesCall.answer(within: rulesPatience, timer: saving.rulesTimer) { try await rules.validate(snapshot) }
        let session = BookSession(opened, snapshot, rules, outsideChanges, access, locations, rulesPatience, saving)
        if access == .edit {
            LiveSessions.shared.add(session)
            // `openNotices` has them.
            if let state = opened.state {
                KeptFiles.forget(state)
                try? await offMain { try locations.former?.forgetPull(opened.folder.path, locations, into: state) }
            }
        }
        await session.watch()
        return session
    }

    private struct Opened: Sendable {
        let folder: URL
        let handle: FolderHandle
        let identity: FolderIdentity
        let state: StateFolder?
        let allowed: BookAllowances
        let home: BookHome?
        let lock: FileLock?
        let acrossApps: FolderLock?
        let disk: BookDisk
        let notices: [BookNotice]
        var bookID: String? { home == nil ? nil : state?.name }

        init(_ given: URL, _ locations: BookLocations, _ access: BookAccess, _ here: Bool, _ reader: (any StagedStateReader)?) throws {
            guard let path = try BookFiles.answer({ try BookFiles.realPath(given.path) }), let info = try BookFiles.answer({ try BookFiles.info(path) }) else {
                throw BookError.notABook("There is nothing at \(given.path).")
            }
            guard BookFiles.isDirectory(info) else { throw BookError.notABook("\(given.lastPathComponent) is not a folder.") }
            folder = URL(fileURLWithPath: path, isDirectory: true)
            handle = try FolderHandle(folder)
            identity = try FolderIdentity(path)
            if access == .edit {
                let result = try Coordinated().write(folder) { [identity] url in
                    // Only read, and asked again below: a folder that is no book gets no lock file either. One whose manifests are aside is a
                    // book, and they are put back once the lock is held.
                    if try !BookSaver.isManifestAside(url.path) { try Self.checkIsBook(url.path) }
                    var claim = BookClaim(url.path, locations)
                    // Before manifests are put back and a pull is finished: the Electron bridge may have the book.
                    let held = try claim.hold()
                    // The one that `handle` follows.
                    try held.check(identity)
                    // Here, since a save of another session may be under way until now.
                    if try BookSaver.isManifestAside(url.path) {
                        try BookFiles.checkWritable(url.path)
                        claim.restored = try BookSaver(folder: url.path, state: nil).restoreManifests()
                    }
                    try Self.checkIsBook(url.path)
                    // First, since the claim refuses a book that is half of one version and half of another.
                    let pulled = try PullRun.resume(url.path, locations, holding: held, here: here, reader: reader)
                    claim.restored.removeAll(where: pulled.finished.contains)
                    return (try claim.settle(), pulled.notices)
                }
                (state, home, lock, disk, notices) = (result.0.state, result.0.home, result.0.lock, result.0.disk, result.1 + result.0.notices)
                acrossApps = result.0.acrossApps
                allowed = try BookAllowances(result.0.state)
            } else {
                try Coordinated().read(folder) { url in
                    guard try BookSaver.isManifestAside(url.path) else { return try Self.checkIsBook(url.path) }
                    // Where it cannot be put back, it is read where it is.
                    do { try BookFiles.checkWritable(url.path) } catch BookError.notWritable { return }
                    throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish it.")
                }
                let (mine, former) = (try BookClaim.existing(path, locations), try locations.former?.book(at: path, locations))
                (state, home, lock, acrossApps, notices) = (mine?.0, nil, nil, nil, [])
                allowed = try mine.map { try BookAllowances($0.0) } ?? BookAllowances(approvals: try former?.isTaken == false ? former?.approvals() : nil)
                if try state?.sync()?.unfinished == true || former?.sync()?.unfinished == true { throw BookError.unfinishedSync }
                if let pending = try former?.unfinishedSave(in: path) ?? state.flatMap(PendingSave.find) {
                    throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish \(pending.path).")
                }
                let known = state
                disk = try Coordinated().read(folder) { url in
                    try PullSign.check(url.path, state: known, locations)
                    return try BookDisk.read(url, aside: true)
                }
                try BookFormat.check(disk.documents)
            }
        }

        /// Before anything is written for it anywhere: a folder that is no book gets no state folder and no lock file.
        private static func checkIsBook(_ path: String) throws {
            for name in [BookPath.project, BookPath.photos] where try BookFiles.infoIfPresent(path + "/" + name) == nil {
                throw BookError.notABook("Missing book file: \(name).")
            }
        }
    }

    private init(_ opened: Opened, _ snapshot: BookSnapshot, _ rules: any BookRules, _ outsideChanges: OutsideChanges, _ access: BookAccess, _ locations: BookLocations,
                 _ rulesPatience: TimeInterval, _ saving: BookSaving) {
        (handle, state, home, lock, disk) = (opened.handle, opened.state, opened.home, opened.lock, opened.disk)
        acrossApps = opened.acrossApps
        (openNotices, approvals, identity, self.locations, self.outsideChanges) = (opened.notices, opened.allowed.approvals, opened.identity, locations, outsideChanges)
        sourceLocations = Self.sourceLocations(opened.allowed, of: snapshot.documents)
        (question, bookID) = (opened.home?.question, opened.bookID)
        (self.snapshot, self.rules, self.access, self.rulesPatience) = (snapshot, rules, access, rulesPatience)
        (self.opened, self.saving, durable) = (snapshot.documents, saving, snapshot.revision)
        shown = BookDurability(current: snapshot.revision, durable: snapshot.revision, writing: nil, pending: [], hasUnsavedEdits: false, problem: nil)
        (durabilityReport, folderModified) = (Listeners([shown]), opened.disk.modified)
        updateReport = UpdateReport(snapshot, history.state)
    }

    deinit {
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

    /// Notes in the state folder what the book holds, by which it is recognized after a move to another disk. If that
    /// fails, such a book only starts with new state.
    func noteHome() async {
        guard let state, let current = home, access == .edit, interrupted == nil, pull == nil else { return }
        let (disk, folder, known) = (self.disk, snapshot.folder.path, templateDigest)
        let stamps = disk.resources.filter { $0.key.hasPrefix("template/") }
        let noted = try? await offMain { () -> (BookHome, String) in
            let template = known?.stamps == stamps ? known!.digest : try BookHome.template(of: disk, in: folder)
            var home = current
            try home.note(disk, in: folder, id: state.name, template: template)
            try home.write(state.path)
            return (home, template)
        }
        if let noted { (self.home, templateDigest) = (noted.0, (stamps, noted.1)) }
    }

    // MARK: - Reading

    public var current: BookState {
        BookState(snapshot: snapshot, history: history.state, number: updateReport.number, durability: shown, outsideChange: outside?.change,
                  folderModified: folderModified)
    }

    /// An id that the book on disk still lacks is saved with the next edit, and is none itself.
    private var unsaved: Set<String> { changes(from: disk.documents, to: snapshot.documents) }

    private func changes(from old: [String: Data], to new: [String: Data]) -> Set<String> {
        var paths = Self.differing(old, new)
        if paths.contains(BookPath.project), let a = old[BookPath.project], let b = new[BookPath.project], keepingID(a) == keepingID(b) {
            paths.remove(BookPath.project)
        }
        return paths
    }

    private static func differing<Value: Equatable>(_ a: [String: Value], _ b: [String: Value]) -> Set<String> {
        Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    // MARK: - Editing

    /// Has the rules carry out `commands` and commits what they return as a new revision, in memory. `revision` is the one
    /// the caller chose the edit against: if the book has moved on by the time it is the edit's turn, it is refused.
    ///
    /// Returns when the edit is committed, whatever the disk does; the session saves it later.
    public func apply(_ commands: Data, basedOn revision: BookRevision, context: RulesContext = RulesContext(), terms: EditTerms = EditTerms()) async throws -> BookCommit {
        try await apply(basedOn: revision, terms) { rules, book in try await rules.apply(commands, to: book, context: context) }
    }
    /// The same with commands that the rules may take as they are.
    public func apply(_ commands: any RulesInput, basedOn revision: BookRevision, context: RulesContext = RulesContext(), terms: EditTerms = EditTerms()) async throws -> BookCommit {
        try await apply(basedOn: revision, terms) { rules, book in try await rules.apply(commands, to: book, context: context) }
    }

    private func apply(basedOn revision: BookRevision, _ terms: EditTerms, _ change: @escaping @Sendable (any BookRules, BookSnapshot) async throws -> BookChange) async throws -> BookCommit {
        try await converted()
        return try await editing {
            guard isCurrent(revision) else { throw BookError.staleRevision }
            let (rules, snapshot) = (self.rules, self.snapshot)
            let (change, origin) = try await ask {
                let change = try await change(rules, snapshot)
                return (change, try await terms.origin(change.reply))
            }
            try terms.mayCommit()
            return try commit(change, origin: origin) { history, step in
                guard change.undoable else { return }
                var step = step
                step.run = terms.run
                history.record(step)
            }
        }
    }

    /// nil when there is nothing to undo. `revision` is the book the caller saw: if it has moved on by the time it is the step's turn, the step is
    /// refused, since it might be another one than the caller meant. nil takes back whatever came last.
    public func undo(basedOn revision: BookRevision? = nil, context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.undo, revision, context) }
    public func redo(basedOn revision: BookRevision? = nil, context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.redo, revision, context) }

    private func take(_ direction: BookStep.Direction, _ revision: BookRevision?, _ context: RulesContext) async throws -> BookCommit? {
        if history.next(direction) != nil { try await converted() }
        return try await editing {
            guard revision.map(isCurrent) != false else { throw BookError.staleRevision }
            guard var step = history.next(direction) else { return nil }
            let left = step.edits(direction == .undo ? .redo : .undo)
            let target = Self.applying(step.edits(direction), to: snapshot.documents)
            step.moved = places.moves(in: target, from: Self.applying(left, to: snapshot.documents)) { path in
                path.hasPrefix("/") || target[path] != nil || snapshot.resources[path] != nil && !leaving.contains(path)
            }
            // The step may be from before the book had its id, which stays.
            let untouched = left.allSatisfy { path, edit in
                guard case .write(let bytes) = edit else { return snapshot.documents[path] == nil }
                return snapshot.documents[path] == bytes || path == BookPath.project && snapshot.documents[path] == keepingID(bytes)
            }
            // What an import copied into the book stays listed, as its file stays in the folder.
            let unlists = direction == .undo && !step.takesSourcesBack && !step.undo.keys.filter(BookPath.manifests.contains).isEmpty
                && !BookFormat.sources(snapshot.documents).isSubset(of: BookFormat.sources(target))
            let change = untouched && !unlists && step.moved.isEmpty ? BookChange(edits: step.edits(direction), label: step.label)
                : try await replay(step, direction, context)
            let name = (direction == .undo ? "Undo " : "Redo ") + step.label
            return try commit(change, taking: true, returning: step.state(direction), recordedAs: name) { history, _ in
                history.move(direction)
                if direction == .undo { bringBack(step.dropped) } else { drop(step.dropped) }
            }
        }
    }

    private func replay(_ step: BookStep, _ direction: BookStep.Direction, _ context: RulesContext) async throws -> BookChange {
        let (rules, snapshot) = (self.rules, self.snapshot)
        return try await ask { try await rules.replay(step, direction, on: snapshot, context: context) }
    }

    private static func applying(_ edits: [String: FileEdit], to documents: [String: Data]) -> [String: Data] {
        edits.reduce(into: documents) { result, edit in
            if case .write(let bytes) = edit.value { result[edit.key] = bytes } else { result[edit.key] = nil }
        }
    }

    public enum Version: Sendable { case saved, opened }

    /// Goes back to the book as it is on disk, or as it was when it was opened, as a step of Undo. nil when it is that way
    /// already. From the opened book the rules decide what stays (`BookRules.replay`): photos added since stay listed.
    public func revert(to version: Version, context: RulesContext = RulesContext()) async throws -> BookCommit? {
        try await converted()
        // What is saved is known only when no save is under way.
        guard version == .saved else { return try await reverting(to: version, context) }
        return try await withFiles { try await reverting(to: version, context) }
    }

    private func reverting(to version: Version, _ context: RulesContext) async throws -> BookCommit? {
        return try await editing {
            if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
            let target = version == .saved ? disk.documents : opened
            let paths = changes(from: snapshot.documents, to: target)
            guard !paths.isEmpty else { return nil }
            func edits(_ documents: [String: Data]) -> [String: FileEdit] {
                Dictionary(uniqueKeysWithValues: paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) })
            }
            var step = BookStep(label: version == .saved ? "Revert to Saved" : "Revert to Last Opened", undo: edits(target), redo: edits(snapshot.documents))
            // On disk the sources are where the book there says.
            if version == .opened { step.moved = places.moves(in: target, from: nil) { _ in false } }
            let change = version == .saved ? BookChange(edits: step.undo, label: step.label) : try await replay(step, .undo, context)
            return try commit(change) { history, step in history.record(step) }
        }
    }

    /// `returning`: what the rules had for the book a step of Undo leads back to.
    /// `recordedAs`: the name in the history of saves, if it is another than the step's.
    private func commit(_ change: BookChange, taking: Bool = false, returning: RulesState? = nil, origin: BookCheckpoint.Origin = .app, recordedAs name: String? = nil,
                        _ remember: (inout BookHistory, BookStep) -> Void) throws -> BookCommit {
        // Legacy manifests came from outside after `converted` had looked.
        guard !(converts && isLegacy) else { throw BookError.staleRevision }
        let before = snapshot
        var documents = before.documents
        var undo: [String: FileEdit] = [:], redo: [String: FileEdit] = [:]
        for (path, edit) in change.edits {
            var bytes: Data?
            if case .write(let data) = edit { bytes = data }
            if path == BookPath.project { bytes = bytes.map(keepingID) }
            guard bytes != documents[path] else { continue }
            try check(path, bytes)
            undo[path] = documents[path].map(FileEdit.write) ?? .remove
            redo[path] = bytes.map(FileEdit.write) ?? .remove
            documents[path] = bytes
        }
        if !BookPath.manifests.isDisjoint(with: redo.keys) {
            do { try BookFormat.check(documents) } catch { throw BookError.invalidChange(error.localizedDescription) }
        }
        try checkNames(redo.keys.filter { before.documents[$0] == nil }, in: documents)
        if !redo.isEmpty {
            documents[BookPath.project] = documents[BookPath.project].map(keepingID)
            // The rules' state is of the book they returned: not of one that the session gave its id.
            var state: (any Sendable)?
            if let returned = change.rulesState, Self.applying(change.edits, to: before.documents) == documents { state = returned }
            if state == nil, let returning, returning.documents == documents { state = returning.value }
            let wasLegacy = isLegacy
            publish(documents, before.resources, state)
            // The rules write no older format than they are given.
            if !wasLegacy { format = (snapshot.revision, false) }
            if !change.undoable { places.moved(from: before.documents, to: documents) }
        }
        // Undo and Redo are taken even if the book is that way already.
        if taking || !redo.isEmpty {
            var step = BookStep(label: String(change.label.prefix(160)), undo: undo, redo: redo)
            (step.before, step.after) = (RulesState(before), RulesState(snapshot))
            step.takesSourcesBack = change.takesSourcesBack
            remember(&history, step)
        }
        var checkpoint: BookCheckpoint?
        if !BookPath.manifests.isDisjoint(with: Self.differing(before.documents, snapshot.documents)) {
            checkpoint = BookCheckpoint(name ?? change.label, origin, before: before, after: snapshot, digest: digest)
            unrecorded.append(checkpoint!)
            if unrecorded.count > Self.maximumUnrecorded { unrecorded.removeFirst() }
        }
        // The edit may have ended a conflict.
        if !redo.isEmpty, let outside { reconcile(outside.found, outside.change.problem) }
        changed(edited: !redo.isEmpty)
        return committed(before, redo.keys.sorted(), change.reply, checkpoint: checkpoint?.id)
    }

    /// After `changed`, which counts the state.
    private func committed(_ before: BookSnapshot, _ paths: [String], _ reply: Data? = nil, checkpoint: String? = nil) -> BookCommit {
        BookCommit(before: before, snapshot: snapshot, paths: paths, reply: reply, history: history.state, number: updateReport.number, checkpoint: checkpoint)
    }

    /// The `bookId` is not the rules' to change, nor Undo's, nor another program's while the book is open: the state on
    /// this Mac belongs to it.
    func keepingID(_ project: Data) -> Data {
        guard let bookID else { return project }
        if let known = kept.last(where: { $0.id == bookID && $0.project == project }) { return known.result }
        let result = BookFormat.with(id: bookID, project)
        kept.append((bookID, project, result))
        if kept.count > 4 { kept.removeFirst() }
        return result
    }
    /// The last answers: the same few versions are compared again and again, and each takes reading the whole file.
    private var kept: [(id: String, project: Data, result: Data)] = []

    /// After `bookID` changed: edits that wait for a save get the new one. `always`: also when nothing waits; `write(savingID:)` saves it then.
    private func renewID(always: Bool = false) {
        guard always || !unsaved.isEmpty, let project = snapshot.documents[BookPath.project], keepingID(project) != project else { return }
        var documents = snapshot.documents
        documents[BookPath.project] = keepingID(project)
        publish(documents, snapshot.resources)
        say(.reloaded(snapshot.revision, paths: [BookPath.project]))
    }

    private func check(_ path: String, _ bytes: Data?) throws {
        guard BookPath.isDocument(path) else { throw BookError.invalidChange("The rules may not write \(path).") }
        guard bytes != nil || !BookPath.manifests.contains(path) else { throw BookError.invalidChange("A book cannot be without \(path).") }
        guard (bytes?.count ?? 0) <= BookPath.maximumSize(path) else { throw BookError.invalidChange("\(path) is too large.") }
    }

    /// Refuses names that a volume which ignores case would take for one another, or for a folder. A text whose own name
    /// only changes its case is no such thing.
    private func checkNames(_ added: [String], in documents: [String: Data]) throws {
        guard !added.isEmpty else { return }
        let files = Array(documents.keys) + Array(snapshot.resources.keys)
        let byName = Dictionary(grouping: files, by: BookPath.folded)
        let folders = Dictionary(grouping: Set((files + Array(snapshot.documents.keys)).flatMap(BookPath.folders)), by: BookPath.folded)
        for path in added {
            let folded = BookPath.folded(path)
            var other: String? = byName[folded]?.first { $0 != path }
            if other == nil { other = folders[folded]?.first }
            for parent in BookPath.folders(of: path) where other == nil {
                let name = BookPath.folded(parent)
                other = byName[name]?.first ?? folders[name]?.first { $0 != parent }
            }
            if let other {
                throw BookError.invalidChange("The book cannot have both \(path) and \(other).")
            }
        }
    }

    /// Whoever calls this calls `changed` before anybody else gets a turn of the actor.
    func publish(_ documents: [String: Data], _ resources: [String: FileStamp], _ rulesState: (any Sendable)? = nil) {
        let paths = Self.differing(documents, snapshot.documents).union(Self.differing(resources, snapshot.resources))
        untold = (untold?.before ?? snapshot, paths.union(untold?.paths ?? []))
        if !paths.isDisjoint(with: BookPath.manifests) { places.follow(documents) }
        snapshot = BookSnapshot(revision: .next(), folder: snapshot.folder, bookID: bookID, documents: documents, resources: resources, rulesState: rulesState)
    }
    private var places = SourcePlaces()


    // MARK: - Saving

    private var hasUnsavedEdits: Bool {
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

    private func hold(_ holds: Bool) {
        guard holds != holdsProcess else { return }
        holdsProcess = holds
        saving.holdsProcess(holds)
    }

    /// The pause after the last edit; the longest wait since the first; and the wait after a failure, instead of both.
    private var pause: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    /// A save of the session's own waits for its turn. It will write whatever is there by then.
    private var queued = false

    private func schedule(_ edited: Bool) {
        // The end of a save, also of one that still waits for its turn, a decision and the return of the folder come here again.
        guard saving.automatic, access == .edit, !closed, closing == 0, hasUnsavedEdits, !queued, writing == nil, outside == nil, !lost else {
            return unschedule()
        }
        guard failures == 0 else {
            for timer in [pause, limit] { timer?.cancel() }
            (pause, limit) = (nil, nil)
            if retry == nil, let last = saving.retries.last { retry = after(failures <= saving.retries.count ? saving.retries[failures - 1] : last) }
            return
        }
        if edited || pause == nil {
            pause?.cancel()
            pause = after(saving.pause)
        }
        if limit == nil { limit = after(saving.longest) }
    }

    private func unschedule() {
        for timer in [pause, limit, retry] { timer?.cancel() }
        (pause, limit, retry) = (nil, nil, nil)
    }

    private func after(_ seconds: TimeInterval) -> Task<Void, Never> {
        Task { [weak self, end = saving.timer(seconds)] in
            do { try await end() } catch { return }
            guard !Task.isCancelled else { return }
            await self?.due()
        }
    }

    private func due() {
        unschedule()
        guard !queued, !closed else { return }
        queued = true
        // Its own task: the timer's may be cancelled by the next edit.
        Task { await saveByItself() }
    }

    private func saveByItself() async {
        await files.enter()
        defer { files.end() }
        queued = false
        guard !closed, outside == nil, !lost, hasUnsavedEdits else { return changed() }
        do { _ = try await write() } catch { tell(error) }
    }

    /// Says why a save failed, if no caller hears it, it is still so and was not said. `look` tells of conflicts and the like.
    private func tell(_ error: Error) {
        guard !closed, let error = error as? BookError, error == saveProblem, error != lastFailure, error.kind != reported else { return }
        reported = error.kind
        say(.saveFailed(error))
    }

    /// A caller was told why its save failed.
    func told(_ error: Error) {
        if let error = error as? BookError, error == saveProblem { reported = error.kind }
    }

    /// Saves now, with every edit asked for before, and returns when the disk has them: for the document's own save, before
    /// the book is handed to another process. Returns the revision that is safe, and the date of the folder. When it throws,
    /// the edits are still in memory, the session goes on trying, and the book on disk is the one before, except after
    /// `.saveInterrupted`.
    ///
    /// After `limit` seconds it throws `stillSaving`; the save itself goes on, and `events` says if it fails.
    @discardableResult
    public func save(within limit: TimeInterval? = nil) async throws -> BookSaved {
        guard !closed else { throw BookError.closed }
        guard access == .edit else { throw BookError.readOnly }
        let alarm = limit.map(alarm)
        defer { alarm?.cancel() }
        do { return try await bounded(alarm) { try await self.saveNow() } } catch {
            told(error)
            throw error
        }
    }

    private func saveNow() async throws -> BookSaved {
        await editsAskedFor()
        return try await withFiles { BookSaved(revision: try await write(), folderModified: folderModified) }
    }

    /// Ends after `limit` seconds.
    private func alarm(_ limit: TimeInterval) -> Task<Void, Error> {
        Task { [end = saving.timer(limit)] in try await end() }
    }

    /// Runs in a task of its own, so that a caller who is cancelled or gives up, when `alarm` ends, does not stop a save half-way. The
    /// error of a save that nobody waits for any more is told as an event.
    private func bounded<Answer: Sendable>(_ alarm: Task<Void, Error>?, _ work: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task { try await work() }
        guard let alarm else { return try await task.value }
        let call = RulesCall<Answer>()
        Task {
            let result = await task.result
            if !call.end(result), case .failure(let error) = result { tell(error) }
        }
        Task {
            // Else it was cancelled, as nobody waits any more.
            if case .success = await alarm.result { call.end(.failure(BookError.stillSaving)) }
        }
        return try await call.answer()
    }

    /// One save, with what follows from it. Needs a turn in `files`. Throws a `BookError`.
    /// `savingID`: also when nothing but the id is lacking on the disk.
    func write(savingID: Bool = false) async throws -> BookRevision {
        do {
            let saved = try await replaceFiles(savingID: savingID)
            (saveProblem, failures, reported) = (nil, 0, nil)
            if !imports.isEmpty {
                let manifests = BookPath.manifests.compactMap { disk.documents[$0] }
                imports.removeAll { $0.settled(manifests) }
            }
            changed()
            return saved
        } catch {
            var failure = BookError.saving(error, snapshot.folder.lastPathComponent)
            let handle = self.handle
            do { _ = try await offMain { try handle.currentURL() } } catch BookError.missing { failure = .missing } catch {}
            if closed { failure = .closed }
            switch failure {
            case .unresolvedConflict, .closed: break
            case .missing: await look()
            default:
                saveProblem = failure
                failures += 1
            }
            changed()
            throw failure
        }
    }

    private func replaceFiles(savingID: Bool) async throws -> BookRevision {
        // A second time only when what stood in the way turned out to be nothing.
        for attempt in 1... {
            if pull != nil { try await finishPull() }
            // What became of the book while its folder was away is not known.
            let wasLost = lost
            let (state, probe, folder, coordination) = (self.state!, self.probe, try await locate(), self.coordination)
            let (isInterrupted, touched, way) = (interrupted != nil, interruptedPaths, self.way)
            // Also the record of a finished save that could not be removed.
            let found = try await telling { told in
                try await offMain { () -> BookDisk? in
                    guard try isInterrupted || PendingSave.find(state: state) != nil else { return nil }
                    return try coordination.write(folder) { url in
                        let saver = BookSaver(folder: url.path, state: state, way: way, probe: probe, found: told)
                        try saver.recover()
                        try saver.flush(touched.sorted())
                        return try BookDisk.read(url)
                    }
                }
            }
            if let found, let target = interrupted {
                takeInterrupted(found)
                durable = disk.documents == target.documents ? target.revision : nil
                (interrupted, interruptedPaths) = (nil, [])
            }
            if found != nil || wasLost {
                await look()
                if let lastFailure { throw lastFailure }
            }
            if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
            // Abandoned before anything was written: then nothing is.
            guard !closed else { throw BookError.closed }
            // From here to its end the save is of this snapshot, whatever is edited meanwhile.
            let target = snapshot
            let edits = unrecorded.last?.id
            let changes = savingID && disk.documents[BookPath.project] != target.documents[BookPath.project] ? unsaved.union([BookPath.project]) : unsaved
            guard !changes.isEmpty else {
                await writeHistory(upTo: edits)
                return target.revision
            }
            await clearSign()
            // The manifests are one thing: neither is saved beside a version of the other the session has not seen.
            let gainsID = disk.documents[BookPath.project] != target.documents[BookPath.project]
            let paths = changes.isDisjoint(with: BookPath.manifests) && !gainsID ? changes : changes.union(BookPath.manifests)
            let replaced = paths.map { FileChange(path: $0, before: disk.documents[$0], after: target.documents[$0]) }
            writing = target
            changed()
            do {
                let (late, modified) = try await telling { told in
                    try await offMain {
                        try coordination.write(folder) { url in
                            let late = try BookSaver(folder: url.path, state: state, way: way, probe: probe, found: told).save(replaced)
                            return (late, try? BookFiles.modified(url.path))
                        }
                    }
                }
                (writing, folderModified) = (nil, modified)
                let before = disk.documents
                disk.documents = target.documents
                if !late.isEmpty {
                    // Theirs is in place again, made from the version before this save: a conflict, which `look` finds.
                    for path in late { disk.documents[path] = before[path] }
                    throw BookError.changedOutside(late)
                }
                durable = target.revision
                changed()
                await writeHistory(upTo: edits)
                await noteHome()
                await writePictureFacts()
                try? await offMain { try probe(.noted) }
                return target.revision
            } catch BookError.changedOutside(let paths) {
                writing = nil
                await look()
                if let lastFailure { throw lastFailure }
                if outside == nil && attempt == 3 { throw BookError.changedOutside(paths) }
            } catch {
                writing = nil
                if case .saveInterrupted? = error as? BookError {
                    (interrupted, interruptedPaths) = (target, Set(replaced.filter { $0.before != $0.after }.map(\.path)))
                }
                throw error
            }
        }
        fatalError("unreachable")
    }

    /// Tells what the saver did besides, also when it fails.
    private func telling<T>(_ body: (BookSaver.Found) async throws -> T) async throws -> T {
        let told = BookSaver.Found()
        defer {
            for notice in told.all { say(.notice(notice)) }
            // What a pull kept was written down for the next opening, in case this one does not get to say it.
            if !told.all.isEmpty, let state { KeptFiles.forget(state) }
        }
        return try await body(told)
    }

    /// What an interrupted save has put in place is ours. Whatever else is there, `reconcile` compares with what was there before.
    private func takeInterrupted(_ found: BookDisk) {
        guard let target = interrupted else { return }
        for path in interruptedPaths where found.documents[path] == target.documents[path] { disk.documents[path] = target.documents[path] }
    }

    // MARK: - The history of saves

    /// Writes down the edits up to `last`, which are on disk now or were taken back there. Needs a turn in `files`. **Only after the save**: an edit in the history
    /// counts as made, so an agent that asks for it again is told so. A crash in between leaves an edit without its line; asked for again, it is refused as chosen
    /// against an older book. What cannot be written is tried again with the next save; the book is safe all the same.
    private func writeHistory(upTo last: String?) async {
        guard let last, let end = unrecorded.lastIndex(where: { $0.id == last }), let state else { return }
        for index in 0...end { unrecorded[index].isSaved = true }
        let edits = Array(unrecorded[0...end]), early = isLegacy ? snapshot.folder.path + "/.imageflow/history" : nil
        guard (try? await offMain { try SaveLedger(state: state, legacyFolder: early).append(BookCheckpoint.lines(edits)) }) != nil else { return }
        // Edits made meanwhile may have pushed out the first of them.
        unrecorded.removeAll { one in edits.contains { $0.id == one.id } }
    }

    /// Takes edits that are not on disk out of the history of saves: the version on disk is used instead. One that Undo brought back and that has been saved since stays.
    private func drop(_ edits: [BookCheckpoint]) {
        let gone = Set(unrecorded.filter { !$0.isSaved }.map(\.id)).intersection(edits.map(\.id))
        discarded.formUnion(gone)
        unrecorded.removeAll { gone.contains($0.id) }
    }
    /// They are in the book again, which the next save writes.
    private func bringBack(_ edits: [BookCheckpoint]) {
        let back = edits.filter { discarded.remove($0.id) != nil }
        unrecorded = (unrecorded + back).suffix(Self.maximumUnrecorded)
    }

    /// What became of an edit that `BookCommit.checkpoint` names.
    public enum EditFate: Sendable {
        /// The history on disk has it, or has had it.
        case recorded
        case waiting
        /// The user took the version on disk instead (`resolve`) before it was saved. Undo of that brings it back.
        case discarded
    }
    public func fate(of checkpoint: String) -> EditFate {
        if discarded.contains(checkpoint) { return .discarded }
        return unrecorded.contains { $0.id == checkpoint } ? .waiting : .recorded
    }

    /// The saves of this book that the history on this Mac still holds. Throws when it cannot be read; none is no error.
    public func savedHistory() async throws -> SavedHistory {
        try await withFiles {
            let (state, folder, locations) = (self.state, snapshot.folder.path, self.locations)
            return try await offMain {
                let lines = try state?.bytes(SaveLedger.name) ?? locations.former?.book(at: folder, locations).ledger(of: folder)
                func digest(_ name: String) -> String? { (try? BookFiles.read(folder + "/" + name, maximum: BookPath.maximumSize(name))).map(BookFiles.digest) }
                return SavedHistory(lines: lines ?? Data(), project: digest(BookPath.project), photos: digest(BookPath.photos))
            }
        }
    }

    // MARK: - Closing

    /// Saves what is unsaved and gives the book free. Edits that wait in an `EditQueue` are carried out first (`waitBeforeClosing`). Then edits
    /// are refused, and one the rules are still computing is given up. If the edits are not safe after `limit` seconds, or cannot be saved, the book stays open and says why, and
    /// takes edits again: nothing is dropped without `abandon`. That holds also without edits, if the book in memory may be the only good
    /// one (`BookDurability.hasUnsavedEdits`).
    ///
    /// A book with nothing to lose does not wait for the disk, the rules or other programs. It is `closed` whatever they do.
    @discardableResult
    public func close(within limit: TimeInterval = 10) async -> BookCloseResult {
        let alarm = alarm(limit)
        defer { alarm.cancel() }
        if let problem = await refuseEditsAndSave(alarm) { return .notSaved(problem) }
        return await conclude(alarm)
    }

    /// The first half of `close`, for closing several books, or none of them: refuses edits and saves, but keeps the book open and locked. nil when it
    /// is ready for `finish`; `resume` takes edits again. Otherwise the reason, as `close` has it, and the book goes on as before.
    public func prepareToClose(within limit: TimeInterval = 10) async -> BookError? {
        let alarm = alarm(limit)
        defer { alarm.cancel() }
        if let problem = await refuseEditsAndSave(alarm) { return problem }
        guard !closed else { return nil }
        if isPrepared { closing -= 1 } else { isPrepared = true }
        return nil
    }

    /// Takes edits again after `prepareToClose`. Does nothing otherwise.
    public func resume() {
        guard isPrepared, !closed else { return }
        isPrepared = false
        closing -= 1
        changed(edited: true)
    }

    /// The second half of `close`, after `prepareToClose`. If the book in memory has become the only good one since, or without the first half, it is
    /// the whole of `close`; after `notSaved` a book that was prepared still is.
    public func finish(within limit: TimeInterval = 10) async -> BookCloseResult {
        guard closed || isPrepared && !shown.hasUnsavedEdits else { return await close(within: limit) }
        let alarm = alarm(limit)
        defer { alarm.cancel() }
        return await conclude(alarm)
    }

    /// Edits are refused from here on, unless this returns why the book has to stay open.
    private func refuseEditsAndSave(_ alarm: Task<Void, Error>) async -> BookError? {
        guard !closed else { return nil }
        do { try await drain(alarm) } catch { return closed ? nil : .stillEditing }
        guard !closed else { return nil }
        closing += 1
        for call in calls.values where call.forEdit { call.end(BookError.closed) }
        do { try await bounded(alarm) { try await self.saveLast() } } catch {
            closing -= 1
            guard !closed else { return nil }
            told(error)
            changed(edited: true)
            // Also for a caller who was cancelled.
            return error as? BookError ?? .stillSaving
        }
        return nil
    }

    /// `wait` returns when the edits asked for before it was called have been carried out or refused. Whoever keeps edits in a queue in front of the
    /// session says so here, so that closing the book, or all books, does not refuse edits the user has already made. Those that arrive later meet
    /// a closing book: `takesEdits` says what becomes of it.
    public nonisolated func waitBeforeClosing(for wait: @escaping @Sendable () async -> Void) { queues.add(wait) }

    /// Returns when the book takes edits: at once, unless it is being closed or prepared for it. False when it is closed.
    public func takesEdits() async -> Bool {
        while closing > 0, !closed { await withCheckedContinuation { atTheDoor.append($0) } }
        return !closed
    }
    private func letIn() {
        for one in atTheDoor { one.resume() }
        atTheDoor = []
    }

    /// Waits for the edits in the queues. Not if somebody else is closing the book already: those edits wait for the outcome themselves.
    private func drain(_ alarm: Task<Void, Error>) async throws {
        let waits = queues.all
        guard closing == 0, !waits.isEmpty else { return }
        let (id, call) = (UUID(), RulesCall<Void>())
        draining[id] = call
        defer { draining[id] = nil }
        Task {
            for wait in waits { await wait() }
            call.end(.success(()))
        }
        Task { if case .success = await alarm.result { call.end(.failure(BookError.stillEditing)) } }
        try await call.answer()
    }

    private func conclude(_ alarm: Task<Void, Error>) async -> BookCloseResult {
        shut()
        try? await bounded(alarm) { [ending] in await ending?.value }
        return dropped ? .abandoned : .closed
    }

    private func saveLast() async throws {
        await editsAskedFor()
        guard !closed else { throw BookError.closed }
        if shown.hasUnsavedEdits {
            return try await withFiles { if shown.hasUnsavedEdits { _ = try await write() } }
        }
        guard access == .edit else { return }
        // The system may not have told yet that the folder was deleted.
        let (handle, identity, last) = (self.handle, self.identity, snapshot.folder.path)
        let isGone = await isGone(handle, identity, last)
        if isGone {
            Task { await checkOutside() }
            throw BookError.missing
        }
    }

    /// Whether the folder is known not to be there. A disk that does not answer within a second says nothing.
    private func isGone(_ handle: FolderHandle, _ identity: FolderIdentity, _ last: String) async -> Bool {
        let answer = try? await RulesCall<Bool>.answer(within: 1) {
            try await offMain {
                do { _ = try handle.currentURL() } catch BookError.missing {
                    if case .at = try identity.place(lastSeen: last) { return false }
                    return true
                }
                return false
            }
        }
        return answer ?? false
    }

    /// Gives the book free without saving. A save that has begun is not cut short: until it ends, at most `limit` seconds, this
    /// waits, and the book stays locked for other sessions also after that.
    public func abandon(within limit: TimeInterval = 10) async {
        if !closed { dropped = shown.hasUnsavedEdits }
        shut()
        let alarm = alarm(limit)
        defer { alarm.cancel() }
        try? await bounded(alarm) { [ending] in await ending?.value }
    }

    private func shut() {
        guard !closed else { return }
        (closed, keeper) = (true, nil)
        unschedule()
        pullRetry?.cancel()
        for call in calls.values { call.end(BookError.closed) }
        for call in draining.values { call.end(.success(())) }
        letIn()
        coordination.waits.end()
        openEdits.giveUp()
        ending = Task { await end() }
    }

    private func end() async {
        await files.enter()
        defer { files.end() }
        // A save that was under way may have written everything.
        if dropped { dropped = hasUnsavedEdits || lost || outside != nil }
        // Edits that were taken back before they were saved left nothing to save, but are in the history. Those that are dropped are not.
        let isWhole = !hasUnsavedEdits && !lost && outside == nil
        await writeHistory(upTo: isWhole ? unrecorded.last?.id : unrecorded.last(where: \.isSaved)?.id)
        await clearSign()
        await noteHome()
        await lookAtNames()
        #if os(macOS)
        watcher = nil
        #endif
        lock = nil
        acrossApps = nil
        handle.close()
        hold(false)
        LiveSessions.shared.remove(self)
        report.end()
        durabilityReport.end()
        updateReport.end()
    }

    /// The last look at the names a save has used: nobody looks after the save on closing. What it keeps is told by the next opening, too (`KeptFiles`), as the app may be
    /// gone before the user can be told. Not coordinated, as closing waits for nobody and these names are the store's own.
    private func lookAtNames() async {
        guard access == .edit, let state, pull == nil, let folder = try? await locateIfThere() else { return }
        let kept = try? await offMain { () -> [BookNotice] in
            guard try BookFiles.names(in: folder.path).contains(where: { BookSaver.isUnsettled($0, in: folder.path) }) else { return [] }
            let saver = BookSaver(folder: folder.path, state: state)
            try? saver.settleNames()
            return saver.found.all
        }
        for notice in kept ?? [] { say(.notice(notice)) }
    }

    // MARK: - What is known of the pictures

    /// Keeps what was learned of pictures in the book's `assets-meta.json`, for the next opening and for other Macs: by picture, its entry there as
    /// JSON. It is no edit: the revision, Undo and what is unsaved stay as they are, and to the session its own write is no change from outside.
    ///
    /// Returns when it is written, or cannot be: then it is tried again with the next facts and after the next save, and lost when the book closes
    /// before, as is what comes while it closes. The facts are read anew then. Another program's changes of the file are kept, but
    /// for the entries of these pictures, which are newer here. nil takes an entry away. A book that is open read-only keeps none.
    public func record(pictureFacts facts: [String: Data?]) async {
        guard access == .edit, !closed else { return }
        // Anything that is no JSON object would spoil the whole file.
        pictureFacts.merge(facts.filter { $0.value.map { JSONObject($0) != nil } ?? true }) { $1 }
        await files.enter()
        defer { files.end() }
        await writePictureFacts()
    }

    /// Keeps copies of the linked texts and parameter files as they were just read (`BookMirror`), and drops those of sources that are not among `linked`.
    /// No edit either. What cannot be written now is with the next reading of that source. What the book links now keeps its copy, also when whoever calls this had not heard of it yet.
    public func record(mirror readings: [MirrorReading], linked: Set<String>) async {
        guard access == .edit, !closed else { return }
        await files.enter()
        defer { files.end() }
        guard !closed, let folder = try? await locate() else { return }
        let coordination = self.coordination, linked = linked.union(BookMirror.linked(in: snapshot.project))
        let written = try? await offMain {
            try coordination.write(folder) { url in (try BookMirror.write(readings, linked: linked, in: url.path), try? BookFiles.modified(url.path)) }
        }
        noteOwnWrite(written)
    }
    /// Takes in copies that other Macs made of linked texts and parameter files, as far as the book links them still, and says so with `BookEvent.mirror`. No edit either. Answers with the
    /// keys of those that are here now. One that is refused, as the copy here is another one by now, is not among them.
    @discardableResult
    public func take(mirror copies: [MirrorCopy]) async throws -> Set<String> {
        guard access == .edit, !closed, !copies.isEmpty else { return [] }
        await files.enter()
        defer { files.end() }
        guard !closed else { return [] }
        let folder = try await locate(), coordination = self.coordination, linked = BookMirror.linked(in: snapshot.project)
        let wanted = copies.filter { linked.contains($0.key) }, probe = BookMirror.probe
        let written = try await offMain {
            try BookMirror.$probe.carrying(probe) { try coordination.write(folder) { url in (try BookMirror.take(wanted, in: url.path), try? BookFiles.modified(url.path)) } }
        }
        noteOwnWrite((!written.0.isEmpty, written.1))
        if !written.0.isEmpty { say(.mirror(written.0)) }
        return written.0
    }
    /// Puts files into `template/`, `photos/` or `files/`, which are no edit and have no undo. The session looks at the folder only when `write` is done, so whoever
    /// follows the book hears of one change. `write` is given the book's folder; it should only rename what was prepared before, since a save waits for it.
    public func replaceResources(_ write: @escaping @Sendable (URL) throws -> Void) async throws { try await replaceResources(if: nil, write) }
    /// `isWanted` is asked when nothing else changes the folder or the book any more, until `write` is done.
    private func replaceResources(if isWanted: (() -> Bool)?, _ write: @escaping @Sendable (URL) throws -> Void) async throws {
        guard access == .edit else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        await files.enter()
        defer { files.end() }
        guard !closed else { throw BookError.closed }
        if let pull { throw pull.problem }
        let folder = try await locate(), coordination = self.coordination
        do {
            if isWanted != nil { await edits.enter() }
            defer { if isWanted != nil { edits.end() } }
            if let isWanted { guard !closed, isWanted() else { return } }
            try await offMain { try coordination.write(folder) { url in try write(url) } }
        } catch {
            // It may have done a part.
            await look()
            throw error
        }
        await look()
    }

    /// Copies files into the book under new names, as `replaceResources` puts files there. The book does not list them yet: that is for the edit that follows, and
    /// `takeOut` is for the case that it is refused. Undo of that edit leaves the files where they are, for Redo.
    /// `copied` is told, on some thread, how many of them there are so far. `isWanted` is asked before each: when it says no, none is there and this throws `CancellationError`.
    public func copyIn(_ files: [FileToCopy], copied: @escaping @Sendable (Int) -> Void = { _ in }, isWanted: @escaping @Sendable () -> Bool = { true }) async throws {
        guard access == .edit, let state else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        guard !files.isEmpty else { return }
        let folder = snapshot.folder.path, probe = BookImport.whileCopying
        let own = try await offMain { try BookImport.$whileCopying.carrying(probe) { try BookImport.staged(files, in: folder, state, copied: copied, isWanted: isWanted) } }
        do { try await replaceResources { try own.moveIn($0.path) } } catch {
            try? await offMain { own.takeBack(in: folder) }
            throw error
        }
        imports.append(own)
    }
    /// Takes away files that `copyIn` has just put there, which nothing lists.
    public func takeOut(_ files: [FileToCopy]) async {
        let listed = snapshot.documents.filter { BookPath.manifests.contains($0.key) }.values
        guard let own = imports.last(where: { $0.has(files) }), !own.isListed(in: Array(listed)) else { return }
        imports.removeAll { $0.has(files) }
        try? await replaceResources { own.takeBack(in: $0.path) }
    }

    /// Whether the copies that `copyIn` made of these files are what the originals hold now. False if that cannot be told.
    public func areCurrent(_ files: [FileToCopy]) async -> Bool {
        let folder = snapshot.folder.path
        return (try? await offMain {
            try files.allSatisfy { try BookFiles.read($0.original, maximum: .max) == BookFiles.read(folder + "/" + $0.path, maximum: .max) }
        }) ?? false
    }

    /// What keeps a file of the folder: the book as it is, on disk and when it was opened, what Undo and Redo can bring back, and copies that the book does not list yet.
    /// nil while it is not settled what the book is.
    private func filesInUse() -> (manifests: [Data], paths: Set<String>)? {
        guard !closed, pull == nil, outside == nil, writing == nil, interrupted == nil else { return nil }
        let steps = history.reachable, listed = [snapshot.documents, disk.documents, opened].flatMap { documents in BookPath.manifests.compactMap { documents[$0] } }
        // Revert to Last Opened looks for a source where it was last, which can be another place than when the book was opened.
        return (listed + steps.manifests, steps.paths.union(imports.flatMap(\.paths)).union(leaving).union(places.all.values))
    }
    /// The files that the book does not use any more, the largest first; none while that cannot be told.
    public func unusedFiles() async -> [UnusedFile] {
        guard access == .edit else { return [] }
        await files.enter()
        defer { files.end() }
        guard let used = filesInUse() else { return [] }
        let folder = snapshot.folder.path
        return (try? await offMain { try UnusedFile.find(in: folder, manifests: used.manifests, used: used.paths) }) ?? []
    }
    /// Gives those that are still unused, and as they were listed, to `trash`, which moves a file to the Trash. It is looked again while no edit is made and nothing is saved.
    /// No step of Undo: they are in the Trash.
    public func remove(unused listed: [UnusedFile], trash: @escaping @Sendable (URL) throws -> Void) async throws -> UnusedFile.Removed {
        guard access == .edit else { throw BookError.notWritable(snapshot.folder.lastPathComponent) }
        await files.enter()
        defer { files.end() }
        guard !closed else { throw BookError.closed }
        if let pull { throw pull.problem }
        let folder = try await locate().path
        await edits.enter()
        let removed: UnusedFile.Removed
        do {
            defer { edits.end() }
            guard let used = filesInUse() else { throw BookError.invalidChange("The book is being changed. Try again in a moment.") }
            removed = try await offMain { try UnusedFile.remove(listed, in: folder, manifests: used.manifests, used: used.paths, trash: trash) }
        }
        await look()
        return removed
    }

    /// A file in `files/` and the copy of it under another name, as both were when it was made.
    public struct SecondName: Sendable { let old: String, new: String, digest: String }

    /// Gives a file in `files/` a second name, where the book is to look for it from the next edit on. The file keeps the first one, too, so whichever of the two books is on disk
    /// finds it. `drop` takes the first away when the book is saved, or the second if the edit is not made. After a crash both may be there, as a copy may be that no list names.
    /// Names that are one to the volume, as they differ only in case, are exchanged at once, and the answer is nil.
    @discardableResult
    public func duplicate(resource path: String, as name: String) async throws -> SecondName? {
        guard BookPath.resourceFolders.contains(where: { path.hasPrefix($0 + "/") && name.hasPrefix($0 + "/") }) else { throw BookError.invalidChange("These files cannot be renamed.") }
        let folder = snapshot.folder.path, staged = folder + "/" + BookPath.staging()
        defer { BookFiles.remove(staged) }
        let copy = try await offMain { () -> SecondName? in
            let (file, other) = (try BookFiles.info(folder + "/" + path), try BookFiles.infoIfPresent(folder + "/" + name))
            guard BookFiles.isRegular(file) else { throw BookError.invalidChange("\(path) is no file.") }
            if let other {
                guard other.st_ino == file.st_ino, other.st_dev == file.st_dev else { throw BookFiles.failure("Renaming", name, EEXIST) }
                return nil
            }
            guard copyfile(folder + "/" + path, staged, nil, copyfile_flags_t(COPYFILE_CLONE)) == 0 else { throw BookFiles.failure("Copying", path) }
            try BookFiles.syncFile(staged)
            return SecondName(old: path, new: name, digest: try Self.digest(of: staged))
        }
        try await replaceResources { url in
            let target = url.path + "/" + name
            guard try copy == nil || BookFiles.infoIfPresent(target) == nil else { throw BookFiles.failure("Renaming", name, EEXIST) }
            let code = try BookFiles.move(copy == nil ? url.path + "/" + path : staged, target)
            guard code == 0 else { throw BookFiles.failure("Renaming", path, code) }
            try BookFiles.syncDirectory((target as NSString).deletingLastPathComponent)
        }
        return copy
    }
    private static func digest(of file: String) throws -> String { BookFiles.digest(try BookFiles.read(file, maximum: .max)) }

    public enum Name: Sendable { case old, new }
    /// Takes one of the two names away, unless this book or the one on disk lists it, or one that a volume may take for the same. A file is removed only while the other has the
    /// contents that were copied, too. If the other is gone, this one gets its name; so it does if another program has saved this one since and the other is still the copy. Else both stay.
    public func drop(_ name: Name, of file: SecondName) async {
        let (path, other) = name == .old ? (file.old, file.new) : (file.new, file.old), digest = file.digest
        defer { leaving.remove(path) }
        try? await replaceResources(if: { [self] in
            let listed = [snapshot.documents, disk.documents].flatMap { BookFormat.files($0[BookPath.project]) }
            guard !listed.map(BookPath.folded).contains(BookPath.folded(path)) else { return false }
            leaving.insert(path)
            return true
        }) { url in
            let (gone, kept) = (url.path + "/" + path, url.path + "/" + other)
            guard try BookFiles.infoIfPresent(kept) != nil else {
                _ = try BookFiles.move(gone, kept, UInt32(RENAME_EXCL))
                return
            }
            guard try Self.digest(of: kept) == digest else { return }
            if try Self.digest(of: gone) == digest { BookFiles.remove(gone) } else { _ = try BookFiles.move(gone, kept) }
        }
    }
    /// Names that `drop` takes away, until the session has looked at the folder: a step of Undo or Redo that comes before that is not to count on them.
    private var leaving: Set<String> = []

    /// Writes a linked text of this book. The caller has made sure that the book may write there. `LinkedText.write` says what is thrown.
    public func write(_ text: String, toLinked path: String, expecting expected: String) async throws {
        guard access == .edit, let state else { throw BookError.readOnly }
        let probe = LinkedText.probe
        try await offMain { try LinkedText.$probe.carrying(probe) { try LinkedText.write(text, to: path, expecting: expected, state: state) } }
    }
    /// Finishes what was being written into linked texts when the app ended. Called once the book is open.
    public func recoverLinkedTexts() async -> [LinkedText.Recovery] {
        guard access == .edit, let state else { return [] }
        return (try? await offMain { try LinkedText.recover(state) }) ?? []
    }

    /// The user chose these files outside the book for sources of it, or this folder to look for its originals in: from now on the book may read them on this Mac.
    /// It is no edit. `sourceLocations` has them, and `durability` says the same as before once more.
    /// `forgetting`: folders that it looks in no longer.
    public func approve(_ grants: [SourceGrant], lookingIn folder: String? = nil, forgetting: [String] = []) async throws {
        guard !grants.isEmpty || folder != nil || !forgetting.isEmpty else { return }
        try await locate(forgetting: forgetting) { known in
            for grant in grants { known.grant(URL(fileURLWithPath: grant.path), to: grant.key, accept: grant.accept) }
            if let folder { known.grant(folder: URL(fileURLWithPath: folder, isDirectory: true)) }
        }
    }
    /// What Photos on this Mac calls photos of the book, by their IDs. No edit either.
    public func note(photos: [String: String]) async throws {
        guard photos.contains(where: { sourceLocations.photos[$0.key] != $0.value }) else { return }
        try await locate { $0.note(photos: photos) }
    }
    private func locate(forgetting: [String] = [], _ change: @escaping @Sendable (inout SourceLocations) -> Void) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let documents = snapshot.documents
            let (allowed, known) = try await offMain {
                var allowed = try BookAllowances(state)
                var known = try Self.locationsToWrite(allowed, of: documents, state)
                change(&known)
                known.forget(folders: forgetting)
                let file = known.file()
                if file != allowed.places { try BookFiles.replace(state.path + "/" + BookClaim.places, with: file) }
                allowed.places = file
                if !forgetting.isEmpty, let approvals = allowed.approvals, let record = JSONObject(approvals) {
                    let folders = forgetting.map { "folder:" + $0 }, left = folders.contains(where: record.has) ? record.without(folders) : approvals
                    if left != approvals { try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: left) }
                    allowed.approvals = left
                }
                return (allowed, known)
            }
            guard approvals != allowed.approvals || sourceLocations != known else { return }
            (approvals, sourceLocations) = (allowed.approvals, known)
            durabilityReport.tell(shown) { $0 }
        }
    }
    /// Without what cannot be read, which only means that the user is asked for the files again.
    static func sourceLocations(_ allowed: BookAllowances, of documents: [String: Data]) -> SourceLocations {
        (try? locations(allowed, of: documents, follows: false)) ?? (try? locations(BookAllowances(approvals: allowed.approvals), of: documents, follows: false)) ?? SourceLocations()
    }

    /// The user trusts this book, or did before, and its template (with this hash) declares these sites (`TemplateTrust`). It is no edit either.
    public func trustTemplate(_ sites: [String], hash: String?) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let file = try await offMain {
                let file = TemplateTrust.adding(sites, hash: hash, to: try state.bytes(BookClaim.approvals))
                try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: file)
                return file
            }
            guard approvals != file else { return }
            approvals = file
            durabilityReport.tell(shown) { $0 }
        }
    }

    /// The user trusts the template no longer: it reaches no site, and is asked about again. Which files outside the book it may read stays.
    public func stopTrustingTemplate() async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard let state else { throw BookError.readOnly }
            let file = try await offMain { () -> Data? in
                guard let record = try state.bytes(BookClaim.approvals) else { return nil }
                let file = TemplateTrust.withoutTrust(record)
                if file != record { try BookFiles.replace(state.path + "/" + BookClaim.approvals, with: file) }
                return file
            }
            guard approvals != file else { return }
            approvals = file
            durabilityReport.tell(shown) { $0 }
        }
    }

    /// So that AppKit takes it for no other program's.
    private func noteOwnWrite(_ written: (isChanged: Bool, modified: Date?)?) {
        guard let written, written.isChanged, !closed else { return }
        folderModified = written.modified
        durabilityReport.tell(shown) { $0 }
    }

    /// Needs a turn in `files`.
    private func writePictureFacts() async {
        let facts = pictureFacts
        guard !facts.isEmpty, !closed, let folder = try? await locate() else { return }
        let coordination = self.coordination
        let written = try? await offMain {
            try coordination.write(folder) { url in (try PictureFactsFile.write(facts, in: url.path), try? BookFiles.modified(url.path)) }
        }
        guard written != nil else { return }
        // Those that came meanwhile have a turn of their own.
        pictureFacts = pictureFacts.filter { facts[$0.key] != $0.value }
        noteOwnWrite(written)
    }

    // MARK: - Moves and copies

    /// The document was told that the book is at `url` now (after Rename or Move To in the title bar, say). On the same
    /// disk the session follows by itself; this only makes it do so at once. On another disk the folder is a new one, and
    /// is taken for the book if the old one is gone and it holds what the session last read or wrote. State and unsaved
    /// edits stay.
    ///
    /// Throws `mayReturn` when the old folder's disk is only not connected (or is exFAT or FAT, which cannot tell a moved folder
    /// from a deleted one): then it may be a copy, so the app asks the user and calls again with `confirmed`. The old folder,
    /// if it comes back, is a copy then.
    public func moved(to url: URL, confirmed: Bool = false) async throws {
        try await withFiles { try await follow(to: url, confirmed) }
        changed()
    }

    private func follow(to url: URL, _ confirmed: Bool) async throws {
        if let pull { throw pull.problem }
        let place = try await offMain { URL(fileURLWithPath: try BookFiles.realPath(url.path), isDirectory: true) }
        if let folder = try await locateIfThere() {
            guard folder.path == place.path else { throw BookError.stillThere(folder) }
            return
        }
        guard interrupted == nil else { throw BookError.saveInterrupted("The book cannot be moved to another disk before that.") }
        let (coordination, old, last, locations, isWriter) = (self.coordination, identity, snapshot.folder, self.locations, acrossApps != nil)
        let (handle, identity, found, held) = try await offMain {
            if !confirmed, case .unknown = try old.place(lastSeen: last.path) { throw BookError.mayReturn(last) }
            // Another folder, so another lock across the apps: the old one goes when this one is held.
            let identity = try FolderIdentity(place.path), held = isWriter ? try FolderLock(identity, locations) : nil
            let (handle, found) = (try FolderHandle(place), try coordination.read(place) { try BookDisk.read($0) })
            // Still the one that is locked.
            guard try FolderIdentity(place.path).isSameFolder(identity) else { throw BookError.busy }
            return (handle, identity, found, held)
        }
        let sizes = { (disk: BookDisk) in disk.resources.mapValues(\.size) }
        let changed = Self.differing(found.documents, disk.documents).union(Self.differing(sizes(found), sizes(disk)))
        guard changed.isEmpty else { throw BookError.changedOutside(changed.sorted()) }
        (self.handle, self.identity) = (handle, identity)
        if let held { acrossApps = held }
        disk.resources = found.resources
        home?.folder = identity
        lost = false
        settled(at: place, found.resources)
        await noteHome()
    }

    /// Writes a copy of the book, with its unsaved edits, to a place where nothing is yet: Duplicate and Save As. The copy
    /// is a book of its own, with a new `bookId`. It keeps what the user allowed this one, and does not sync.
    /// Its record says where the originals are that this one has synced (`SyncRecord.CopySource`).
    ///
    /// `changing` is given the book as it is when its turn comes, and says what the copy has instead. What it throws ends the copy before anything is written.
    public func copy(to url: URL, changing: (@Sendable (BookSnapshot) throws -> CopyChanges)? = nil) async throws {
        await editsAskedFor()
        try await withFiles { try await writeCopy(to: url, changing) }
    }
    /// Makes a book of its own, with a new `bookId`, of the files in a folder: a version of this one that is in no other book. In the newest format it knows where the linked
    /// sources are that this book has, too, each under the same key and name: they are the same files. Nothing else in it was approved by the user.
    public func makeBook(of folder: URL, at url: URL) async throws {
        let (locations, own) = (self.locations, snapshot), legacy = isLegacy ? try await conversion(of: snapshot) : nil, allowed = try await currentAllowances()
        try await offMain {
            let documents = try BookDisk.read(folder).documents
            var places: Data?
            if !BookFormat.isLegacy(documents), var known = try? Self.locations(allowed, of: own.documents, follows: false) {
                var names = SourcePlaces.linkedNames(own.documents)
                if let legacy {
                    known.take(paths: legacy.paths, photos: [:])
                    names = SourcePlaces.linkedNames([BookPath.project: legacy.project, BookPath.photos: legacy.photos])
                }
                let shared = known.shared(with: SourcePlaces.linkedNames(documents), own: names)
                if !shared.entries.isEmpty { places = shared.file() }
            }
            try BookCopy(source: folder.path, documents: documents).write(to: url, allowed: BookAllowances(places: places), locations)
        }
    }
    /// Takes away a book that `copy` or `makeBook` has just made, with its state: it is not what it was to be, and nobody has seen it.
    public func removeCopy(_ url: URL) async throws {
        let locations = self.locations, own = bookID
        try await offMain {
            let path = try BookFiles.realPath(url.path)
            guard let project = try BookDisk.manifest(BookPath.project, in: path), let id = BookFormat.id(of: project), id != own else { return }
            try FileManager.default.removeItem(atPath: path)
            guard let state = try StateFolder(existing: BookClaim.url(id, locations)), try BookHome.read(state)?.path == path else { return }
            try FileManager.default.removeItem(atPath: state.path)
        }
    }

    private func writeCopy(to url: URL, _ changing: (@Sendable (BookSnapshot) throws -> CopyChanges)?) async throws {
        if let pull { throw pull.problem }
        guard interrupted == nil else { throw BookError.saveInterrupted("Save the book before copying it.") }
        let (folder, snapshot, coordination, locations, state) = (try await locate(), self.snapshot, self.coordination, self.locations, self.state)
        let allowed = try await currentAllowances()
        try await offMain {
            let change = try changing?(snapshot) ?? CopyChanges(documents: snapshot.documents)
            var copy = BookCopy(source: nil, documents: change.documents)
            if change.isWhole { copy.leavingOut = [BookMirror.index, BookMirror.folder] }
            if !change.files.isEmpty { copy.take(change.files) }
            let sync = state.flatMap { SyncRecord.ofCopy(of: snapshot.documents, in: $0) }
            try coordination.read(folder) { source in
                // A reader does not take part in the pull of the session that edits the book.
                try PullSign.check(source.path, state: state, locations)
                copy.source = source.path
                try copy.write(to: url, allowed: change.isWhole ? BookAllowances(approvals: allowed.approvals.map(TemplateTrust.onlyTrust)) : allowed, sync: sync, locations)
            }
        }
    }

    /// The last resort for a folder that `open` refuses with `unfinishedSync` or `unfinishedSyncElsewhere`, when no Mac is left that can finish it: writes the files as they
    /// are into a new book at `url`, where nothing is yet. The folder itself is only read: it stays as it is, and can still be finished if its state turns up.
    ///
    /// The copy is a book of its own, with a new `bookId` and no record of any sync, so it does not sync until the user starts that, and then as a new book: nothing of
    /// the mixture gets into the history of the old one. Returns the files in it that the sync, or a save, had moved aside (`.imageflow-write-…`, hidden in the
    /// Finder): some may be the only ones of the old version here. They are kept, and no part of the book.
    ///
    /// The app tells the user before that some pages, texts or the template may be of the new version and some of the old one, and may not fit together; that the
    /// whole version is still in the sync, where another Mac or a fresh download gets it; that the original stays; and that the copy does not sync by itself.
    /// Throws `nothingToAnswer` for a folder that opens as it is, and what is wrong with the manifests if even they cannot be read.
    public static func copyUnfinished(_ folder: URL, to url: URL, locations: BookLocations) async throws -> [URL] {
        try await offMain {
            let path = try BookFiles.realPath(folder.path)
            return try Coordinated().read(URL(fileURLWithPath: path, isDirectory: true)) { source in
                let state = try BookClaim.existing(path, locations)?.0
                do {
                    try PullSign.check(source.path, state: state, locations)
                    guard try locations.former?.book(at: path, locations).sync()?.unfinished == true else { throw BookError.nothingToAnswer }
                } catch BookError.unfinishedSync {} catch BookError.unfinishedSyncElsewhere {}
                let documents = try BookDisk.read(source, aside: true).documents
                try BookFormat.check(documents)
                try BookCopy(source: source.path, documents: documents, withAsides: true).write(to: url, allowed: state.map(BookAllowances.init) ?? BookAllowances(), locations)
                return try BookFiles.names(in: url.path).filter { BookPath.isKept($0) || BookPath.isAside($0) }.sorted().map(url.appendingPathComponent)
            }
        }
    }

    /// Writes what the session holds of a book whose folder is `missing` to a place where nothing is yet, so that unsaved
    /// edits are not lost with it: the manifests and texts, as a book of its own. Its template, pictures and files are not in
    /// memory; returns the paths of those that are lacking, which the user can bring from a backup.
    public func rescue(to url: URL) async throws -> [String] {
        await editsAskedFor()
        return try await withFiles {
            if let folder = try await locateIfThere() { throw BookError.stillThere(folder) }
            let (documents, locations, allowed) = (snapshot.documents, self.locations, try await currentAllowances())
            try await offMain { try BookCopy(source: nil, documents: documents).write(to: url, allowed: allowed, locations) }
            return disk.resources.keys.sorted()
        }
    }

    /// The app may have written them since the book was opened.
    func currentAllowances() async throws -> BookAllowances {
        guard let state else { return BookAllowances(approvals: approvals, places: sourceLocations.file()) }
        return try await offMain { try BookAllowances(state) }
    }

    // MARK: - Which book this is

    /// Carries out what the user says to `question`. The state (`stateFolder`, `approvals`) and `bookID` may be others
    /// afterwards; edits and Undo stay, and `project.json` gets the id with the next save. Throws `stillThere` when the
    /// other book has turned up meanwhile, and `alreadyOpen` when it is open.
    public func answer(_ answer: BookAnswer) async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard question != nil, let state, let home else { throw BookError.nothingToAnswer }
            guard interrupted == nil else { throw BookError.saveInterrupted("Save the book first.") }
            if let pull { throw pull.problem }
            let (locations, folder) = (self.locations, try await locate().path)
            let (result, allowed) = try await offMain {
                if try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("Save the book first.") }
                var claim = BookClaim(folder, locations)
                let result = try claim.answer(answer, state, home)
                return (result, try BookAllowances(result.state))
            }
            await edits.enter()
            defer { edits.end() }
            if result.state != state { bookID = result.state.name }
            (self.state, self.home, approvals, question) = (result.state, result.home, allowed.approvals, nil)
            sourceLocations = Self.sourceLocations(allowed, of: snapshot.documents)
            if let lock = result.lock { self.lock = lock }
            renewID()
            changed()
            for notice in result.notices { say(.notice(notice)) }
        }
    }

    /// Makes this the first version of another book: the folder and its state stay, with a new `bookId`, which `project.json` gets with the next save. For one whose old id was
    /// deleted from sync, where no version of it is taken any more. Edits and Undo stay.
    public func becomeAnotherBook() async throws {
        guard access == .edit else { throw BookError.readOnly }
        try await withFiles {
            guard question == nil, let state, let home else { throw BookError.nothingToAnswer }
            guard interrupted == nil else { throw BookError.saveInterrupted("Save the book first.") }
            if let pull { throw pull.problem }
            let (locations, folder) = (self.locations, try await locate().path)
            let renamed = try await offMain {
                if try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("Save the book first.") }
                return try BookClaim(folder, locations).renamed(state, home)
            }
            await edits.enter()
            defer { edits.end() }
            (self.state, self.home, bookID) = (renamed.state, renamed.home, renamed.state.name)
            renewID()
            changed()
        }
    }

    // MARK: - Changes from outside

    /// Looks at the folder now. The session does so by itself when a save meets a change and, if it watches the folder (`OutsideChanges.watched`), when the system reports one;
    /// volumes that report none (network shares) need it when the app becomes active. A host that has taken this on (`.reportedByHost`) calls it whenever it hears of a change.
    public func checkOutside() async {
        await files.enter()
        defer { files.end() }
        await look()
    }

    public enum Side: Sendable { case mine, outside }

    /// Decides about a reported change. `.mine` keeps the session's version, which the next `save` writes over the other.
    /// `.outside` takes the version on disk; it is a step of Undo, so the unsaved edits it replaces are not lost.
    public func resolve(_ id: OutsideChange.ID, keeping side: Side) async throws -> BookCommit {
        try await editing {
            guard let (change, found) = outside, change.id == id else { throw BookError.staleRevision }
            let (before, theirs) = (snapshot, found.documents)
            if side == .outside, let problem = change.problem { throw problem }
            for path in change.paths { disk.documents[path] = theirs[path] }
            outside = nil
            guard side == .outside else {
                changed(edited: true)
                return committed(before, [])
            }
            var dropped: [BookCheckpoint] = []
            if !BookPath.manifests.isDisjoint(with: change.paths) {
                dropped = unrecorded.filter { !$0.isSaved }
                drop(dropped)
            }
            var documents = snapshot.documents
            var moved: [String] = []
            for path in change.paths { documents[path] = path == BookPath.project ? theirs[path].map(keepingID) : theirs[path] }
            // A text that got a new name since the last save has the old one on disk. Its file goes where the book that came out of this lists it.
            let (listed, saved) = (SourcePlaces.listed(documents), SourcePlaces.listed(disk.documents))
            for (source, new) in places.all {
                guard source.hasPrefix("text:"), let place = listed[source], [place, new].allSatisfy(BookPath.isDocument) else { continue }
                var (gone, text) = (new, documents[place] ?? theirs[place] ?? documents[new])
                if place == new {
                    guard let old = saved[source], old != new, change.paths.contains(old), let newer = theirs[old] else { continue }
                    (gone, text) = (old, newer)
                }
                documents[place] = text
                if !listed.values.contains(gone) { documents[gone] = nil }
                moved += [place, gone]
            }
            let paths = Set(change.paths + moved).sorted()
            let edits = paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) }
            let undo = paths.map { ($0, before.documents[$0].map(FileEdit.write) ?? .remove) }
            var step = BookStep(label: "Use the Version on Disk", undo: Dictionary(uniqueKeysWithValues: undo), redo: Dictionary(uniqueKeysWithValues: edits))
            (step.before, step.dropped) = (RulesState(before), dropped)
            history.record(step)
            publish(documents, snapshot.resources)
            changed(edited: true)
            return committed(before, paths)
        }
    }

    /// Has the user decide about what another program changed beside unsaved edits. `asks` puts the question; nil is no answer. Asked again when it was changed once more meanwhile, as the
    /// answer was about another version. Returns what was kept, once that is so; nil if nothing was decided.
    public func settleOutsideChange(_ asks: @Sendable (OutsideChange) async -> Side?) async throws -> Side? {
        while let change = outside?.change {
            guard let side = await asks(change) else { return nil }
            do { _ = try await resolve(change.id, keeping: side) } catch BookError.staleRevision { continue }
            return side
        }
        return nil
    }

    /// The same book at another place.
    private func settled(at folder: URL, _ resources: [String: FileStamp]) {
        snapshot = BookSnapshot(revision: snapshot.revision, folder: folder, bookID: snapshot.bookID, documents: snapshot.documents, resources: resources,
                                rulesState: snapshot.rulesState)
        updateReport.moved(snapshot)
        say(.moved(folder))
        watch()
    }

    private func watch() {
        #if os(macOS)
        guard case .watched = outsideChanges else { return }
        watcher = BookWatcher(snapshot.folder) { [weak self] in
            Task { [weak self] in await self?.changeSeen() }
        }
        // What changed between reading the book and now.
        Task { [weak self] in await self?.changeSeen() }
        #endif
    }

    private func changeSeen() async {
        guard !lookPending else { return }
        lookPending = true
        await files.enter()
        defer { files.end() }
        lookPending = false
        await look(patiently: true)
    }

    /// Whether the folder is still missing.
    private func lookAgain() async -> Bool {
        await files.enter()
        defer { files.end() }
        if lost { await look() }
        searching = lost && !closed
        return searching
    }

    /// Where the book is now; follows a rename, and a disk that was disconnected.
    func locate() async throws -> URL {
        let (handle, identity, last) = (self.handle, self.identity, snapshot.folder)
        let (folder, new) = try await offMain { () -> (URL, FolderHandle?) in
            do { return (try handle.currentURL(), nil) } catch BookError.missing {
                // Its disk was disconnected, and is back.
                guard case .at(let path) = try identity.place(lastSeen: last.path) else { throw BookError.missing }
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                return (folder, try FolderHandle(folder))
            }
        }
        if let new { self.handle = new }
        if lost {
            (lost, failures) = (false, 0)
            say(.found(folder))
            watch()
        }
        if folder.path != snapshot.folder.path {
            settled(at: folder, snapshot.resources)
            await noteHome()
        }
        return folder
    }

    /// nil when it is not there; throws when the system could not say.
    private func locateIfThere() async throws -> URL? {
        do { return try await locate() } catch where BookFiles.isTransient(error) { throw error } catch { return nil }
    }

    private func readFolder() async throws -> BookDisk {
        let folder = try await locate()
        let (state, coordination, isEditable, locations) = (self.state, self.coordination, access == .edit, self.locations)
        return try await telling { told in
            try await offMain {
                let found = try coordination.read(folder) { url -> BookDisk? in
                    // Between a save that was interrupted and the next one, the folder is neither version.
                    if try state.flatMap(PendingSave.find) != nil {
                        throw BookError.interruptedSave("The last save of this book is not finished yet. The next one finishes it.")
                    }
                    // Nor between the beginning and the end of a pull: of another session, for a reader, or of another Mac in a shared folder.
                    try PullSign.check(url.path, state: state, locations)
                    if try isEditable && BookFiles.names(in: url.path).contains(where: { BookPath.isAside($0) || BookSaver.isUnsettled($0, in: url.path) }) { return nil }
                    return try BookDisk.read(url, aside: !isEditable)
                }
                if let found { return found }
                // A save on another Mac was cut off, or another program wrote where a save here had a file. What is aside is not deleted.
                return try coordination.write(folder) { url in
                    do { try BookSaver(folder: url.path, state: state, found: told).endAsides() } catch where !BookFiles.isTransient(error) {}
                    return try BookDisk.read(url, aside: true)
                }
            }
        }
    }

    /// Reads the folder and compares it with what the session knows of it. Needs a turn in `files`.
    func look(patiently: Bool = false) async {
        guard !closed else { return }
        defer { changed() }
        var found: BookDisk
        var problem: BookError?
        do {
            if pull != nil { try await finishPull() }
            found = try await readFolder()
            problem = try await self.problem(with: found)
            if patiently && problem != nil {
                // Most likely caught in the middle of being written.
                try await saving.timer(0.3)()
                found = try await readFolder()
                problem = try await self.problem(with: found)
            }
        } catch BookError.missing {
            if !lost {
                say(.missing)
                lost = true
            }
            if !searching {
                searching = true
                // Nothing tells that a disk is connected again.
                Task { [weak self, timer = saving.timer] in
                    repeat { do { try await timer(2)() } catch { return } } while await self?.lookAgain() == true
                }
            }
            return
        } catch BookError.closed {
            return
        } catch where pull != nil {
            // `durability` says so. It is tried again.
            return
        } catch BookError.interruptedSave where interrupted != nil {
            // `saveInterrupted` was said. The next save sees to it, and looks then.
            return
        } catch {
            let failure = error as? BookError ?? .unreadable(file: snapshot.folder.lastPathComponent, reason: error.localizedDescription)
            if failure != lastFailure { say(.failed(failure)) }
            lastFailure = failure
            return
        }
        (lastFailure, folderModified) = (nil, found.modified)
        await clearSign()

        // An edit that is being computed is of the book as it is.
        await edits.enter()
        defer { edits.end() }
        await takeID(from: found)
        guard !closed else { return }
        takeInterrupted(found)
        // Another program put the converted book here, as Git does: where its linked files are, only the one that goes now says. Also when its two files came one after the other, and the first alone
        // was a change to be decided about.
        if isLegacy, problem == nil, !BookFormat.isLegacy(found.documents), let old = try? await conversion(of: snapshot) { try? await takeLocations(old) }
        reconcile(found, problem)
    }

    /// Files changed outside are taken in where the session has no unsaved edits of them (the two manifests count as one
    /// file); the others become a conflict. Needs a turn in `edits`. No save is under way: there is none beside a look, and none
    /// begins while a change waits for a decision.
    private func reconcile(_ found: BookDisk, _ problem: BookError?) {
        if changes(from: disk.documents, to: found.documents).isDisjoint(with: [BookPath.project]) {
            // Also when it only got its id.
            disk.documents[BookPath.project] = found.documents[BookPath.project]
        }
        let changed = Self.differing(found.documents, disk.documents)
        // The folder is no longer as a save left it.
        if !changed.isEmpty { durable = nil }
        // As the session would hold them: with the book's own id.
        var theirs = found.documents
        theirs[BookPath.project] = theirs[BookPath.project].map(keepingID)
        let unlike = Self.differing(theirs, snapshot.documents)
        var contested = changed.intersection(unsaved).intersection(unlike).subtracting(BookPath.manifests)
        if !changed.isDisjoint(with: BookPath.manifests),
           problem != nil || !unsaved.isDisjoint(with: BookPath.manifests) && !unlike.isDisjoint(with: BookPath.manifests) {
            contested.formUnion(BookPath.manifests)
        }

        // A new text whose name differs only in case from one that is not saved yet cannot stand beside it.
        let new = unsaved.filter { disk.documents[$0] == nil }
        for path in changed.subtracting(contested) where snapshot.documents[path] == nil {
            for mine in new where mine != path && BookPath.folded(mine) == BookPath.folded(path) { contested.formUnion([mine, path]) }
        }

        let taken = changed.subtracting(contested)
        let files = Self.differing(found.resources, disk.resources)
        var documents = snapshot.documents
        for path in taken {
            documents[path] = theirs[path]
            disk.documents[path] = found.documents[path]
        }
        disk.resources = found.resources
        // A change that arrives at what the session holds already shows nothing new.
        let shown = taken.intersection(unlike).union(files)
        if !shown.isEmpty {
            history.forget(taken.intersection(unlike))
            publish(documents, found.resources, documents == snapshot.documents ? snapshot.rulesState : nil)
            say(.reloaded(snapshot.revision, paths: shown.sorted()))
        }

        if contested.isEmpty {
            if outside != nil { say(.conflictEnded) }
            outside = nil
        } else {
            let paths = contested.sorted()
            if let outside, outside.change.paths == paths, outside.change.problem == problem,
               paths.allSatisfy({ outside.found.documents[$0] == found.documents[$0] }) {
                self.outside = (outside.change, found)
                return
            }
            let change = OutsideChange(id: UUID(), paths: paths, problem: problem)
            outside = (change, found)
            say(.conflict(change))
        }
    }

    /// Another Mac gave the book an id before this one did. It is taken, so that both agree, unless it is another book's here.
    private func takeID(from found: BookDisk) async {
        guard let home, let bookID, !home.assigned, BookFormat.id(of: disk.documents[BookPath.project]) != bookID,
              let id = BookFormat.id(of: found.documents[BookPath.project]), id != bookID, !home.aliases.contains(id) else { return }
        let place = BookClaim.url(id, locations).path
        // The state folder gets the name when the book is opened next.
        guard (try? await offMain({ try !BookFiles.allows(place, F_OK) })) == true else { return }
        self.bookID = id
        renewID()
    }

    /// Why the manifests on disk cannot be shown; nil also when they are the ones the session knows.
    private func problem(with found: BookDisk) async throws -> BookError? {
        guard BookPath.manifests.contains(where: { found.documents[$0] != disk.documents[$0] }) else { return nil }
        do {
            try BookFormat.check(found.documents)
            let (rules, book) = (self.rules, BookSnapshot(revision: .next(), folder: snapshot.folder, bookID: bookID, documents: found.documents,
                                                          resources: found.resources))
            try await ask(forEdit: false) { try await rules.validate(book) }
            return nil
        } catch BookError.rulesSilent {
            // Says nothing about the book.
            throw BookError.rulesSilent
        } catch BookError.closed {
            throw BookError.closed
        } catch {
            return error as? BookError ?? .unreadable(file: BookPath.project, reason: error.localizedDescription)
        }
    }

    // MARK: - Taking in a synced version

    /// Where whoever syncs puts what it has downloaded, each file under the SHA-256 of its contents, before it calls `takeIn`; made if it is not there.
    /// Not while `takeIn` runs, which takes the folder away when the version is in place.
    public func stagingFolder() async throws -> URL {
        guard access == .edit, let state else { throw BookError.readOnly }
        return try await offMain {
            for name in ["sync", PullPlan.stagedName] { try BookFiles.makeFolder(state.path + "/" + name, mode: 0o700) }
            return state.url.appendingPathComponent(PullPlan.stagedName, isDirectory: true)
        }
    }

    /// The user begins something that is not in the book until it is entered: typing in a text, a crop, a field of a panel. Until `OpenEdit.end` no synced
    /// version is taken in. At once and from any thread, so that it counts from the first key on. Throws `syncing` while one is being put in place, also until
    /// a pull that could not end is finished: what the user would begin then is of a book that is about to be another.
    public nonisolated func beginEdit() throws -> OpenEdit { try OpenEdit(openEdits) }

    /// `isBusy` says whether an edit is under way in a queue in front of the session (`waitBeforeClosing`): then no synced version is taken in.
    public nonisolated func holdBackSync(while isBusy: @escaping @Sendable () -> Bool) { queues.add(isBusy: isBusy) }

    /// Makes the book a version that a sync has downloaded and put into `stagingFolder`.
    ///
    /// It waits until the user has nothing open (`beginEdit`) and no edit is under way, saves, and looks whether the book is still what the version was
    /// made from. Then, holding back edits, it writes down what it is about to do, puts the files in place and records the version as last synced. Edits that
    /// came meanwhile meet the new book, by their own stale rule. It is one new revision and no step of Undo; steps that touch a document it changed are forgotten, as
    /// after a change from outside.
    ///
    /// Up to the marker in the sync record nothing of the book has changed, and the answer is `refused` or `mergeAgain`. From then on the pull is only finished:
    /// now, by a later try of the session (`unfinished`), or when the book is opened next.
    ///
    /// Throws only `CancellationError`, and then nothing was changed. The task can be cancelled up to the marker. While the session waits for the user
    /// or a queue it ends at once; behind a save that runs, or a file that is being copied, it ends after that.
    ///
    /// `patience`: how long it waits for what the user has open, and then answers `heldBack`; nil for as long as it takes.
    public func takeIn(_ version: StagedVersion, patience: Duration? = nil) async throws -> SyncTaken {
        guard access == .edit else { return .refused(.book(.readOnly)) }
        guard !takesIn else { return .refused(.book(.busy)) }
        takesIn = true
        defer { takesIn = false }
        var tries = 0
        let end = patience.map { ContinuousClock.now + $0 }
        while true {
            do { try await quiet(until: end) } catch let error as BookError { return .refused(.book(error)) } catch let refusal as SyncRefusal { return .refused(refusal) }
            await files.enter()
            defer { files.end() }
            try Task.checkCancellation()
            guard !closed, closing == 0 else { return .refused(.book(.closed)) }
            switch try await take(version) {
            case .answer(let answer): return answer
            case .edited: continue
            case .changedOutside:
                // The user's own edits end this by themselves; another program that never rests does not.
                tries += 1
                if tries == 5 { return .refused(.book(.busy)) }
            }
        }
    }

    private enum Attempt { case answer(SyncTaken), edited, changedOutside }

    /// Nothing is open and no edit is under way or waits.
    private var isQuiet: Bool { openEdits.isEmpty && edits.count() == 0 && !queues.isBusy }

    /// Returns when it is quiet. That can be over right after: it counts only when looked at with a turn in `edits`.
    private func quiet(until end: ContinuousClock.Instant?) async throws {
        while true {
            try Task.checkCancellation()
            guard !closed, closing == 0 else { throw BookError.closed }
            try await openEdits.ended(by: end)
            let waits = queues.all
            if !waits.isEmpty {
                // Given up when the book closes, since these edits then wait for that.
                let (id, call) = (UUID(), RulesCall<Void>())
                draining[id] = call
                defer { draining[id] = nil }
                Task {
                    for wait in waits { await wait() }
                    call.end(.success(()))
                }
                try await call.answer()
            }
            await editsAskedFor()
            if isQuiet { return }
            await Task.yield()
        }
    }

    /// One try, with a turn in `files`.
    private func take(_ version: StagedVersion) async throws -> Attempt {
        func refuse(_ error: Error) -> Attempt { .answer(.refused(refusal(error))) }
        // Save, and see what other programs did. Both also finish an earlier pull.
        do { _ = try await write() } catch {
            told(error)
            return refuse(error)
        }
        await look()
        if closed { return refuse(BookError.closed) }
        if let problem = shown.problem ?? lastFailure { return refuse(problem) }
        guard let state, let bookID else { return refuse(BookError.readOnly) }
        // Edited while it was saved.
        guard unsaved.isEmpty, writing == nil, interrupted == nil else { return .edited }

        let (seen, known, coordination, probe, way) = (snapshot, disk.documents, self.coordination, self.probe, self.way)
        let folder: URL, outcome: PullPreparation.Outcome
        do {
            folder = try await locate()
            let place = folder
            outcome = try await offMain {
                try coordination.write(place) { url in
                    try PullPreparation.make(version, folder: url.path, state: state, known: known, bookID: bookID, probe: probe)
                }
            }
        } catch { return refuse(error) }
        let ready: PullPreparation
        switch outcome {
        case .changedMeanwhile: return .changedOutside
        case .otherInput(let revision):
            // Edits that were made since belong to the answer.
            guard snapshot.revision == seen.revision else { return .edited }
            return .answer(.mergeAgain(snapshot, stateRevision: revision))
        case .ready(let preparation): ready = preparation
        }
        var isBegun = false
        defer { if !isBegun { ready.discard() } }

        // Whether this app can show it.
        var documents = seen.documents
        for (path, bytes) in ready.documents { documents[path] = bytes }
        do {
            try BookFormat.check(documents)
            let (rules, book) = (self.rules, BookSnapshot(revision: .next(), folder: folder, bookID: bookID, documents: documents, resources: seen.resources))
            try await ask(forEdit: false) { try await rules.validate(book) }
        } catch {
            try Task.checkCancellation()
            return refuse(error)
        }

        // A version that converts the book has no paths. Where its linked files are is on the disk before anything of it is: cut off anywhere, a book that says it no more finds it there, and
        // for one that still does nothing has changed.
        let converts = BookFormat.isLegacy(seen.documents) && !BookFormat.isLegacy(documents)
        if converts { do { try await prepareConversion(of: seen) } catch { return refuse(error) } }

        // From here on no edit is computed or committed.
        await edits.enter()
        defer { edits.end() }
        try Task.checkCancellation()
        guard !closed, closing == 0 else { return refuse(BookError.closed) }
        // The last look is one step with the hold: from here on nobody can begin to type, however long another program keeps the folder.
        guard isQuiet, snapshot.revision == seen.revision, unsaved.isEmpty, openEdits.hold() else { return .edited }
        defer { if pull == nil { openEdits.letGo() } }
        isBegun = true
        let result: PullPreparation.Result
        do {
            result = try await telling { told in
                try await offMain { try coordination.write(folder) { ready.carryOut(folder: $0.path, state: state, way: way, probe: probe, found: told) } }
            }
        } catch {
            // The folder was not to be had: the work has not begun.
            ready.discard()
            return refuse(error)
        }
        switch result {
        case .changedMeanwhile:
            ready.discard()
            return .changedOutside
        case .refused(let error):
            ready.discard()
            return refuse(error)
        case .unfinished(let error):
            let problem = BookError.stuck(error, folder.lastPathComponent)
            (pull, pullFailures, durable) = ((ready.plan, ready.marker, ready.documents, problem), 1, nil)
            openEdits.stillHeld(problem)
            changed()
            return .answer(.unfinished(BookError.saving(error, folder.lastPathComponent)))
        case .finished(let resources, let modified):
            let paths = tookIn(ready.documents, resources, modified)
            if !ready.plan.facts.isEmpty { say(.pictureFacts) }
            await noteHome()
            if converts { await wasConverted() }
            return .answer(.applied(snapshot, paths: paths))
        }
    }

    private func refusal(_ error: Error) -> SyncRefusal {
        if let error = error as? SyncRefusal { return error }
        let failure = BookError.saving(error, snapshot.folder.lastPathComponent)
        if case .saveFailed = failure, !(error is BookError) { return .book(.unreadable(file: snapshot.folder.lastPathComponent, reason: error.localizedDescription)) }
        return .book(failure)
    }

    /// The version is on disk: the book in memory follows, as one new revision. Needs a turn in `files` and one in `edits`. Nothing is unsaved.
    /// What another program changed at the same time in a document the version leaves alone is not in it: the next look finds that.
    private func tookIn(_ changes: [String: Data?], _ resources: [String: FileStamp], _ modified: Date?) -> [String] {
        var documents = snapshot.documents
        for (path, bytes) in changes {
            disk.documents[path] = bytes
            documents[path] = path == BookPath.project ? bytes.map(keepingID) : bytes
            // Else Revert to Last Opened would take the sync back.
            opened[path] = documents[path]
        }
        let texts = Self.differing(documents, snapshot.documents), paths = texts.union(Self.differing(resources, snapshot.resources)).sorted()
        (disk.resources, folderModified) = (resources, modified)
        if !paths.isEmpty {
            if !texts.isEmpty { history.forget(texts) }
            publish(documents, resources, texts.isEmpty ? snapshot.rulesState : nil)
            say(.reloaded(snapshot.revision, paths: paths))
        }
        changed()
        return paths
    }

    /// Goes on with a pull that could not end. Needs a turn in `files`; throws when it still cannot.
    private func finishPull() async throws {
        guard let (plan, marker, documents, _) = pull, let state else { return }
        var converts = false
        do {
            let folder = try await locate()
            await edits.enter()
            defer { edits.end() }
            guard !closed else { throw BookError.closed }
            // No edit is open: `take` holds them back until here.
            let (coordination, probe, way) = (self.coordination, self.probe, self.way)
            let (resources, modified) = try await telling { told in
                try await offMain {
                    try coordination.write(folder) { url in
                        var run = PullRun(folder: url.path, state: state, plan: plan, marker: marker, way: way, probe: probe, found: told)
                        defer { for slot in run.slots.values { BookFiles.remove(slot) } }
                        return (try run.finish(), try? BookFiles.modified(url.path))
                    }
                }
            }
            (pull, pullFailures) = (nil, 0)
            converts = isLegacy
            _ = tookIn(documents, resources, modified)
            converts = converts && !isLegacy
            if !plan.facts.isEmpty { say(.pictureFacts) }
            // Last, as in `take`: what is begun from here on is of the new book.
            openEdits.letGo()
        } catch {
            pullFailures += 1
            let problem = BookError.stuck(error, snapshot.folder.lastPathComponent)
            if ![.missing, .closed].contains(problem) {
                pull?.problem = problem
                openEdits.stillHeld(problem)
            }
            throw problem
        }
        await noteHome()
        if converts { await wasConverted() }
    }

    /// Takes away the sign of a pull that has ended, if that failed then or something brought it back: with an edit beside it the folder would look like a mixture
    /// wherever this state is not known. Before each save, with each look and when the book closes. Needs a turn in `files`. What fails is tried again with the next.
    private func clearSign() async {
        guard access == .edit, pull == nil, !lost, let state, let folder = try? await locate() else { return }
        // A session that is closing waits for nobody else, but here it does, for a moment.
        let coordination = closed ? Coordinated(presenter: self.coordination.presenter, patience: 1) : self.coordination
        let cleared = try? await offMain { () -> (isChanged: Bool, modified: Date?)? in
            guard let sign = try PullSign.read(folder.path), try sign.isLeftOver(in: state, folder.path) else { return nil }
            return try coordination.write(folder) { url in (try PullSign.clear(url.path, state), try? BookFiles.modified(url.path)) }
        }
        if let cleared { noteOwnWrite(cleared) }
    }

    /// Tests look at the book at the moment when something can be begun in it again.
    func setWhenLetGo(_ look: (@Sendable () -> Void)?) { openEdits.whenLetGo = look }

    private func schedulePull() {
        guard pull != nil, saving.automatic, !closed, !lost, pullRetry == nil, let last = saving.retries.last else { return }
        let seconds = pullFailures <= saving.retries.count ? saving.retries[max(pullFailures, 1) - 1] : last
        pullRetry = Task { [weak self, end = saving.timer(seconds)] in
            do { try await end() } catch { return }
            await self?.pullDue()
        }
    }
    private func pullDue() async {
        pullRetry = nil
        await checkOutside()
    }

    // MARK: - For a sync engine (`SyncAccess.swift`)

    /// `body` has the state of the book on this Mac to itself.
    func withState<T: Sendable>(_ body: @escaping @Sendable (StateFolder) throws -> T) async throws -> T {
        try await withFiles {
            guard access == .edit, let state else { throw BookError.readOnly }
            return try await offMain { try body(state) }
        }
    }

    /// Saves, and reads the book from the disk. Its `project.json` has the book's id then, also if nothing else was to be saved. Throws what stands in the way of a
    /// save, and `unfinishedSync` or `syncStuck` while a synced version is only partly in place, after trying to finish that.
    public func savedBook(ownedFiles: @escaping @Sendable (Data) throws -> [String]) async throws -> SavedBook {
        guard !closed else { throw BookError.closed }
        guard access == .edit else { throw BookError.readOnly }
        await editsAskedFor()
        return try await withFiles {
            for attempt in 0..<5 {
                // Only when the look below found the file without it.
                do { _ = try await write(savingID: attempt > 0) } catch {
                    told(error)
                    throw error
                }
                await look()
                guard !closed else { throw BookError.closed }
                if let problem = shown.problem ?? lastFailure { throw problem }
                if let project = disk.documents[BookPath.project], keepingID(project) != project {
                    await edits.enter()
                    renewID(always: true)
                    edits.end()
                    continue
                }
                let (folder, known, revision, coordination) = (try await locate(), disk.documents, durable, self.coordination)
                let found = try await offMain {
                    try coordination.read(folder) { url in try BookDisk.read(url).documents == known ? SavedBook(url, known, owned: ownedFiles) : nil }
                }
                if var found {
                    found.revision = revision
                    return found
                }
            }
            throw BookError.busy
        }
    }

    /// Why a synced version is only partly in place here; nil when none is. Unlike `savedBook` this does not try to finish it.
    public var unfinishedPull: BookError? { pull?.problem }
    /// What is lacking to finish the pull that is under way here; nil when nothing is. The session puts back by itself what it still has in memory. Once the rest is
    /// in `LostFiles.staging`, `checkOutside` goes on with the pull.
    public func lostFiles() async throws -> LostFiles? {
        guard let (plan, _, documents, _) = pull else { return nil }
        let folder = snapshot.folder.path
        for case let bytes? in documents.values { try await Self.stage(bytes, as: BookFiles.digest(bytes), in: stagingFolder()) }
        return try await withState { try LostFiles(plan, in: $0, folder: folder) }
    }

    // MARK: - Asking the rules

    /// Gives up each call that runs, with an error for whoever waits.
    private var calls: [UUID: (forEdit: Bool, end: @Sendable (Error) -> Void)] = [:]

    func ask<Answer: Sendable>(forEdit: Bool = true, _ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let (id, call) = (UUID(), RulesCall<Answer>())
        calls[id] = (forEdit, { call.end(.failure($0)) })
        defer { calls[id] = nil }
        let answer = try await call.run(within: rulesPatience, timer: saving.rulesTimer, question)
        guard !closed else { throw BookError.closed }
        return answer
    }

    // MARK: - Turns

    /// An edit whose caller is cancelled before its turn is not made.
    private func editing<T>(_ body: () async throws -> T) async throws -> T {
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
    private func editsAskedFor() async {
        await edits.enter()
        edits.end()
    }
}
