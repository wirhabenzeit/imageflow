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
    /// The folder is gone, or its volume. The session keeps the book in memory.
    case missing
    /// The folder could not be read. The session keeps the last good book.
    case failed(BookError)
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
    private let handle: FolderHandle
    private let state: StateFolder?
    private var lock: WriterLock?
    private var watcher: BookWatcher?

    private var snapshot: BookSnapshot
    /// The folder as the session last read or wrote it. Edits are unsaved where `snapshot` differs, and a file on disk was
    /// changed outside where it differs.
    private var disk: BookDisk
    private var history = BookHistory()
    private var outside: (change: OutsideChange, documents: [String: Data])?
    /// What a save was writing that could neither end nor be taken back; its record in the state folder finishes it.
    private var interrupted: [String: Data]?
    private var closed = false
    private var lost = false
    private var lastFailure: BookError?
    private var lookPending = false
    /// Tests stop saves with it.
    var probe: @Sendable (SaveStep) throws -> Void = { _ in }
    func setProbe(_ probe: @escaping @Sendable (SaveStep) throws -> Void) { self.probe = probe }

    // MARK: - Opening

    /// Opens the book at `folder`. `stateRoot` is where state of this Mac is kept, one folder per book: in the app the
    /// `persistence` folder of Electron's Application Support folder, or a folder of its own for a disposable copy.
    ///
    /// For editing, it takes the book's writer lock and first finishes a save that was interrupted. Read-only, it writes
    /// nothing anywhere, and refuses a book with an interrupted save.
    public static func open(_ folder: URL, stateRoot: URL, rules: any BookRules, access: BookAccess = .edit) async throws -> BookSession {
        let opened = try await offMain { try Opened(folder, stateRoot: stateRoot, access: access) }
        let snapshot = BookSnapshot(revision: .next(), folder: opened.folder, documents: opened.disk.documents, resources: opened.disk.resources)
        try await rules.validate(snapshot)
        let session = BookSession(opened, snapshot, rules, access)
        await session.watch()
        return session
    }

    private struct Opened: Sendable {
        let folder: URL
        let handle: FolderHandle
        let state: StateFolder?
        let lock: WriterLock?
        let disk: BookDisk

        init(_ given: URL, stateRoot: URL, access: BookAccess) throws {
            guard let path = try? BookFiles.realPath(given.path), let info = try? BookFiles.info(path) else {
                throw BookError.notABook("There is nothing at \(given.path).")
            }
            guard BookFiles.isDirectory(info) else { throw BookError.notABook("\(given.lastPathComponent) is not a folder.") }
            folder = URL(fileURLWithPath: path, isDirectory: true)
            handle = try FolderHandle(folder)
            // Before anything is written for it anywhere: a folder that is no book gets no state folder.
            for name in [BookPath.project, BookPath.photos] where try BookFiles.infoIfPresent(path + "/" + name) == nil {
                throw BookError.notABook("Missing book file: \(name).")
            }
            state = try StateFolder(root: stateRoot, book: folder, creating: access == .edit)
            lock = access == .edit ? try state.map(WriterLock.init) : nil
            if try state?.hasUnfinishedSync() == true { throw BookError.unfinishedSync }
            if access == .edit, let state {
                try Coordinated.write(folder) { _ = try BookSaver(folder: $0.path, state: state).recover() }
            } else if let pending = try PendingSave.find(folder: path, state: state) {
                throw BookError.interruptedSave("This book has an interrupted save. Open it for editing once to finish \(pending.path).")
            }
            disk = try Coordinated.read(folder) { try BookDisk.read($0) }
            try BookFormat.check(disk.documents)
        }
    }

    private init(_ opened: Opened, _ snapshot: BookSnapshot, _ rules: any BookRules, _ access: BookAccess) {
        (events, report) = AsyncStream.makeStream()
        (handle, state, lock, disk) = (opened.handle, opened.state, opened.lock, opened.disk)
        (self.snapshot, self.rules, self.access) = (snapshot, rules, access)
    }

    /// Stops watching and gives the book free. Unsaved edits are dropped: the caller saves first, or asks.
    public func close() async {
        await enter()
        defer { leave() }
        closed = true
        watcher = nil
        lock = nil
        report.finish()
    }

    // MARK: - Reading

    public var current: BookState {
        BookState(snapshot: snapshot, history: history.state, hasUnsavedEdits: !unsaved.isEmpty, outsideChange: outside?.change)
    }

    private var unsaved: Set<String> { Self.differing(snapshot.documents, disk.documents) }

    private static func differing<Value: Equatable>(_ a: [String: Value], _ b: [String: Value]) -> Set<String> {
        Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }
    }

    // MARK: - Editing

    /// Has the rules carry out `commands` and commits what they return as a new revision, in memory. `revision` is the one
    /// the caller chose the edit against: if the book has moved on by the time it is the edit's turn, it is refused.
    public func apply(_ commands: Data, basedOn revision: BookRevision, context: RulesContext = RulesContext()) async throws -> BookCommit {
        try await editing {
            guard revision == snapshot.revision else { throw BookError.staleRevision }
            let change = try await rules.apply(commands, to: snapshot, context: context)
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
            let change = untouched ? BookChange(edits: step.edits(direction), label: step.label)
                : try await rules.replay(step, direction, on: snapshot, context: context)
            return try await commit(change) { history, _ in history.move(direction) }
        }
    }

    private func commit(_ change: BookChange, _ remember: (inout BookHistory, BookStep) -> Void) async throws -> BookCommit {
        var documents = snapshot.documents
        var undo: [String: FileEdit] = [:], redo: [String: FileEdit] = [:]
        for (path, edit) in change.edits {
            var bytes: Data?
            if case .write(let data) = edit { bytes = data }
            guard bytes != documents[path] else { continue }
            try check(path, bytes)
            undo[path] = documents[path].map(FileEdit.write) ?? .remove
            redo[path] = edit
            documents[path] = bytes
        }
        if !BookPath.manifests.isDisjoint(with: redo.keys) {
            do { try BookFormat.check(documents) } catch { throw BookError.invalidChange(error.localizedDescription) }
        }
        remember(&history, BookStep(label: String(change.label.prefix(160)), undo: undo, redo: redo))
        if !redo.isEmpty {
            publish(documents, snapshot.resources)
            // The edit may have ended a conflict, or made one of a change that had none.
            if outside != nil { await look() }
        }
        return BookCommit(snapshot: snapshot, paths: redo.keys.sorted(), reply: change.reply)
    }

    private func check(_ path: String, _ bytes: Data?) throws {
        guard BookPath.isDocument(path) else { throw BookError.invalidChange("The rules may not write \(path).") }
        guard bytes != nil || !BookPath.manifests.contains(path) else { throw BookError.invalidChange("A book cannot be without \(path).") }
        guard (bytes?.count ?? 0) <= BookPath.maximumSize(path) else { throw BookError.invalidChange("\(path) is too large.") }
        // On a volume that ignores case, a new name would be another file's.
        if snapshot.documents[path] == nil {
            let taken = Array(snapshot.documents.keys) + Array(snapshot.resources.keys)
            guard !taken.contains(where: { $0.compare(path, options: .caseInsensitive) == .orderedSame }) else {
                throw BookError.invalidChange("The book has a file \(path) already.")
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
                let (state, probe, folder) = (self.state!, self.probe, try await locate())
                if let target = interrupted {
                    try await offMain {
                        try Coordinated.write(folder) { _ = try BookSaver(folder: $0.path, state: state, probe: probe).recover() }
                    }
                    (disk.documents, interrupted) = (target, nil)
                }
                if let change = outside?.change { throw BookError.unresolvedConflict(change.paths) }
                let target = snapshot.documents
                let changed = unsaved
                guard !changed.isEmpty else { return }
                // The manifests are one thing: neither is saved beside a version of the other the session has not seen.
                let paths = changed.isDisjoint(with: BookPath.manifests) ? changed : changed.union(BookPath.manifests)
                let changes = paths.map { FileChange(path: $0, before: disk.documents[$0], after: target[$0]) }
                do {
                    try await offMain {
                        try Coordinated.write(folder) { url in
                            let saver = BookSaver(folder: url.path, state: state, probe: probe)
                            // A finished save whose record could not be removed.
                            if try PendingSave.find(folder: url.path, state: state) != nil { try saver.recover() }
                            try saver.save(changes)
                        }
                    }
                    disk.documents = target
                    return
                } catch BookError.changedOutside(let paths) {
                    await look()
                    if outside == nil && attempt == 3 { throw BookError.changedOutside(paths) }
                } catch let error as BookError {
                    if case .saveInterrupted = error { interrupted = target }
                    throw error
                }
            }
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
            let edits = change.paths.map { ($0, theirs[$0].map(FileEdit.write) ?? .remove) }
            var documents = snapshot.documents
            let undo = change.paths.map { ($0, documents[$0].map(FileEdit.write) ?? .remove) }
            for path in change.paths { documents[path] = theirs[path] }
            history.record(BookStep(label: "Use the Version on Disk", undo: Dictionary(uniqueKeysWithValues: undo),
                                    redo: Dictionary(uniqueKeysWithValues: edits)))
            publish(documents, snapshot.resources)
            return BookCommit(snapshot: snapshot, paths: change.paths, reply: nil)
        }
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

    /// Where the book is now; follows a rename.
    private func locate() async throws -> URL {
        let handle = self.handle
        let folder = try await offMain { try handle.currentURL() }
        lost = false
        if folder.path != snapshot.folder.path {
            snapshot = BookSnapshot(revision: snapshot.revision, folder: folder, documents: snapshot.documents, resources: snapshot.resources)
            report.yield(.moved(folder))
            watch()
        }
        return folder
    }

    private func readFolder() async throws -> BookDisk {
        let folder = try await locate()
        let state = self.state
        return try await offMain {
            try Coordinated.read(folder) { url in
                // Between a save that was interrupted and the next one, the folder is neither version.
                if let pending = try PendingSave.find(folder: url.path, state: state) {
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
            problem = await self.problem(with: found)
            if patiently && problem != nil {
                // Most likely caught in the middle of being written.
                try await Task.sleep(nanoseconds: 300_000_000)
                found = try await readFolder()
                problem = await self.problem(with: found)
            }
        } catch BookError.missing {
            if !lost { report.yield(.missing) }
            lost = true
            return
        } catch {
            let failure = error as? BookError ?? .unreadable(file: snapshot.folder.lastPathComponent, reason: error.localizedDescription)
            if failure != lastFailure { report.yield(.failed(failure)) }
            lastFailure = failure
            return
        }
        lastFailure = nil

        let changed = Self.differing(found.documents, disk.documents)
        let unlike = Self.differing(found.documents, snapshot.documents)
        var contested = changed.intersection(unsaved).intersection(unlike).subtracting(BookPath.manifests)
        if !changed.isDisjoint(with: BookPath.manifests),
           problem != nil || !unsaved.isDisjoint(with: BookPath.manifests) && !unlike.isDisjoint(with: BookPath.manifests) {
            contested.formUnion(BookPath.manifests)
        }

        let taken = changed.subtracting(contested)
        let files = Self.differing(found.resources, disk.resources)
        var documents = snapshot.documents
        for path in taken {
            documents[path] = found.documents[path]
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

    /// Why the manifests on disk cannot be shown; nil also when they are the ones the session knows.
    private func problem(with found: BookDisk) async -> BookError? {
        guard BookPath.manifests.contains(where: { found.documents[$0] != disk.documents[$0] }) else { return nil }
        do {
            try BookFormat.check(found.documents)
            try await rules.validate(BookSnapshot(revision: snapshot.revision, folder: snapshot.folder, documents: found.documents,
                                                  resources: found.resources))
            return nil
        } catch {
            return error as? BookError ?? .unreadable(file: BookPath.project, reason: error.localizedDescription)
        }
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
