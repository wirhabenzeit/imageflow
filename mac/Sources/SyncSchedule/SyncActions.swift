import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowSync

/// What the user asks for. Each of these ends or waits for a sync that is under way, and none begins by itself meanwhile. What fails throws, for the app to say; how the book stands
/// is in its status.
extension SyncScheduler {
    /// `storage`: the one the user was asked about, if they were.
    /// `endsWithBook`: it is cancelled when the storage becomes another one, and as the book closes, if it takes too long then. Whoever asked gets a `CancellationError`.
    private func perform<Answer: Sendable>(_ id: OpenBookID, on storage: SyncStorageID? = nil, cuttingOff: Bool = false, endsWithBook: Bool = false, _ body: @escaping @Sendable (isolated SyncScheduler, Book, SyncEngine) async throws -> Answer) async throws -> Answer {
        if let storage { try check(storage) }
        guard let book = books[id], !book.isClosing else { throw SyncScheduleError.notOpen }
        guard let engine = book.engine else { throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "") }
        book.requests += 1
        book.timer?.cancel()
        book.status.isSyncing = true
        change(book)
        defer {
            book.requests -= 1
            book.status.isSyncing = book.requests > 0 || book.run != nil
            change(book)
            if books[id] === book { schedule(book) }
        }
        if cuttingOff {
            book.cutOff()
            follow(book)
        }
        // Those of now: what cuts this off is itself waited for by what comes next.
        let (before, run, own) = (book.before, book.run, UUID())
        let task = Task {
            await before?.value
            await run?.value
            try Task.checkCancellation()
            guard book.engine === engine else { throw CancellationError() }
            return try await body(self, book, engine)
        }
        if endsWithBook { book.asked[own] = Task { await withTaskCancellationHandler { _ = await task.result } onCancel: { task.cancel() } } }
        defer { book.asked[own] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    /// The same, for what ends like a sync.
    private func sync(_ id: OpenBookID, on storage: SyncStorageID? = nil, cuttingOff: Bool = false, _ body: @escaping @Sendable (SyncEngine) async throws -> SyncOutcome) async throws -> SyncOutcome {
        try await perform(id, on: storage, cuttingOff: cuttingOff, endsWithBook: true) { scheduler, book, engine in
            do {
                let outcome = try await body(engine)
                guard book.engine === engine, !book.isClosing else { return outcome }
                // It ends what had stopped the book, too.
                book.plan.asked()
                book.plan.wasDone()
                scheduler.take(outcome, book)
                return outcome
            } catch {
                // Its storage or its window has gone meanwhile, and nobody is to be told of what that broke.
                guard book.engine === engine, !book.isClosing else { throw CancellationError() }
                // One that was made before the sync failed is there, and nothing else would tell of it.
                book.status.take(copies: await engine.conflictCopies)
                book.status.decided = await engine.decided
                book.plan.wasCutOff()
                throw error
            }
        }
    }

    /// Sync Now: also after something had stopped the book's syncs or put them off. The status says what comes of it.
    public func syncNow(_ id: OpenBookID) {
        guard let book = books[id] else { return }
        book.plan.asked()
        book.status.originalsHaveNoRoom = false
        schedule(book)
    }
    /// A sync as Sync Now does it, for whoever waits for what comes of it.
    public func sync(_ id: OpenBookID) async throws -> SyncOutcome { try await sync(id) { try await $0.sync() } }
    /// What a sync would do now (`SyncEngine.look`). A divergence that is found is the book's status from then on, as it would be after a sync.
    public func look(_ id: OpenBookID) async throws -> SyncLook {
        guard let book = books[id], !book.isClosing else { throw SyncScheduleError.notOpen }
        guard let engine = book.engine else { throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "") }
        let found = try await engine.look()
        // What syncs meanwhile says more.
        guard books[id] === book, book.engine === engine, !book.isClosing, book.run == nil, book.requests == 0 else { return found }
        if case .ends(.diverged(let divergence)) = found {
            book.status.state = .diverged(divergence)
            book.status.lastLooked = clock.date()
            change(book)
        }
        return found
    }
    /// Whether the book is just what was synced last (`SyncEngine.isAsSynced`). Says it at once, and saves nothing.
    public func isAsSynced(_ id: OpenBookID) async -> Bool { await books[id]?.engine?.isAsSynced() ?? false }
    /// The app has settled which book this is (`BookSession.answer`).
    public func questionAnswered(_ id: OpenBookID) async {
        guard let book = books[id] else { return }
        await connect(book)
    }
    /// Whether the storage has this book, or had it: what `BookQuestion.Kind.unseen` depends on.
    public func isKnown(_ bookID: String) async throws -> Bool { try await SyncEngine.isKnown(bookID, to: remote()) }

