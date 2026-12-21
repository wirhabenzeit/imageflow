import Foundation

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
    /// A reported conflict is gone: the files came back as they were, or can be read again.
    case conflictEnded
    /// The book folder was renamed or moved, and the session with it.
    case moved(URL)
    /// The folder is gone, or its volume. The session keeps the book in memory, and looks for the folder until it is back.
    case missing
    /// The folder is there again, at the URL.
    case found(URL)
    /// The folder could not be read. The session keeps the last good book.
    case failed(BookError)
    /// Something a save did by itself; those of the opening are in `openNotices`.
    case notice(BookNotice)
}

public struct BookState: Sendable {
    public let snapshot: BookSnapshot
    public let history: BookHistoryState
    public let hasUnsavedEdits: Bool
    public let outsideChange: OutsideChange?
}

/// What an edit, Undo or Redo left.
public struct BookCommit: Sendable {
    public let snapshot: BookSnapshot
    /// The documents it changed; empty when the book was that way already, and then the revision is the old one.
    public let paths: [String]
    public let reply: Data?
}

/// One open book: the committed state, its revision, Undo, saving, and changes from outside.
///
/// Everything that changes the book takes its turn, in the order it was asked for: an edit is computed, committed and
/// answered before the next begins, and so is a save or a reload. File work runs off the main thread.
///
/// Editing and saving are separate: `apply` changes the book in memory, `save` writes what differs from the disk. The
/// caller decides when (after every edit, as today, or on a timer).
public actor BookSession {
    /// Changes and problems from outside, for one listener. Ends when the book closes.
    public nonisolated let events: AsyncStream<BookEvent>
    private nonisolated let report: AsyncStream<BookEvent>.Continuation

    private let rules: any BookRules
    private let access: BookAccess
    private let rulesPatience: TimeInterval
    /// What opening the book did or found that the user may want to know.
    public nonisolated let openNotices: [BookNotice]
    /// Whether this is a book that this Mac knows, if that cannot be told: for `answer`.
    public private(set) var question: BookQuestion?
    /// The `bookId` the state on this Mac is kept under. `project.json` may not have it before the first save; whoever tells
    /// books apart (sync, an agent's handles) asks here. nil when the book is open read-only.
    public private(set) var bookID: String?
    /// Where that state is: approvals, and what 1.0 left of history and sync. nil when the book is open read-only and has none.
    public var stateFolder: URL? { state?.url }
    /// Which linked originals, folders and sites the user allowed this folder, as `approvals.json` or 1.0 has it, read when
    /// the book was opened or a question answered.
    public private(set) var approvals: Data?
    /// What 1.0 filed this Mac's view of the book under, if it had any (the arrangement of its photos, a hidden cover):
    /// `viewKey` in its summary, for the folder the book was in when this store first opened it. nil for a copy it made.
    public var formerViewKey: String? { home?.electronKey.map { BookFiles.digest(Data($0.utf8)) } }
    private let locations: BookLocations
    private var state: StateFolder?
    private var handle: FolderHandle
    private var identity: FolderIdentity
    private var home: BookHome?
    private var lock: FileLock?
    private var watcher: BookWatcher?
    private var coordination = Coordinated()

    private var snapshot: BookSnapshot
    /// The folder as the session last read or wrote it. Edits are unsaved where `snapshot` differs, and a file on disk was
    /// changed outside where it differs.
    private var disk: BookDisk
    private let opened: [String: Data]
    private var history = BookHistory()
    private var templateDigest: (stamps: [String: FileStamp], digest: String)?
    private var outside: (change: OutsideChange, documents: [String: Data])?
    /// What a save was writing that could neither end nor be taken back. What is on disk is not known until the next look.
    private var interrupted: [String: Data]?
    private var closed = false
    private var lost = false
    private var lastFailure: BookError?
    private var lookPending = false
    /// Tests stop saves with it.
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    /// False as on volumes that cannot exchange two files.
    private var swaps = true
    func setSwaps(_ swaps: Bool) { self.swaps = swaps }
    func setProbe(_ probe: @escaping @Sendable (SaveStep) throws -> Void) { self.probe = probe }

    // MARK: - Opening

    /// Opens the book at `folder`.
    ///
    /// For editing, it finds or makes the book's state on this Mac (`BookClaim`), takes its writer lock and finishes a
    /// save that was interrupted; otherwise nothing is written into the book. A book that has another book's `bookId`, or none,
    /// gets one of its own with its first save (`bookID`). Throws `notWritable` when the book can only be opened read-only.
    /// Read-only, it writes nothing anywhere, and refuses a book with an interrupted save.
    ///
    /// `rulesPatience` is how long a call of the rules may take before it is given up.
    public static func open(_ folder: URL, locations: BookLocations, rules: any BookRules, access: BookAccess = .edit,
                            rulesPatience: TimeInterval = 30) async throws -> BookSession {
        let opened = try await offMain { try Opened(folder, locations, access) }
        let snapshot = BookSnapshot(revision: .next(), folder: opened.folder, documents: opened.disk.documents, resources: opened.disk.resources)
        try await RulesCall.answer(within: rulesPatience) { try await rules.validate(snapshot) }
        let session = BookSession(opened, snapshot, rules, access, locations, rulesPatience)
        await session.watch()
        return session
    }

    private struct Opened: Sendable {
        let folder: URL
        let handle: FolderHandle
        let identity: FolderIdentity
        let state: StateFolder?
        let approvals: Data?
        let home: BookHome?
        let lock: FileLock?
        let disk: BookDisk
        let notices: [BookNotice]

        init(_ given: URL, _ locations: BookLocations, _ access: BookAccess) throws {
            guard let path = try? BookFiles.realPath(given.path), let info = try? BookFiles.info(path) else {
                throw BookError.notABook("There is nothing at \(given.path).")
            }
            guard BookFiles.isDirectory(info) else { throw BookError.notABook("\(given.lastPathComponent) is not a folder.") }
            folder = URL(fileURLWithPath: path, isDirectory: true)
            handle = try FolderHandle(folder)
            identity = try FolderIdentity(path)
            // Before anything is written for it anywhere: a folder that is no book gets no state folder.
            for name in [BookPath.project, BookPath.photos] where try BookFiles.infoIfPresent(path + "/" + name) == nil {
                throw BookError.notABook("Missing book file: \(name).")
            }
            if access == .edit {
                let result = try Coordinated().write(folder) { url in
                    var claim = BookClaim(url.path, locations)
                    return try claim.settle()
                }
                (state, home, lock, disk, notices) = (result.state, result.home, result.lock, result.disk, result.notices)
                approvals = try result.state.bytes(BookClaim.approvals)
            } else {
                let (mine, electron) = (try BookClaim.existing(path, locations), try ElectronState(path, locations))
                let theirs = electron.state
                (state, home, lock, notices) = (mine?.0, nil, nil, [])
                approvals = try mine.map { try $0.0.bytes(BookClaim.approvals) } ?? (electron.isTaken ? nil : electron.approvals())
                for state in [state, theirs] where try state?.sync()?.unfinished == true { throw BookError.unfinishedSync }
                if let pending = try PendingSave.findElectron(folder: path, state: theirs) ?? state.flatMap(PendingSave.find) {
                    throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish \(pending.path).")
                }
                disk = try Coordinated().read(folder) { try BookDisk.read($0) }
                try BookFormat.check(disk.documents)
            }
        }
    }

    private init(_ opened: Opened, _ snapshot: BookSnapshot, _ rules: any BookRules, _ access: BookAccess, _ locations: BookLocations,
                 _ rulesPatience: TimeInterval) {
        (events, report) = AsyncStream.makeStream()
        (handle, state, home, lock, disk) = (opened.handle, opened.state, opened.home, opened.lock, opened.disk)
        (openNotices, approvals, identity, self.locations) = (opened.notices, opened.approvals, opened.identity, locations)
        (question, bookID) = (opened.home?.question, opened.home == nil ? nil : opened.state?.name)
        (self.snapshot, self.rules, self.access, self.rulesPatience) = (snapshot, rules, access, rulesPatience)
        self.opened = snapshot.documents
    }

    /// Stops watching and gives the book free. Unsaved edits are dropped: the caller saves first, or asks. A call of the
    /// rules that runs or waits is given up; saves that were asked for before are carried out.
    public func close() async {
        closing = true
        for call in calls.values { call(BookError.closed) }
        await enter()
        defer { leave() }
        guard !closed else { return }
        await noteHome()
        closed = true
        watcher = nil
        lock = nil
        report.finish()
    }

    /// The document that stands for this book in the app. Without it the system asks the document to save while the store
    /// saves, and each waits for the other.
    public func setPresenter(_ presenter: BookPresenter?) { coordination.presenter = presenter }

    /// Notes in the state folder what the book holds, by which it is recognized after a move to another disk. If that
    /// fails, such a book only starts with new state.
    private func noteHome() async {
        guard let state, let current = home, access == .edit, interrupted == nil else { return }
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
        // Until an interrupted save is settled the next opening would finish it, also when its edits were taken back since.
        BookState(snapshot: snapshot, history: history.state, hasUnsavedEdits: !unsaved.isEmpty || interrupted != nil, outsideChange: outside?.change)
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
    public func apply(_ commands: Data, basedOn revision: BookRevision, context: RulesContext = RulesContext()) async throws -> BookCommit {
        try await editing {
            guard revision == snapshot.revision else { throw BookError.staleRevision }
            let (rules, snapshot) = (self.rules, self.snapshot)
            let change = try await ask { try await rules.apply(commands, to: snapshot, context: context) }
            return try await commit(change) { history, step in
                if change.undoable { history.record(step) }
            }
        }
    }

    /// nil when there is nothing to undo.
    public func undo(context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.undo, context) }
    public func redo(context: RulesContext = RulesContext()) async throws -> BookCommit? { try await take(.redo, context) }

    private func take(_ direction: BookStep.Direction, _ context: RulesContext) async throws -> BookCommit? {
        try await editing {
            guard let step = history.next(direction) else { return nil }
            let left = step.edits(direction == .undo ? .redo : .undo)
            let untouched = left.allSatisfy { path, edit in
                if case .write(let bytes) = edit { return snapshot.documents[path] == bytes }
                return snapshot.documents[path] == nil
            }
            // What an import put into the book stays listed, as its file stays in the folder.
            let unlists = direction == .undo && !step.undo.keys.filter(BookPath.manifests.contains).isEmpty
                && !BookFormat.sources(snapshot.documents).isSubset(of: BookFormat.sources(Self.applying(step.undo, to: snapshot.documents)))
            let change = untouched && !unlists ? BookChange(edits: step.edits(direction), label: step.label)
                : try await replay(step, direction, context)
            return try await commit(change, taking: true) { history, _ in history.move(direction) }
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
        try await editing {
            if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
            let target = version == .saved ? disk.documents : opened
            let paths = changes(from: snapshot.documents, to: target)
            guard !paths.isEmpty else { return nil }
            func edits(_ documents: [String: Data]) -> [String: FileEdit] {
                Dictionary(uniqueKeysWithValues: paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) })
            }
            let step = BookStep(label: version == .saved ? "Revert to Saved" : "Revert to Last Opened", undo: edits(target), redo: edits(snapshot.documents))
            let change = version == .saved ? BookChange(edits: step.undo, label: step.label) : try await replay(step, .undo, context)
            return try await commit(change) { history, step in history.record(step) }
        }
    }

    private func commit(_ change: BookChange, taking: Bool = false, _ remember: (inout BookHistory, BookStep) -> Void) async throws -> BookCommit {
        var documents = snapshot.documents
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
        try checkNames(redo.keys.filter { snapshot.documents[$0] == nil }, in: documents)
        // Undo and Redo are taken even if the book is that way already.
        if taking || !redo.isEmpty { remember(&history, BookStep(label: String(change.label.prefix(160)), undo: undo, redo: redo)) }
        if !redo.isEmpty {
            documents[BookPath.project] = documents[BookPath.project].map(keepingID)
            publish(documents, snapshot.resources)
            // The edit may have ended a conflict, or made one of a change that had none.
            if outside != nil { await look() }
        }
        return BookCommit(snapshot: snapshot, paths: redo.keys.sorted(), reply: change.reply)
    }

    /// The `bookId` is not the rules' to change, nor Undo's, nor another program's while the book is open: the state on
    /// this Mac belongs to it.
    private func keepingID(_ project: Data) -> Data { bookID.map { BookFormat.with(id: $0, project) } ?? project }

    /// After `bookID` changed: edits that wait for a save get the new one.
    private func renewID() {
        guard !unsaved.isEmpty, let project = snapshot.documents[BookPath.project], keepingID(project) != project else { return }
        var documents = snapshot.documents
        documents[BookPath.project] = keepingID(project)
        publish(documents, snapshot.resources)
        report.yield(.reloaded(snapshot.revision, paths: [BookPath.project]))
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
            let parents = BookPath.folders(of: path)
            if let other = byName[BookPath.folded(path)]?.first(where: { $0 != path }) ?? folders[BookPath.folded(path)]?.first
                ?? parents.lazy.compactMap({ byName[BookPath.folded($0)]?.first }).first
                ?? parents.lazy.compactMap({ parent in folders[BookPath.folded(parent)]?.first { $0 != parent } }).first {
                throw BookError.invalidChange("The book cannot have both \(path) and \(other).")
            }
        }
    }

    private func publish(_ documents: [String: Data], _ resources: [String: FileStamp]) {
        snapshot = BookSnapshot(revision: .next(), folder: snapshot.folder, documents: documents, resources: resources)
    }

    // MARK: - Saving

    /// Writes the unsaved edits. When it returns, the disk has them; when it throws, the edits are still in memory and
    /// the book on disk is the one before, except after `.saveInterrupted`.
    public func save() async throws {
        try await editing {
            // A second time only when what stood in the way turned out to be nothing.
            for attempt in 1... {
                let (state, probe, folder, coordination) = (self.state!, self.probe, try await locate(), self.coordination)
                let (isInterrupted, swaps) = (interrupted != nil, self.swaps)
                // Also the record of a finished save that could not be removed.
                let (notices, found) = try await offMain {
                    guard try isInterrupted || PendingSave.find(state: state) != nil else { return ([BookNotice](), BookDisk?.none) }
                    return try coordination.write(folder) { url in
                        (try BookSaver(folder: url.path, state: state, swaps: swaps, probe: probe).recover(), try BookDisk.read(url))
                    }
                }
                for notice in notices { report.yield(.notice(notice)) }
                if let found, let target = interrupted {
                    // What it wrote is ours now. Whatever else is there, `look` compares with what was there before.
                    for path in Self.differing(target, disk.documents) where found.documents[path] == target[path] { disk.documents[path] = target[path] }
                    interrupted = nil
                }
                if found != nil {
                    await look()
                    if let lastFailure { throw lastFailure }
                }
                if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
                let target = snapshot.documents
                let changed = unsaved
                guard !changed.isEmpty else { return }
                // The manifests are one thing: neither is saved beside a version of the other the session has not seen.
                let gainsID = disk.documents[BookPath.project] != target[BookPath.project]
                let paths = changed.isDisjoint(with: BookPath.manifests) && !gainsID ? changed : changed.union(BookPath.manifests)
                let changes = paths.map { FileChange(path: $0, before: disk.documents[$0], after: target[$0]) }
                do {
                    try await offMain {
                        try coordination.write(folder) { try BookSaver(folder: $0.path, state: state, swaps: swaps, probe: probe).save(changes) }
                    }
                    disk.documents = target
                    await noteHome()
                    return
                } catch BookError.changedOutside(let paths) {
                    await look()
                    if let lastFailure { throw lastFailure }
                    if outside == nil && attempt == 3 { throw BookError.changedOutside(paths) }
                } catch let error as BookError {
                    if case .saveInterrupted = error { interrupted = target }
                    throw error
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && [EACCES, EPERM, EROFS].contains(Int32(error.code)) {
                    throw BookError.notWritable(folder.lastPathComponent)
                }
            }
        }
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
        await enter()
        defer { leave() }
        guard !closed else { throw BookError.closed }
        let place = try await offMain { URL(fileURLWithPath: try BookFiles.realPath(url.path), isDirectory: true) }
        if let folder = try? await locate() {
            guard folder.path == place.path else { throw BookError.stillThere(folder) }
            return
        }
        guard interrupted == nil else { throw BookError.saveInterrupted("The book cannot be moved to another disk before that.") }
        let (coordination, old, last) = (self.coordination, identity, snapshot.folder)
        let (handle, identity, found) = try await offMain {
            if !confirmed, case .unknown = old.place(lastSeen: last.path) { throw BookError.mayReturn(last) }
            return (try FolderHandle(place), try FolderIdentity(place.path), try coordination.read(place) { try BookDisk.read($0) })
        }
        let sizes = { (disk: BookDisk) in disk.resources.mapValues(\.size) }
        let changed = Self.differing(found.documents, disk.documents).union(Self.differing(sizes(found), sizes(disk)))
        guard changed.isEmpty else { throw BookError.changedOutside(changed.sorted()) }
        (self.handle, self.identity) = (handle, identity)
        disk.resources = found.resources
        home?.folder = identity
        lost = false
        settled(at: place, found.resources)
        await noteHome()
    }

    /// Writes a copy of the book, with its unsaved edits, to a place where nothing is yet: Duplicate and Save As. The copy
    /// is a book of its own, with a new `bookId`. It keeps what the user allowed this one, and does not sync.
    public func copy(to url: URL) async throws {
        await enter()
        defer { leave() }
        guard !closed else { throw BookError.closed }
        guard interrupted == nil else { throw BookError.saveInterrupted("Save the book before copying it.") }
        let (folder, documents, coordination, locations) = (try await locate(), snapshot.documents, self.coordination, self.locations)
        let approvals = try await currentApprovals()
        try await offMain {
            try coordination.read(folder) { try BookCopy(source: $0.path, documents: documents).write(to: url, approvals: approvals, locations) }
        }
    }

    /// Writes what the session holds of a book whose folder is `missing` to a place where nothing is yet, so that unsaved
    /// edits are not lost with it: the manifests and texts, as a book of its own. Its template, pictures and files are not in
    /// memory; returns the paths of those that are lacking, which the user can bring from a backup.
    public func rescue(to url: URL) async throws -> [String] {
        await enter()
        defer { leave() }
        guard !closed else { throw BookError.closed }
        if let folder = try? await locate() { throw BookError.stillThere(folder) }
        let (documents, locations, approvals) = (snapshot.documents, self.locations, try await currentApprovals())
        try await offMain { try BookCopy(source: nil, documents: documents).write(to: url, approvals: approvals, locations) }
        return disk.resources.keys.sorted()
    }

    /// The app may have written them since the book was opened.
    private func currentApprovals() async throws -> Data? {
        guard let state else { return approvals }
        return try await offMain { try state.bytes(BookClaim.approvals) }
    }

    // MARK: - Which book this is

    /// Carries out what the user says to `question`. The state (`stateFolder`, `approvals`) and `bookID` may be others
    /// afterwards; edits and Undo stay, and `project.json` gets the id with the next save. Throws `stillThere` when the
    /// other book has turned up meanwhile, and `alreadyOpen` when it is open.
    public func answer(_ answer: BookAnswer) async throws {
        try await editing {
            guard question != nil, let state, let home else { throw BookError.nothingToAnswer }
            guard interrupted == nil else { throw BookError.saveInterrupted("Save the book first.") }
            let (locations, folder) = (self.locations, try await locate().path)
            let (result, approvals) = try await offMain {
                if try PendingSave.find(state: state) != nil { throw BookError.saveInterrupted("Save the book first.") }
                var claim = BookClaim(folder, locations)
                let result = try claim.answer(answer, state, home)
                return (result, try result.state.bytes(BookClaim.approvals))
            }
            if result.state != state { bookID = result.state.name }
            (self.state, self.home, self.approvals, question) = (result.state, result.home, approvals, nil)
            if let lock = result.lock { self.lock = lock }
            renewID()
            for notice in result.notices { report.yield(.notice(notice)) }
        }
    }

    // MARK: - Changes from outside

    /// Looks at the folder now. The session does so by itself when the system reports a change, and when a save meets one;
    /// volumes that report none (network shares) need it when the app becomes active.
    public func checkOutside() async {
        await enter()
        defer { leave() }
        await look()
    }

    public enum Side: Sendable { case mine, outside }

    /// Decides about a reported change. `.mine` keeps the session's version, which the next `save` writes over the other.
    /// `.outside` takes the version on disk; it is a step of Undo, so the unsaved edits it replaces are not lost.
    public func resolve(_ id: OutsideChange.ID, keeping side: Side) async throws -> BookCommit {
        try await editing {
            guard let (change, theirs) = outside, change.id == id else { throw BookError.staleRevision }
            if side == .outside, let problem = change.problem { throw problem }
            for path in change.paths { disk.documents[path] = theirs[path] }
            outside = nil
            guard side == .outside else { return BookCommit(snapshot: snapshot, paths: [], reply: nil) }
            var documents = snapshot.documents
            let undo = change.paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) }
            for path in change.paths { documents[path] = path == BookPath.project ? theirs[path].map(keepingID) : theirs[path] }
            let edits = change.paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) }
            history.record(BookStep(label: "Use the Version on Disk", undo: Dictionary(uniqueKeysWithValues: undo),
                                    redo: Dictionary(uniqueKeysWithValues: edits)))
            publish(documents, snapshot.resources)
            return BookCommit(snapshot: snapshot, paths: change.paths, reply: nil)
        }
    }

    /// The same book at another place.
    private func settled(at folder: URL, _ resources: [String: FileStamp]) {
        snapshot = BookSnapshot(revision: snapshot.revision, folder: folder, documents: snapshot.documents, resources: resources)
        report.yield(.moved(folder))
        watch()
    }

    private func watch() {
        watcher = BookWatcher(snapshot.folder) { [weak self] in
            Task { [weak self] in await self?.changeSeen() }
        }
        // What changed between reading the book and now.
        Task { [weak self] in await self?.changeSeen() }
    }

    private func changeSeen() async {
        guard !lookPending else { return }
        lookPending = true
        await enter()
        defer { leave() }
        lookPending = false
        await look(patiently: true)
    }

    /// Whether the folder is still missing.
    private func lookAgain() async -> Bool {
        await enter()
        defer { leave() }
        if lost { await look() }
        return lost && !closed
    }

    /// Where the book is now; follows a rename, and a disk that was disconnected.
    private func locate() async throws -> URL {
        let (handle, identity, last) = (self.handle, self.identity, snapshot.folder)
        let (folder, new) = try await offMain { () -> (URL, FolderHandle?) in
            do { return (try handle.currentURL(), nil) } catch BookError.missing {
                // Its disk was disconnected, and is back.
                guard case .at(let path) = identity.place(lastSeen: last.path) else { throw BookError.missing }
                let folder = URL(fileURLWithPath: path, isDirectory: true)
                return (folder, try FolderHandle(folder))
            }
        }
        if let new { self.handle = new }
        if lost {
            lost = false
            report.yield(.found(folder))
            watch()
        }
        if folder.path != snapshot.folder.path {
            settled(at: folder, snapshot.resources)
            await noteHome()
        }
        return folder
    }

    private func readFolder() async throws -> BookDisk {
        let folder = try await locate()
        let (state, coordination) = (self.state, self.coordination)
        return try await offMain {
            try coordination.read(folder) { url in
                // Between a save that was interrupted and the next one, the folder is neither version.
                if let pending = try state.flatMap(PendingSave.find) {
                    throw BookError.interruptedSave("The save recorded in \(pending.path) is not finished yet.")
                }
                return try BookDisk.read(url)
            }
        }
    }

    /// Compares the folder with what the session knows of it. Files changed outside are taken in where the session has no
    /// unsaved edits of them (the two manifests count as one file); the others become a conflict.
    private func look(patiently: Bool = false) async {
        guard !closed else { return }
        var found: BookDisk
        var problem: BookError?
        do {
            found = try await readFolder()
            problem = try await self.problem(with: found)
            if patiently && problem != nil {
                // Most likely caught in the middle of being written.
                try await Task.sleep(nanoseconds: 300_000_000)
                found = try await readFolder()
                problem = try await self.problem(with: found)
            }
        } catch BookError.missing {
            if !lost {
                report.yield(.missing)
                lost = true
                // Nothing tells that a disk is connected again.
                Task { [weak self] in
                    repeat { try? await Task.sleep(nanoseconds: 2_000_000_000) } while await self?.lookAgain() == true
                }
            }
            return
        } catch BookError.closed {
            return
        } catch {
            let failure = error as? BookError ?? .unreadable(file: snapshot.folder.lastPathComponent, reason: error.localizedDescription)
            if failure != lastFailure { report.yield(.failed(failure)) }
            lastFailure = failure
            return
        }
        lastFailure = nil

        await takeID(from: found)
        if changes(from: disk.documents, to: found.documents).isDisjoint(with: [BookPath.project]) {
            // Also when it only got its id.
            disk.documents[BookPath.project] = found.documents[BookPath.project]
        }
        let changed = Self.differing(found.documents, disk.documents)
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
            publish(documents, found.resources)
            report.yield(.reloaded(snapshot.revision, paths: shown.sorted()))
        }

        if contested.isEmpty {
            if outside != nil { report.yield(.conflictEnded) }
            outside = nil
        } else {
            let theirs = found.documents.filter { contested.contains($0.key) }
            let paths = contested.sorted()
            if let outside, outside.change.paths == paths, outside.change.problem == problem, outside.documents == theirs { return }
            let change = OutsideChange(id: UUID(), paths: paths, problem: problem)
            outside = (change, theirs)
            report.yield(.conflict(change))
        }
    }

    /// Another Mac gave the book an id before this one did. It is taken, so that both agree, unless it is another book's here.
    private func takeID(from found: BookDisk) async {
        guard let home, let bookID, !home.assigned, BookFormat.id(of: disk.documents[BookPath.project]) != bookID,
              let id = BookFormat.id(of: found.documents[BookPath.project]), id != bookID, !home.aliases.contains(id) else { return }
        let place = BookClaim.url(id, locations).path
        // The state folder gets the name when the book is opened next.
        guard (try? await offMain({ Darwin.access(place, F_OK) != 0 })) == true else { return }
        self.bookID = id
        renewID()
    }

    /// Why the manifests on disk cannot be shown; nil also when they are the ones the session knows.
    private func problem(with found: BookDisk) async throws -> BookError? {
        guard BookPath.manifests.contains(where: { found.documents[$0] != disk.documents[$0] }) else { return nil }
        do {
            try BookFormat.check(found.documents)
            let (rules, book) = (self.rules, BookSnapshot(revision: snapshot.revision, folder: snapshot.folder, documents: found.documents,
                                                          resources: found.resources))
            try await ask { try await rules.validate(book) }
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

    // MARK: - Asking the rules

    private var closing = false
    /// Gives up each call that runs, with an error for whoever waits.
    private var calls: [UUID: @Sendable (Error) -> Void] = [:]

    private func ask<Answer: Sendable>(_ question: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        guard !closing else { throw BookError.closed }
        let (id, call) = (UUID(), RulesCall<Answer>())
        calls[id] = { call.end(.failure($0)) }
        defer { calls[id] = nil }
        return try await call.run(within: rulesPatience, question)
    }

    // MARK: - Turns

    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// First come, first served. An actor alone does not give that: it lets others in at every `await`.
    private func enter() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    private func editing<T>(_ body: () async throws -> T) async throws -> T {
        await enter()
        defer { leave() }
        guard !closed else { throw BookError.closed }
        guard access == .edit else { throw BookError.readOnly }
        return try await body()
    }
}
