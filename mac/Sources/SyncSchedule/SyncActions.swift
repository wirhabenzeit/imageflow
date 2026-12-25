import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowSync

/// What goes when a book is deleted from the remote, for the app to say before.
public struct SyncDeletionWarning: Sendable {
    /// The photos, by ID, whose original this Mac does not have. `SyncScheduler.fetchOriginals` gets them; those that no other Mac has are lost else.
    public let originalsNotHere: [String]
    /// Versions of other Macs that are not in the book here.
    public let versionsNotHere: [SyncDivergence.Version]
}

/// What the user asks for. Each of these ends or waits for a sync that is under way, and none begins by itself meanwhile. What fails throws, for the app to say; how the book stands
/// is in its status.
extension SyncScheduler {
    /// `endsWithBook`: it is cancelled when the storage becomes another one, and as the book closes, if it takes too long then. Whoever asked gets a `CancellationError`.
    private func perform<Answer: Sendable>(_ id: OpenBookID, cuttingOff: Bool = false, endsWithBook: Bool = false, _ body: @escaping (Book, SyncEngine) async throws -> Answer) async throws -> Answer {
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
            return try await body(book, engine)
        }
        if endsWithBook { book.asked[own] = Task { await withTaskCancellationHandler { _ = await task.result } onCancel: { task.cancel() } } }
        defer { book.asked[own] = nil }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
    /// The same, for what ends like a sync.
    private func sync(_ id: OpenBookID, cuttingOff: Bool = false, _ body: @escaping @Sendable (SyncEngine) async throws -> SyncOutcome) async throws -> SyncOutcome {
        try await perform(id, cuttingOff: cuttingOff, endsWithBook: true) { book, engine in
            do {
                let outcome = try await body(engine)
                guard book.engine === engine, !book.isClosing else { return outcome }
                // It ends what had stopped the book, too.
                book.plan.asked()
                book.plan.wasDone()
                self.take(outcome, book)
                return outcome
            } catch {
                // Its storage or its window has gone meanwhile, and nobody is to be told of what that broke.
                guard book.engine === engine, !book.isClosing else { throw CancellationError() }
                // One that was made before the sync failed is there, and nothing else would tell of it.
                book.status.take(copies: await engine.conflictCopies)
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
    /// The app has settled which book this is (`BookSession.answer`).
    public func questionAnswered(_ id: OpenBookID) async {
        guard let book = books[id] else { return }
        await connect(book)
    }
    /// Whether the storage has this book, or had it: what `BookQuestion.Kind.unseen` depends on.
    public func isKnown(_ bookID: String) async throws -> Bool { try await SyncEngine.isKnown(bookID, to: remote()) }

    /// The book syncs from now on, on this Mac. `off(.otherRemote)` for one that has its history with other storage: nothing is done then.
    @discardableResult
    public func turnOn(_ id: OpenBookID) async throws -> SyncOutcome {
        let book = books[id], engine = book?.engine
        // It is no longer off: if the book closes now, the rest goes without a window.
        if engine != nil, book?.isClosing == false { book?.status.state = .notYetKnown }
        do { return try await sync(id, cuttingOff: true) { try await $0.start() } } catch {
            // Whether it has begun is in the book's record. Where it has, it goes on by itself.
            if let book, let engine, books[id] === book, book.engine === engine, !book.isClosing { await connect(book) }
            throw error
        }
    }
    /// `SyncEngine.startAnew`: for one that is `off(.otherRemote)`, `off(.otherAccount)` or `deleted`, once the user has said so. After a deletion it becomes another book.
    @discardableResult
    public func startAnew(_ id: OpenBookID) async throws -> SyncOutcome {
        guard let book = books[id] else { throw SyncScheduleError.notOpen }
        var wasDeleted = false
        if case .deleted = book.status.state { wasDeleted = true }
        let engine = book.engine, before = book.status.state
        // Whose it was before no longer counts.
        if let known = await book.book.session.bookID?.lowercased() { accounts[known] = nil }
        if engine != nil, !book.isClosing { book.status.state = .notYetKnown }
        do {
            return try await sync(id, cuttingOff: true) { [wasDeleted] in try await $0.startAnew(asAnotherBook: wasDeleted) }
        } catch {
            if books[id] === book, book.engine === engine, !book.isClosing {
                // Whether it has begun is in the book's record.
                let record = try? await book.book.session.syncRecord()
                if record?.lastSynced == nil, record?.isEnabled == true { await connect(book) } else {
                    book.plan.stop()
                    book.status.state = before
                    change(book)
                }
            }
            throw error
        }
    }
    /// It does not any more, on this Mac. The book stays here and on the remote.
    public func turnOff(_ id: OpenBookID) async throws {
        try await perform(id, cuttingOff: true) { book, engine in
            do { try await engine.stop() } catch {
                book.plan.wasCutOff()
                throw error
            }
            book.plan.stop()
            book.status.state = .off(.stopped)
        }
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
    public func fetchOriginals(_ id: OpenBookID, of photos: Set<String>? = nil) async throws -> FetchedOriginals {
        guard let book = books[id], !book.isClosing else { throw SyncScheduleError.notOpen }
        guard let engine = book.engine else { throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "") }
        let own = UUID(), fetch = Task { [weak self] in try await engine.fetchOriginals(of: photos) { progress in await self?.fetching(progress, id, own) } }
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

    /// Asked for before `deleteFromRemote`.
    public func deletionWarning(_ id: OpenBookID) async throws -> SyncDeletionWarning {
        guard let book = books[id] else { throw SyncScheduleError.notOpen }
        guard let engine = book.engine else { throw SyncScheduleError.unavailable(reason: overview.unavailable ?? "") }
        var versions: [SyncDivergence.Version] = []
        if case .diverged(let divergence) = book.status.state { versions = divergence.versions }
        return SyncDeletionWarning(originalsNotHere: try await engine.originalsNotHere(), versionsNotHere: versions)
    }
    /// Deletes the book from the remote, for every Mac, and turns its sync off here. After `SyncRemoteError.deletionFailed(started: true)` it is called again to finish.
    public func deleteFromRemote(_ id: OpenBookID) async throws {
        try await perform(id, cuttingOff: true) { book, engine in
            do { try await engine.deleteFromRemote() } catch {
                // The next sync says how it stands now.
                book.plan.wasCutOff()
                throw error
            }
            book.plan.stop()
            book.status.state = .off(.stopped)
        }
    }

    // MARK: - Books without a window

    /// `turnOff`, `deletionWarning` and `deleteFromRemote` for a book of this Mac that is not open. `BookError.alreadyOpen` for one that is.
    public func turnOff(closed folder: URL) async throws {
        try await withClosed(folder) { try await $0.stop() }
        forgetClosed(folder)
    }
    public func deletionWarning(closed folder: URL) async throws -> SyncDeletionWarning {
        var versions: [SyncDivergence.Version] = []
        if case .diverged(let divergence)? = overview.closed[Self.plain(folder)]?.state { versions = divergence.versions }
        // How it stood was forgotten as it was opened, and is found again.
        defer { syncClosed([folder]) }
        return SyncDeletionWarning(originalsNotHere: try await withClosed(folder) { try await $0.originalsNotHere() }, versionsNotHere: versions)
    }
    public func deleteFromRemote(closed folder: URL) async throws {
        _ = try await withClosed(folder) { try await $0.deleteFromRemote() }
        forgetClosed(folder)
    }
    /// A book that this Mac does not have.
    public func deleteFromRemote(_ bookID: String) async throws { _ = try await remote().deleteBook(bookID, now: clock.date()) }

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
    public func download(_ bookID: String, to folder: URL, staging: URL, previews: (any SyncPictures)? = nil, progress: (@Sendable (SyncProgress) async -> Void)? = nil) async throws {
        var account: String?
        if case .ready(_, let own) = storage { account = own }
        try await BookDownload(from: remote(), account: account, locations: locations, staging: staging).download(bookID, to: folder, previews: previews, progress: progress)
    }
    /// `SyncRepair.fetchLostFiles`, for a book that did not open. True when it opens now. Called before `failedToOpen`, or between a `willOpen` and its end.
    /// `locations`: where the state of this book is, if not where that of the others is.
    public func fetchLostFiles(of folder: URL, locations own: BookLocations? = nil) async throws -> Bool {
        try await SyncEngine.fetchLostFiles(of: folder, locations: own ?? locations, from: remote())
    }

    /// What a book takes up on the remote.
    public func usage(_ bookID: String) async throws -> SyncRemote.Usage { try await remote().usage(bookID) }

    /// Deletes nothing. A book of this Mac is left alone while the remote does not have all of it: that it is about to name something again nobody else can know.
    public func planCleanUp() async throws -> CleanUpPlan {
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
    public func cleanUp(_ plan: CleanUpPlan) async throws -> (bytes: Int, objects: Int) { try await remote().cleanUp(plan) }
}