    /// The book syncs from now on, on this Mac. `off(.otherRemote)` for one that has its history with other storage: nothing is done then.
    @discardableResult
    public func turnOn(_ id: OpenBookID, on storage: SyncStorageID) async throws -> SyncOutcome {
        try check(storage)
        let book = books[id], engine = book?.engine
        // It is no longer off: if the book closes now, the rest goes without a window.
        if engine != nil, book?.isClosing == false { book?.status.state = .notYetKnown }
        do { return try await sync(id, on: storage, cuttingOff: true) { try await $0.start() } } catch {
            // Whether it has begun is in the book's record. Where it has, it goes on by itself.
            if let book, let engine, books[id] === book, book.engine === engine, !book.isClosing { await connect(book) }
            throw error
        }
    }
    /// `SyncEngine.startAnew`: for one that is `off(.otherRemote)`, `off(.otherAccount)` or `deleted`, once the user has said so. `asAnotherBook`: they were
    /// asked about one that was deleted, which this storage takes nothing more for. Where that is not how it stands (any more), nothing is done (`changedMeanwhile`).
    @discardableResult
    public func startAnew(_ id: OpenBookID, asAnotherBook: Bool, on storage: SyncStorageID) async throws -> SyncOutcome {
        guard let known = books[id] else { throw SyncScheduleError.notOpen }
        let bookID = await known.book.session.bookID?.lowercased()
        try check(storage)
        guard let book = books[id] else { throw SyncScheduleError.notOpen }
        switch book.status.state {
        case .deleted where asAnotherBook, .off(.otherRemote) where !asAnotherBook, .off(.otherAccount) where !asAnotherBook: break
        default: throw SyncScheduleError.changedMeanwhile
        }
        let engine = book.engine, before = book.status.state, account = bookID.flatMap { accounts[$0] }
        // Whose it was before no longer counts.
        if let bookID { accounts[bookID] = nil }
        if engine != nil, !book.isClosing { book.status.state = .notYetKnown }
        do {
            return try await sync(id, on: storage, cuttingOff: true) { try await $0.startAnew(asAnotherBook: asAnotherBook) }
        } catch {
            if books[id] === book, book.engine === engine, !book.isClosing {
                // Whether it has begun is in the book's record.
                let record = try? await book.book.session.syncRecord()
                if record?.lastSynced == nil, record?.isEnabled == true { await connect(book) } else {
                    if let bookID { accounts[bookID] = account }
                    book.plan.stop()
                    book.status.state = before
                    change(book)
                }
            }
            throw error
        }
    }
    /// It does not any more, on this Mac. The book stays here and on the remote.
    public func turnOff(_ id: OpenBookID, on storage: SyncStorageID) async throws {
        try await perform(id, on: storage, cuttingOff: true) { _, book, engine in
            do { try await engine.stop() } catch {
                book.plan.wasCutOff()
                throw error
            }
            book.plan.stop()
            book.status.state = .off(.stopped)
        }
    }

    /// The same without asking the storage, which may be out of reach, not known yet, or none: for a book that may not sync any more (docs/decisions/0012). Nothing for one that does not.
    public func endHere(_ id: OpenBookID) async throws {
        guard let book = books[id] else { throw SyncScheduleError.notOpen }
        book.requests += 1
        book.cutOff()
        book.plan.stop()
        defer {
            book.requests -= 1
            if books[id] === book { schedule(book) }
        }
        // One that was just being started has said so in the record by then.
        await book.before?.value
        let session = book.book.session, record = try? await session.syncRecord()
        if let record, record.isEnabled != false, record.remoteID != nil || record.lastSynced != nil || record.abandoned != nil { try await session.change(syncRecord: .stop) }
        // How it stands is in the record.
        await connect(book)
    }

