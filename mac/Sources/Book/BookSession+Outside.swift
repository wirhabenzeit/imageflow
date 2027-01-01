import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Changes that other programs make to the folder.
extension BookSession {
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
            publish(documents, snapshot.resources)
            (step.before, step.after, step.dropped) = (before.held, snapshot.held, dropped)
            history.record(step)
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
    func settled(at folder: URL, _ resources: [String: FileStamp]) {
        snapshot = BookSnapshot(revision: snapshot.revision, folder: folder, bookID: snapshot.bookID, documents: snapshot.documents, resources: resources, held: [snapshot.held])
        updateReport.moved(snapshot)
        say(.moved(folder))
        watch()
    }

    func watch() {
        #if os(macOS)
        guard case .watched = outsideChanges else { return }
        watcher?.cancel()
        watcher = Task { [weak self, changes = FolderChanges.stream(in: [snapshot.folder.path])] in
            for await _ in changes { await self?.changeSeen() }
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
    func locateIfThere() async throws -> URL? {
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
    func reconcile(_ found: BookDisk, _ problem: BookError?) {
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
            publish(documents, found.resources)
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
    func problem(with found: BookDisk) async throws -> BookError? {
        guard BookPath.manifests.contains(where: { found.documents[$0] != disk.documents[$0] }) else { return nil }
        do {
            try BookFormat.check(found.documents)
            let (rules, book) = (self.rules, BookSnapshot(revision: .next(), folder: snapshot.folder, bookID: bookID, documents: found.documents,
                                                          resources: found.resources))
            try await ask(forEdit: false) { try await rules.validate(book) }
            validated = book.held
            return nil
        } catch BookError.closed {
            throw BookError.closed
        } catch {
            return error as? BookError ?? .unreadable(file: BookPath.project, reason: error.localizedDescription)
        }
    }
}
