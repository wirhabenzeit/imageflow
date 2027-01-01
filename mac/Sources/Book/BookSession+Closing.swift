import Foundation
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowLocations

/// Closing, with and without what is unsaved.
extension BookSession {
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
    func letIn() {
        for one in atTheDoor { one.resume() }
        atTheDoor = []
    }

    /// Waits for the edits in the queues. Not if somebody else is closing the book already: those edits wait for the outcome themselves.
    private func drain(_ alarm: Task<Void, Error>) async throws {
        let waits = queues.all
        guard closing == 0, !waits.isEmpty else { return }
        let (id, call) = (UUID(), FirstAnswer<Void>())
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
        let answer = try? await FirstAnswer<Bool>.answer(within: .seconds(1)) {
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
        timers.cancel()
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
        folderAccess = nil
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
}