    /// Decides a divergence (`SyncEngine.resolve`). If the book or the remote has changed since, nothing is done, and the outcome and the status have the divergence as it is now.
    @discardableResult
    public func resolve(_ id: OpenBookID, _ divergence: SyncDivergence.ID, choices: MergeChoices, keepingCopy: Bool = false) async throws -> SyncOutcome {
        try await sync(id) { try await $0.resolve(divergence, choices: choices, keepingCopy: keepingCopy) }
    }
    /// `SyncEngine.keepBoth`. The copies are in the outcome and in the status.
    @discardableResult
    public func keepBoth(_ id: OpenBookID, _ divergence: SyncDivergence.ID, goingOnWith version: SyncDivergence.Version.ID? = nil) async throws -> SyncOutcome {
        try await sync(id) { try await $0.keepBoth(divergence, goingOnWith: version) }
    }
    public func noticeWasShown(_ id: OpenBookID) async throws {
        guard let book = books[id] else { return }
        try await book.book.session.change(syncRecord: .toldOfAbandoned)
        book.status.notice = nil
        change(book)
    }

    /// Gets originals that this Mac lacks, of these photos or of the whole book. Beside any sync. The progress is in the status, and the end of the asking task ends it.
    public func fetchOriginals(_ id: OpenBookID, of photos: Set<String>? = nil) async throws -> FetchedOriginals { try await fetch(id, of: photos, from: nil) }
    /// The same from the storage that the book synced with before there was another. It is only read, and no file here is replaced. `SyncEngineError.notSynced` when it is not that one.
    public func fetchMissingOriginals(_ id: OpenBookID, from other: SyncRemote) async throws -> FetchedOriginals { try await fetch(id, of: nil, from: other) }
    private func fetch(_ id: OpenBookID, of photos: Set<String>?, from other: SyncRemote?) async throws -> FetchedOriginals {
        guard let book = books[id], !book.isClosing else { throw SyncScheduleError.notOpen }
        guard let engine = other.map({ SyncEngine(book.book.session, $0, pictures: book.book.pictures, options: .init(mac: mac)) }) ?? book.engine else {
            throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "")
        }
        let own = UUID(), fetch = Task { [weak self] in
            let show: @Sendable (SyncProgress) async -> Void = { [weak self] progress in await self?.fetching(progress, id, own) }
            return try await other == nil ? engine.fetchOriginals(of: photos, progress: show) : engine.fetchMissingOriginals(progress: show)
        }
        book.fetches[own] = fetch
        defer {
            book.fetches[own] = nil
            if book.fetches.isEmpty { book.status.fetching = nil }
            change(book)
        }
        return try await withTaskCancellationHandler { try await fetch.value } onCancel: { fetch.cancel() }
    }
    private func fetching(_ progress: SyncProgress, _ id: OpenBookID, _ own: UUID) {
        guard let book = books[id], book.fetches[own] != nil else { return }
        book.status.fetching = progress
        change(book)
    }

    /// Asked for before `deleteFromRemote`: what goes with the book, as the remote says now. Throws when it cannot be asked.
    public func deletionWarning(_ id: OpenBookID, on storage: SyncStorageID) async throws -> SyncDeletionWarning {
        try check(storage)
        guard let book = books[id] else { throw SyncScheduleError.notOpen }
        // The storage was another one just now.
        guard let engine = book.engine else { throw SyncScheduleError.changedMeanwhile }
        return try await engine.deletionWarning()
    }
    /// Deletes the book from the remote, for every Mac, and turns its sync off here. `SyncEngineError.warningOutdated` when more would go by now than the user was told of: they are
    /// asked again. After `SyncRemoteError.deletionFailed(started: true)` it is called again to finish.
    public func deleteFromRemote(_ id: OpenBookID, after warning: SyncDeletionWarning, on storage: SyncStorageID) async throws {
        try await perform(id, on: storage, cuttingOff: true) { _, book, engine in
            do { try await engine.deleteFromRemote(after: warning) } catch {
                // The next sync says how it stands now.
                book.plan.wasCutOff()
                throw error
            }
            // One that synced elsewhere still says so.
            guard warning.isSyncedHere else { return book.plan.wasCutOff() }
            book.plan.stop()
            book.status.state = .off(.stopped)
        }
    }

    // MARK: - Books without a window

    /// `turnOff`, `deletionWarning` and `deleteFromRemote` for a book of this Mac that is not open. `BookError.alreadyOpen` for one that is.
    public func turnOff(closed folder: URL, on storage: SyncStorageID) async throws { try await withClosed(folder, on: storage, endsSync: true) { try await $0.stop() } }
    public func deletionWarning(closed folder: URL, on storage: SyncStorageID) async throws -> SyncDeletionWarning {
        try await withClosed(folder, on: storage, endsSync: false) { try await $0.deletionWarning() }
    }
    public func deleteFromRemote(closed folder: URL, after warning: SyncDeletionWarning, on storage: SyncStorageID) async throws {
        _ = try await withClosed(folder, on: storage, endsSync: warning.isSyncedHere) { try await $0.deleteFromRemote(after: warning) }
    }
    /// The same for a book that this Mac does not have.
    public func deletionWarning(of bookID: String, on storage: SyncStorageID) async throws -> SyncDeletionWarning {
        try check(storage)
        return try await SyncEngine.deletionWarning(of: bookID, on: remote())
    }
    public func deleteFromRemote(_ bookID: String, after warning: SyncDeletionWarning, on storage: SyncStorageID) async throws {
        try check(storage)
        try await SyncEngine.delete(bookID, from: remote(), after: warning, now: clock.date())
    }

    // MARK: - What is on the remote

    private func remote() throws -> SyncRemote {
        guard case .ready(let remote, _) = storage else { throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "") }
        return remote
    }
    public func remoteBooks() async throws -> [SyncRemote.Listing] { try await remote().library() }
    public func cover(of listing: SyncRemote.Listing) async throws -> Data? { try await remote().cover(of: listing) }
    /// The Mac that sent the latest version, where that is known.
    public func mac(of listing: SyncRemote.Listing) async throws -> String? { try await remote().mac(of: listing) }
    /// Makes a book of one that is only on the remote, at `folder`, and the app opens it like any other. `staging` is a folder of the app's own that outlives a failure, after which the
    /// same call goes on. The errors are those of `BookDownload`.
    public func download(_ bookID: String, to folder: URL, staging: URL, previews: (any SyncPictures)? = nil, templates: (any SyncTemplateBundles)? = nil, progress: (@Sendable (SyncProgress) async -> Void)? = nil) async throws {
        var account: String?
        if case .ready(_, let own) = storage { account = own }
        try await BookDownload(from: remote(), account: account, locations: locations, staging: staging).download(bookID, to: folder, previews: previews, templates: templates, progress: progress)
    }
    /// `SyncRepair.fetchLostFiles`, for a book that did not open. True when it opens now. Called before `failedToOpen`, or between a `willOpen` and its end.
    /// `locations`: where the state of this book is, if not where that of the others is.
    public func fetchLostFiles(of folder: URL, locations own: BookLocations? = nil) async throws -> Bool {
        try await SyncEngine.fetchLostFiles(of: folder, locations: own ?? locations, from: remote())
    }

    /// What a book takes up on the remote.
    public func usage(_ bookID: String) async throws -> SyncRemote.Usage { try await remote().usage(bookID) }

    /// Deletes nothing. A book of this Mac is left alone while the remote does not have all of it: that it is about to name something again nobody else can know.
    public func planCleanUp(on storage: SyncStorageID) async throws -> CleanUpPlan {
        try check(storage)
        let remote = try remote()
        var unsent: Set<String> = []
        func isSent(_ status: BookSyncStatus) -> Bool {
            if case .inSync = status.state { return !status.hasEdits && !status.isSyncing && status.originalsLeft == 0 }
            return false
        }
        for book in books.values {
            guard let id = await book.book.session.bookID?.lowercased(), !isSent(book.status) else { continue }
            unsent.insert(id)
        }
        let closed = closedFolders.union(overview.closed.filter { !isSent($0.value) }.keys)
        for folder in closed { if let id = await BookSession.names(in: folder)?.id { unsent.insert(id.lowercased()) } }
        return try await remote.planCleanUp().leaving(unsent)
    }
    /// `storage`: the one the plan is of.
    public func cleanUp(_ plan: CleanUpPlan, on storage: SyncStorageID) async throws -> (bytes: Int, objects: Int) {
        try check(storage)
        return try await remote().cleanUp(plan)
    }
}
