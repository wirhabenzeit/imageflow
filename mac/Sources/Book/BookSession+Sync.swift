import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Synced versions of the book: taking one in (`PullRun`), finishing one that was cut off, and what the sync engine asks (`SyncAccess.swift`).
extension BookSession {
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
    /// Returns when `beginEdit` throws no more, as no synced version is being put in place. Throws when that is not so by `end`, when the asking task is cancelled, or with the book.
    public nonisolated func mayBeginEdit(by end: ContinuousClock.Instant) async throws { try await openEdits.letGone(by: end) }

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
                let (id, call) = (UUID(), FirstAnswer<Void>())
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
            validated = book.held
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
            publish(documents, resources)
            say(.reloaded(snapshot.revision, paths: paths))
        }
        changed()
        return paths
    }

    /// Goes on with a pull that could not end. Needs a turn in `files`; throws when it still cannot.
    func finishPull() async throws {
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
    func clearSign() async {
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

    func schedulePull() {
        guard pull != nil, saving.automatic, !closed, !lost, pullRetry == nil, let seconds = saving.wait(afterFailures: pullFailures) else { return }
        pullRetry = Task { [weak self, end = saving.timer(seconds)] in
            do { try await end() } catch { return }
            await self?.pullDue()
        }
    }
    private func pullDue() async {
        pullRetry = nil
        await checkOutside()
    }

    // MARK: For a sync engine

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
}
