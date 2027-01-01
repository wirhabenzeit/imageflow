import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// What the next save of the session's own waits for.
struct SaveTimers {
    /// The pause after the last edit; the longest wait since the first; and the wait after a failure, instead of both.
    private var pause: Task<Void, Never>?, limit: Task<Void, Never>?, retry: Task<Void, Never>?

    /// `failures`: how many saves have failed in a row. `after`: saves after so many seconds, unless it is cancelled.
    mutating func set(edited: Bool, failures: Int, _ saving: BookSaving, after: (TimeInterval) -> Task<Void, Never>) {
        guard failures == 0 else {
            for timer in [pause, limit] { timer?.cancel() }
            (pause, limit) = (nil, nil)
            if retry == nil, let wait = saving.wait(afterFailures: failures) { retry = after(wait) }
            return
        }
        if edited || pause == nil {
            pause?.cancel()
            pause = after(saving.pause)
        }
        if limit == nil { limit = after(saving.longest) }
    }
    mutating func cancel() {
        for timer in [pause, limit, retry] { timer?.cancel() }
        (pause, limit, retry) = (nil, nil, nil)
    }
}

/// When the session saves by itself, how it saves, and the history of saves.
extension BookSession {
    func schedule(_ edited: Bool) {
        // The end of a save, also of one that still waits for its turn, a decision and the return of the folder come here again.
        guard saving.automatic, access == .edit, !closed, closing == 0, hasUnsavedEdits, !queued, writing == nil, outside == nil, !lost else {
            return timers.cancel()
        }
        timers.set(edited: edited, failures: failures, saving, after: after)
    }

    private func after(_ seconds: TimeInterval) -> Task<Void, Never> {
        Task { [weak self, end = saving.timer(seconds)] in
            do { try await end() } catch { return }
            guard !Task.isCancelled else { return }
            await self?.due()
        }
    }

    private func due() {
        timers.cancel()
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
    func alarm(_ limit: TimeInterval) -> Task<Void, Error> {
        Task { [end = saving.timer(limit)] in try await end() }
    }

    /// Runs in a task of its own, so that a caller who is cancelled or gives up, when `alarm` ends, does not stop a save half-way. The
    /// error of a save that nobody waits for any more is told as an event.
    func bounded<Answer: Sendable>(_ alarm: Task<Void, Error>?, _ work: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        let task = Task { try await work() }
        guard let alarm else { return try await task.value }
        let call = FirstAnswer<Answer>()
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
    func telling<T>(_ body: (BookSaver.Found) async throws -> T) async throws -> T {
        let told = BookSaver.Found()
        defer {
            for notice in told.all { say(.notice(notice)) }
            // What a pull kept was written down for the next opening, in case this one does not get to say it.
            if !told.all.isEmpty, let state { KeptFiles.forget(state) }
        }
        return try await body(told)
    }

    /// What an interrupted save has put in place is ours. Whatever else is there, `reconcile` compares with what was there before.
    func takeInterrupted(_ found: BookDisk) {
        guard let target = interrupted else { return }
        for path in interruptedPaths where found.documents[path] == target.documents[path] { disk.documents[path] = target.documents[path] }
    }

    // MARK: The history of saves

    /// Writes down the edits up to `last`, which are on disk now or were taken back there. Needs a turn in `files`. **Only after the save**: an edit in the history
    /// counts as made, so an agent that asks for it again is told so. A crash in between leaves an edit without its line; asked for again, it is refused as chosen
    /// against an older book. What cannot be written is tried again with the next save; the book is safe all the same.
    func writeHistory(upTo last: String?) async {
        guard let last, let end = unrecorded.lastIndex(where: { $0.id == last }), let state else { return }
        for index in 0...end { unrecorded[index].isSaved = true }
        let edits = Array(unrecorded[0...end]), early = isLegacy ? snapshot.folder.path + "/.imageflow/history" : nil
        guard (try? await offMain { try SaveLedger(state: state, legacyFolder: early).append(BookCheckpoint.lines(edits)) }) != nil else { return }
        // Edits made meanwhile may have pushed out the first of them.
        unrecorded.removeAll { one in edits.contains { $0.id == one.id } }
    }

    /// Takes edits that are not on disk out of the history of saves: the version on disk is used instead. One that Undo brought back and that has been saved since stays.
    func drop(_ edits: [BookCheckpoint]) {
        let gone = Set(unrecorded.filter { !$0.isSaved }.map(\.id)).intersection(edits.map(\.id))
        discarded.formUnion(gone)
        unrecorded.removeAll { gone.contains($0.id) }
    }
    /// They are in the book again, which the next save writes.
    func bringBack(_ edits: [BookCheckpoint]) {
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
}
