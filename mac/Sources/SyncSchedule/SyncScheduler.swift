import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowSync
import Synchronization

/// Where books sync to, as the app found it. The app says so again whenever it is something else: another account, signed out, back again.
public enum SyncStorage: Sendable {
    /// Nothing syncs, and why, for the user: this build has no iCloud, or nobody is signed in.
    case none(reason: String)
    /// One remote for all books. `account` names whose it is, as the store does, and is only compared.
    case ready(SyncRemote, account: String?)
    /// nil without a storage.
    public var id: SyncStorageID? {
        guard case .ready(let remote, let account) = self else { return nil }
        return SyncStorageID(remote: remote, account: account)
    }
}
/// Which storage the user was asked about: whatever they agreed to is only done there. The same place chosen anew is another one.
public struct SyncStorageID: Equatable, Sendable {
    let remote: SyncRemote, account: String?
    public static func == (one: SyncStorageID, other: SyncStorageID) -> Bool { one.remote === other.remote && one.account == other.account }
}

/// What the scheduler hears of the Mac and of the app. The books' saves it hears from their sessions.
public enum SyncSignal: Sendable {
    /// The window of this book is in front, in the app that is active.
    case becameActive(OpenBookID)
    /// No book's window is, or the app is not active.
    case resignedActive
    /// The Mac woke or was unlocked.
    case woke
    /// The network is another one, or gone.
    case networkChanged(isOnline: Bool)
    /// The store was told that something in it changed.
    case remoteChanged
    /// An agent has finished changing this book, and its changes are saved.
    case agentFinished(OpenBookID)
    /// The user has nothing open in this book any more that a version of another Mac would wait for.
    case userFinished(OpenBookID)
}
public protocol SyncSignals: Sendable {
    /// Asked for once.
    func signals() -> AsyncStream<SyncSignal>
}

/// A book that was opened, with what the app knows of its pictures. The session has rules with `stagedStates`: without them it cannot finish a pull that was cut off.
public struct SyncableBook: Sendable {
    public let session: BookSession, pictures: (any SyncPictures)?, templates: (any SyncTemplateBundles)?
    public init(session: BookSession, pictures: (any SyncPictures)?, templates: (any SyncTemplateBundles)? = nil) {
        (self.session, self.pictures, self.templates) = (session, pictures, templates)
    }
}

public enum SyncScheduleError: Error, Equatable, LocalizedError {
    case unavailable(reason: String)
    case notOpen
    /// The user was asked about something that is not so any more: another storage, or the book does not stand there as it did.
    case changedMeanwhile
    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): return reason
        case .notOpen: return "The book is not open any more."
        case .changedMeanwhile: return "The sync storage, or how this book stands there, has changed since you were asked. Nothing was done."
        }
    }
}

/// Decides when the app's books sync, carries out what the user asks for, and says how all of it stands. The app has one, for as long
/// as it runs. It draws nothing, answers nothing in the user's place, and knows neither AppKit nor CloudKit nor the network. docs/development/native/sync.md has the times and what the app has to do.
///
/// - Opening and closing: `willOpen`, then `opened` or `failedToOpen`; `willClose`, then `closed` or `closeWasCancelled`. In this order, and awaited.
/// - What the user does: SyncActions.swift.
public actor SyncScheduler {
    let locations: BookLocations, mac: String?, timing: SyncTiming, clock: SyncClock
    var storage: SyncStorage
    var books: [OpenBookID: Book] = [:]
    var overview = SyncOverview()
    var isOnline = true, isQuitting = false
    /// Settings of the user's (`syncsAutomatically(_:)`, `keepsOriginals(_:)`).
    var isAutomatic = true, keepsOriginals = false
    /// Whose remote each book synced with, by its ID, for as long as the app runs. `sync.json` says it of books that began to sync with an account (`SyncRecord.account`).
    var accounts: [String: String] = [:]
    private var overviewListeners: [UUID: AsyncStream<SyncOverview>.Continuation] = [:]
    /// Those that hear the signals and the closed books, until `shutDown`. Whoever makes the scheduler sets them, not yet on the actor.
    private let listening = Mutex<[Task<Void, Never>]>([])

    private(set) var closedBooks: ClosedBookSyncs!
    private let openClosed: @Sendable (URL) async throws -> SyncableBook
    /// Folders to sync without a window: once there is a storage and a network, and again after a failure.
    private(set) var closedFolders: Set<URL> = []
    /// What the user has just asked for with a book that has no window (`withClosed`). It has the book open.
    private var acting: [URL: (id: UUID, task: Task<Void, Never>)] = [:]
    /// Ends when the syncs of the storage before have.
    private var closedBefore = OneByOne()

    /// `open` opens a book without a window, for editing, with rules, facts and pictures as it has them with one; whoever keeps something open beside the session
    /// lets go of it when that closes (`BookSession.waitBeforeClosing`). `mac` is what the user calls this Mac.
    public init(_ storage: SyncStorage, locations: BookLocations, mac: String?, signals: any SyncSignals, timing: SyncTiming = SyncTiming(), clock: SyncClock = .system,
                open: @escaping @Sendable (URL) async throws -> SyncableBook) {
        (self.storage, self.locations, self.mac, self.timing, self.clock) = (storage, locations, mac, timing, clock)
        openClosed = open
        if case .none(let reason) = storage { overview.unavailable = reason }
        let (changes, change) = AsyncStream<(URL, ClosedBookSyncs.State?)>.makeStream(), scheduler = Mutex(Weak())
        closedBooks = ClosedBookSyncs(changed: { change.yield(($0, $1)) }) { folder in
            guard let engine = await scheduler.withLock({ $0.value })?.engineMaker else { throw CancellationError() }
            let make = try engine.get(), book = try await open(folder)
            return ClosedBookSyncs.Opened(session: book.session, engine: make(book, true))
        }
        let heard = signals.signals()
        scheduler.withLock { [weak self] in $0.value = self }
        let tasks = [
            Task { [weak self] in for await signal in heard { await self?.receive(signal) } },
            Task { [weak self] in for await (folder, state) in changes { await self?.closed(folder, is: state) } },
        ]
        listening.withLock { $0 = tasks }
    }
    private struct Weak { weak var value: SyncScheduler? }
    private nonisolated func stopListening() { for task in listening.withLock({ $0 }) { task.cancel() } }
    deinit { stopListening() }

    /// Makes what syncs a book with the storage there is now.
    private var engineMaker: Result<@Sendable (SyncableBook, _ movesOriginals: Bool) -> SyncEngine, any Error> {
        guard case .ready(let remote, let account) = storage else { return .failure(SyncScheduleError.unavailable(reason: overview.unavailable ?? "")) }
        var options = SyncEngine.Options(mac: mac)
        options.now = clock.date
        options.account = account
        let patience = Duration.seconds(timing.heldBack)
        return .success { [options] book, movesOriginals in
            var options = options
            options.movesOriginals = movesOriginals
            // Without a window nobody has anything open.
            if !movesOriginals { options.patience = patience }
            return SyncEngine(book.session, remote, pictures: book.pictures, templates: book.templates, options: options)
        }
    }

    // MARK: - An open book

    final class Book {
        let id: OpenBookID, book: SyncableBook, reservation: ClosedBookSyncs.Reservation
        var plan: SyncPlan, status: BookSyncStatus
        /// nil without a storage.
        var engine: SyncEngine?
        /// Until then something of the book's last engine may be under way.
        var before: Task<Void, Never>?
        var run: Task<Void, Never>?, originals: Task<Void, Never>?, timer: Task<Void, Never>?
        /// Which `run` and which `originals` these are: one that was cut off has nothing to say any more.
        var runNumber = 0, originalsNumber = 0
        /// How often it was connected (`connect`). The newest counts.
        var connections = 0
        /// How many syncs have begun by themselves.
        var begun = 0
        var following: Task<Void, Never>?, saves: Task<Void, Never>?
        var fetches: [UUID: Task<FetchedOriginals, any Error>] = [:]
        /// With `keepsOriginals`: when the originals are next looked for, after a sync; nil once the user has cancelled that, or has no room.
        var originalsDueAt: TimeInterval? = 0
        /// How many of the user's requests are under way, during which nothing begins by itself.
        var requests = 0
        /// Those that send or take in versions: they end with the storage and the window, as `run` does.
        var asked: [UUID: Task<Void, Never>] = [:]
        var isClosing = false
        /// The book that the remote had whole, as this one was about to close. Whatever it is by then that is not this is left to send.
        var sent: BookRevision?
        var listeners: [UUID: AsyncStream<BookSyncStatus>.Continuation] = [:]

        init(_ id: OpenBookID, _ book: SyncableBook, _ reservation: ClosedBookSyncs.Reservation, _ timing: SyncTiming) {
            (self.id, self.book, self.reservation) = (id, book, reservation)
            (plan, status) = (SyncPlan(timing), BookSyncStatus(.notYetKnown))
        }
        /// Cancels what runs, and has it end before anything else begins.
        func cutOff() {
            let running = [before, run, originals, following].compactMap { $0 } + asked.values
            for task in [run, originals, following, timer] { task?.cancel() }
            for task in asked.values { task.cancel() }
            asked = [:]
            for fetch in fetches.values { fetch.cancel() }
            before = Task { for task in running { await task.value } }
            (run, originals, following, timer) = (nil, nil, nil, nil)
            (runNumber, originalsNumber) = (runNumber + 1, originalsNumber + 1)
            (status.isSyncing, status.sending) = (requests > 0, nil)
        }
    }
    /// A folder that is being opened, and that nothing here opens meanwhile.
    public struct Opening: Sendable { public let folder: URL; let plain: URL, wasWaiting: Bool, reservation: ClosedBookSyncs.Reservation }

    /// Before the app opens a book: ends a sync that has it open without a window, and returns when the book is free.
    public func willOpen(_ folder: URL) async -> Opening {
        let plain = await offMain { Self.plain(folder) }
        await noAction(on: plain)
        let wasWaiting = closedFolders.remove(plain) != nil
        return Opening(folder: folder, plain: plain, wasWaiting: wasWaiting, reservation: await closedBooks.stop(plain))
    }
    /// What can be done about it, the best first (`SyncRepair`); empty for an error that has nothing to do with sync.
    @discardableResult
    public func failedToOpen(_ opening: Opening, _ error: any Error) async -> [SyncRepair] {
        await closedBooks.release(opening.reservation)
        if opening.wasWaiting { closedFolders.insert(opening.plain) }
        return SyncRepair.after(error)
    }
    /// The book has a window now, and syncs from here on if it does on this Mac.
    public func opened(_ opening: Opening, _ syncable: SyncableBook) async -> OpenBookID {
        let id = OpenBookID(), book = Book(id, syncable, opening.reservation, timing), session = syncable.session
        // Before anything here knows the book, and would connect it, too.
        book.status.notice = (try? await session.syncRecord())?.abandoned.flatMap { $0.atOpen == true ? $0 : nil }
        books[id] = book
        await connect(book)
        // The app may have begun to end meanwhile.
        guard books[id] === book, !isQuitting else { return id }
        book.saves = Task { [weak self] in
            // The first says how the book is now.
            var durable: BookRevision??
            for await now in session.durability {
                if let before = durable, let saved = now.durable, saved != before { await self?.saved(id) }
                durable = .some(now.durable ?? durable ?? nil)
            }
        }
        return id
    }

    /// Before the app closes a book: sends what was edited last, if that takes no longer than `SyncTiming.closing`, and ends the book's syncs. What is left goes on after `closed`.
    /// True when there was something to wait for, during which the user may have gone on. False at once for a book that does not sync.
    @discardableResult public func willClose(_ id: OpenBookID) async -> Bool {
        guard let book = books[id], !book.isClosing else { return false }
        book.isClosing = true
        book.timer?.cancel()
        let (run, asked, engine, before, session) = (book.run, Array(book.asked.values), book.engine, book.before, book.book.session), canSend: Bool
        // What the user has just asked for, such as the first upload, says itself how it ends.
        if !asked.isEmpty { canSend = true } else {
            switch book.status.state {
            case .diverged, .convertedElsewhere: canSend = false
            default: canSend = book.plan.isWell && isAutomatic
            }
        }
        guard let engine, canSend else {
            book.cutOff()
            return false
        }
        let sent = Mutex<BookRevision?>(nil), last = Task {
            await before?.value
            await run?.value
            for one in asked { await one.value }
            if await session.question != nil { return }
            var revision = await session.current.snapshot.revision
            if (try? await engine.hasEdits()) != false {
                guard !Task.isCancelled, case .inSync? = try? await engine.sync().result else { return }
                // The sync may have changed the book, and so may the user since.
                revision = await session.current.snapshot.revision
                guard (try? await engine.hasEdits()) == false else { return }
            }
            _ = await engine.moveOriginals()
            if await engine.hasSentOriginals { sent.withLock { [revision] in $0 = revision } }
        }
        let isInTime = await clock.within(timing.closing) { await last.value }
        if !isInTime { last.cancel() }
        book.sent = sent.withLock { $0 }
        book.cutOff()
        let ending = book.before
        book.before = Task { await ending?.value; await last.value }
        change(book)
        return true
    }
    /// The book was not closed after all: the user cancelled, or it could not be saved.
    public func closeWasCancelled(_ id: OpenBookID) {
        guard let book = books[id], book.isClosing else { return }
        (book.isClosing, book.sent) = (false, nil)
        // The storage has changed meanwhile, or a start was cut off: how the book syncs is looked up again.
        if case .notYetKnown = book.status.state, book.plan.isStopped { book.engine = nil }
        guard book.engine != nil else { Task { await connect(book) }; return }
        book.plan.wasCutOff()
        follow(book)
        schedule(book)
        change(book)
    }
    /// The session is closed and has let go of the folder. What is left to send goes without a window.
    public func closed(_ id: OpenBookID) async {
        guard let book = books.removeValue(forKey: id) else { return }
        let last = await book.book.session.current.snapshot, folder = await offMain { Self.plain(last.folder) }
        book.cutOff()
        book.saves?.cancel()
        for listener in book.listeners.values { listener.finish() }
        overview.open[id] = nil
        switch book.status.state {
        // Without the user nothing comes of a sync. What needs them is shown on.
        case .off: break
        case .deleted, .needsUpdate, .question, .convertedElsewhere, .diverged, .templateMissing: overview.closed[folder] = book.status
        default: if book.sent != last.revision { closedFolders.insert(folder) }
        }
        tell()
        await closedBooks.release(book.reservation)
        if closedFolders.contains(folder) { syncClosed(folder, after: book.before) }
    }

    /// Whenever the storage is another one: what runs with the one before ends, and every book goes on with this.
    public func use(_ storage: SyncStorage) {
        switch (self.storage, storage) {
        case (.none(let old), .none(let new)) where old == new: return
        case (.ready, .ready) where self.storage.id == storage.id: return
        default: break
        }
        self.storage = storage
        if case .none(let reason) = storage { overview.unavailable = reason } else { overview.unavailable = nil }
        closedBefore.add { [closedBooks] in await closedBooks!.stopAll() }
        tell()
        for book in books.values {
            book.cutOff()
            book.engine = nil
            Task { await connect(book) }
        }
        syncClosedAgain()
    }

    /// Gives a book what syncs it with the storage there is. Of several that are under way the last one does, which has read what is newest.
    func connect(_ book: Book) async {
        book.connections += 1
        let number = book.connections
        let session = book.book.session, bookID = await session.bookID?.lowercased(), record = try? await session.syncRecord(), question = await session.question
        guard books[book.id] === book, !book.isClosing, !isQuitting, book.connections == number else { return }
        // The storage may be another one again.
        book.cutOff()
        book.engine = nil
        let state = book.status, fresh = SyncPlan(timing)
        (book.plan, book.status) = (fresh, BookSyncStatus(.notYetKnown))
        (book.status.notice, book.status.conflictCopies, book.status.missingInCopies, book.status.syncs) = (state.notice, state.conflictCopies, state.missingInCopies, state.syncs)
        (book.status.lastTook, book.status.lastSent) = (state.lastTook, state.lastSent)
        (book.plan.isOnline, book.plan.isAutomatic) = (isOnline, isAutomatic)
        book.plan.isActive = active == book.id
        switch (engineMaker, storage) {
        case (.success(let make), .ready(_, let account)):
            book.engine = make(book.book, false)
            follow(book)
            // A start that never came to a version binds the book to nobody.
            let recorded = record?.lastSynced == nil && record?.abandoned == nil ? nil : record?.account
            if let account, let known = bookID.flatMap({ accounts[$0] }) ?? recorded, known != account {
                book.status.state = .off(.otherAccount)
                book.plan.stop()
            } else if let question {
                // Looked for again now and then, in the session alone.
                (book.status.state, book.plan.isSlow) = (.question(question), true)
                book.plan.opened()
            } else if let record, record.isEnabled == false || (record.remoteID == nil && record.lastSynced == nil && record.abandoned == nil) {
                book.status.state = .off(record.isEnabled == false ? .stopped : .neverStarted)
                book.plan.stop()
            } else { book.plan.opened() }
        default:
            book.status.state = .unavailable(reason: overview.unavailable ?? "")
            book.plan.stop()
        }
        if !isOnline { showOffline(book) }
        change(book)
        schedule(book)
    }
    func follow(_ book: Book) {
        guard let engine = book.engine else { return }
        let id = book.id
        book.following = Task { [weak self] in for await status in await engine.statuses() { await self?.sending(status.originals, id, engine) } }
    }
    private func sending(_ progress: SyncProgress?, _ id: OpenBookID, _ engine: SyncEngine) {
        guard let book = books[id], book.engine === engine, book.status.sending != progress, !book.isClosing else { return }
        book.status.sending = progress
        change(book)
    }

    // MARK: - Signals

    private var active: OpenBookID?

    /// The same as from `SyncSignals`.
    public func receive(_ signal: SyncSignal) {
        let now = clock.now()
        switch signal {
        case .becameActive(let id):
            active = id
            for book in books.values {
                if book.id == id { book.plan.becameActive(now) } else { book.plan.isActive = false }
            }
        case .resignedActive:
            active = nil
            for book in books.values { book.plan.isActive = false }
        case .woke: resume()
        case .networkChanged(let isOnline):
            self.isOnline = isOnline
            for book in books.values {
                book.plan.isOnline = isOnline
                if !isOnline { showOffline(book) }
            }
            if isOnline { resume() }
        case .remoteChanged: for book in books.values { book.plan.remoteChanged(now) }
        case .agentFinished(let id): books[id]?.plan.agentFinished(now)
        case .userFinished(let id):
            guard let book = books[id] else { return }
            // A sync that is under way may just be giving up.
            if case .waitingForUser = book.status.state {
                // Else nobody asks again for what the user asked for.
                if isAutomatic { book.plan.opened() } else { book.plan.asked() }
            } else if book.run != nil { book.plan.opened() }
        }
        for book in books.values { schedule(book) }
    }
    private func resume() {
        for book in books.values { book.plan.resumed() }
        syncClosedAgain()
    }
    private func showOffline(_ book: Book) {
        switch book.status.state {
        case .inSync, .notYetKnown, .failed, .remoteBehind: book.status.state = .waitingForNetwork
        default: return
        }
        change(book)
    }
    private func saved(_ id: OpenBookID) {
        guard let book = books[id] else { return }
        book.plan.saved(clock.now())
        if !isAutomatic { Task { await lookForEdits(book) } } else if case .off = book.status.state {} else if !book.status.hasEdits, !book.plan.isStopped, book.run == nil {
            book.status.hasEdits = true
            change(book)
        }
        schedule(book)
    }

    /// Whether something waits to be sent. A version that was taken in is saved, too, and looks like an edit until the next sync finds nothing to send; without `isAutomatic` there is
    /// none, so the book itself is asked.
    func lookForEdits(_ book: Book) async {
        guard let engine = book.engine, let hasEdits = try? await engine.hasEdits(), books[book.id] === book, book.engine === engine, !isAutomatic else { return }
        if case .off = book.status.state { return }
        guard book.status.hasEdits != hasEdits else { return }
        book.status.hasEdits = hasEdits
        change(book)
    }

    /// After a sync: a save that came while it ran is one of the version it took in, or an edit that it has not sent, which the plan sends next.
    private func lookForSaves(_ book: Book) async {
        guard let engine = book.engine else { return }
        let isAsSynced = await engine.isAsSynced()
        guard books[book.id] === book, book.engine === engine, book.run == nil, book.requests == 0, case .inSync = book.status.state else { return }
        let hasEdits = book.plan.lastSave != nil && !isAsSynced
        guard book.status.hasEdits != hasEdits else { return }
        book.status.hasEdits = hasEdits
        change(book)
    }

    // MARK: - One sync of an open book

    private enum End: Sendable { case outcome(SyncOutcome), failed(any Error), question(BookQuestion), nothingToSend }

    /// Begins the next sync, or waits for its time. After everything that may have changed that.
    func schedule(_ book: Book) {
        book.timer?.cancel()
        book.timer = nil
        guard !isQuitting, !book.isClosing, book.run == nil, book.requests == 0, let engine = book.engine, let next = book.plan.next else { return }
        let id = book.id, now = clock.now()
        guard next.at <= now else {
            book.timer = Task { [weak self, clock] in
                do { try await clock.sleep(next.at) } catch { return }
                await self?.timerEnded(id)
            }
            return
        }
        book.plan.began(next, now)
        (book.status.isSyncing, book.status.hasEdits) = (true, false)
        change(book)
        book.runNumber += 1
        book.begun += 1
        let (before, session, number) = (book.before, book.book.session, book.runNumber)
        book.run = Task {
            await before?.value
            let end: End
            do {
                try Task.checkCancellation()
                if let question = await session.question { end = .question(question) } else {
                    // An error the sync will say.
                    let isEdited = next.isForSave ? (try? await engine.hasEdits()) ?? true : true
                    end = isEdited ? .outcome(try await engine.sync()) : .nothingToSend
                }
            } catch { end = .failed(error) }
            self.ended(id, number, end)
        }
    }
    private func timerEnded(_ id: OpenBookID) {
        // One that was cancelled as it ended does no harm: the plan says what is due.
        if let book = books[id] { schedule(book) }
    }
    private func ended(_ id: OpenBookID, _ number: Int, _ end: End) {
        guard let book = books[id], book.runNumber == number else { return }
        book.run = nil
        book.status.isSyncing = book.requests > 0
        switch end {
        case .nothingToSend: break
        case .question(let question):
            book.plan.succeeded(clock.now())
            (book.plan.isSlow, book.status.state) = (true, .question(question))
        case .outcome(let outcome): take(outcome, book)
        case .failed(let error): take(error, book)
        }
        change(book)
        schedule(book)
    }

    /// What a sync says, whoever asked for it.
    func take(_ outcome: SyncOutcome, _ book: Book) {
        let now = clock.now()
        book.plan.succeeded(now)
        book.status.take(outcome, at: clock.date())
        book.status.retriesAt = nil
        book.plan.isSlow = true
        switch outcome.result {
        case .inSync:
            book.plan.isSlow = false
            Task { if isAutomatic { await lookForSaves(book) } else { await lookForEdits(book) } }
            // Others may have come with the version.
            if !outcome.pulled.isEmpty, book.originalsDueAt != nil { book.originalsDueAt = now }
            getOriginals(book)
            if case .ready(_, let account?) = storage { Task { await self.note(account, of: book) } }
            moveOriginals(book)
        case .deleted, .off: book.plan.stop()
        case .diverged, .convertedElsewhere, .remoteBehind, .question, .stuck: break
        }
    }
    private func note(_ account: String, of book: Book) async {
        guard let id = await book.book.session.bookID?.lowercased(), case .ready(_, account) = storage else { return }
        accounts[id] = account
    }
    private func take(_ error: any Error, _ book: Book) {
        let now = clock.now(), retryAfter = (error as? SyncStoreError)?.retryAfter
        // For a request of the user's, after which it is made up for.
        if error is CancellationError, book.requests > 0 || book.isClosing { return book.plan.wasCutOff() }
        let state = BookSyncState(error)
        switch state {
        case .waitingForUser:
            // No failure. It is tried again when the user has finished (`userFinished`), and now and then.
            book.plan.succeeded(now)
            book.plan.isSlow = true
        case .needsUpdate, .deleted, .off: book.plan.stop()
        case .storageFull: book.plan.hasNoRoom(now)
        default: book.plan.failed(now, retryAfter: retryAfter)
        }
        book.status.state = state
        book.status.syncs += 1
        book.status.retriesAt = book.plan.retriesAt.map { clock.date().addingTimeInterval($0 - now) }
    }

    /// Whether books sync by themselves, or only when the user asks.
    public func syncsAutomatically(_ isAutomatic: Bool) {
        guard isAutomatic != self.isAutomatic else { return }
        self.isAutomatic = isAutomatic
        for book in books.values {
            book.plan.isAutomatic = isAutomatic
            if isAutomatic { book.plan.resumed() } else { book.status.retriesAt = nil }
            change(book)
            schedule(book)
        }
        if isAutomatic { syncClosedAgain() }
    }
    /// Whether the originals of open books are downloaded after a sync without being asked for.
    public func keepsOriginals(_ keeps: Bool) {
        guard keeps != keepsOriginals else { return }
        keepsOriginals = keeps
        for book in books.values {
            book.originalsDueAt = 0
            if case .inSync = book.status.state { getOriginals(book) }
        }
    }
    /// Those that another Mac has not sent yet are looked for again later, with a sync.
    private func getOriginals(_ book: Book) {
        let now = clock.now()
        guard keepsOriginals, !book.isClosing, book.fetches.isEmpty, let due = book.originalsDueAt, due <= now else { return }
        let id = book.id
        book.originalsDueAt = now + timing.originals
        Task { [weak self] in
            do { if try await self?.fetchOriginals(id).notArrived.isEmpty == true { await self?.haveOriginals(id) } } catch let error as SyncStoreError where error.kind == .full {
                await self?.leaveOriginals(id)
            } catch {}
        }
    }
    /// All are here: the next version may bring others.
    private func haveOriginals(_ id: OpenBookID) { if books[id]?.originalsDueAt != nil { books[id]?.originalsDueAt = .infinity } }
    private func leaveOriginals(_ id: OpenBookID) { books[id]?.originalsDueAt = nil }
    /// Ends the downloads of originals. None begins by itself until the user asks for them, or opens the book again.
    public func cancelOriginals(_ id: OpenBookID) {
        guard let book = books[id] else { return }
        book.originalsDueAt = nil
        for fetch in book.fetches.values { fetch.cancel() }
    }

    /// Beside the syncs, one at a time, and once more for a version that came meanwhile.
    func moveOriginals(_ book: Book) {
        guard book.originals == nil, !book.isClosing, book.plan.mayMoveOriginals, let engine = book.engine else { return }
        book.originalsNumber += 1
        let (id, number) = (book.id, book.originalsNumber)
        book.originals = Task {
            var moved: SyncOutcome?
            while !Task.isCancelled, let next = await engine.moveOriginals() {
                moved = next
                if next.leftError != nil { break }
            }
            self.moved(id, number, moved)
        }
    }
    private func moved(_ id: OpenBookID, _ number: Int, _ moved: SyncOutcome?) {
        guard let book = books[id], book.originalsNumber == number else { return }
        book.originals = nil
        guard let moved else { return }
        let error = moved.leftError as? SyncStoreError, isFull = error?.kind == .full
        if moved.originalsLeft > 0 || moved.leftError != nil { book.plan.originalsFailed(clock.now(), isFull: isFull, retryAfter: error?.retryAfter) } else { book.plan.originalsMoved() }
        book.status.takeOriginals(moved)
        book.status.originalsHaveNoRoom = isFull
        change(book)
        schedule(book)
    }

    // MARK: - Books that are not open

    /// At launch, the books of this app that sync, as far as it knows them; any others are opened once to find out that they do not. One at a time, and none that is open.
    public func syncClosed(_ folders: [URL]) async { for folder in await offMain({ folders.map(Self.plain) }) { syncClosed(folder, after: nil) } }

    /// `folder`: as `plain` has it.
    private func syncClosed(_ folder: URL, after before: Task<Void, Never>?) {
        guard !isQuitting else { return }
        closedFolders.insert(folder)
        guard overview.unavailable == nil, isOnline, isAutomatic else { return }
        let others = closedBefore
        Task { [closedBooks] in
            await before?.value
            await others.ended()
            await closedBooks!.sync(folder)
        }
    }
    /// Does something with a book that has no window, as the user asks for it. Throws `alreadyOpen` for one that has. `endsSync`: it does not sync here any more once that is done. In
    /// every other case it goes on as before, and what waited to be sent waits on.
    func withClosed<Answer: Sendable>(_ folder: URL, on storage: SyncStorageID, endsSync: Bool, _ body: @escaping @Sendable (SyncEngine) async throws -> Answer) async throws -> Answer {
        let folder = await offMain { Self.plain(folder) }, own = UUID()
        await noAction(on: folder)
        try check(storage)
        let make = try engineMaker.get()
        let task = Task { [closedBooks, openClosed] in
            let reservation = await closedBooks!.stop(folder, forgetting: false), answer: Result<Answer, any Error>
            do {
                let book = try await openClosed(folder)
                do { answer = .success(try await body(make(book, true))) } catch { answer = .failure(error) }
                // Nobody has edited it here.
                if await book.session.close() != .closed { await book.session.abandon() }
            } catch { answer = .failure(error) }
            await closedBooks!.release(reservation)
            return answer
        }
        acting[folder] = (own, Task { _ = await task.value })
        let answer = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if acting[folder]?.id == own { acting[folder] = nil }
        switch answer {
        case .success where endsSync:
            closedFolders.remove(folder)
            overview.closed[folder] = nil
            tell()
        case .success: if closedFolders.contains(folder) { syncClosed(folder, after: nil) }
        // How far it came, only a sync can say.
        case .failure: if closedFolders.contains(folder) || (endsSync && overview.closed[folder] != nil) { syncClosed(folder, after: nil) }
        }
        return try answer.get()
    }
    private func noAction(on folder: URL) async { while let action = acting[folder] { await action.task.value; if acting[folder]?.id == action.id { acting[folder] = nil } } }
    /// Nothing that was agreed to for one storage is done with another.
    func check(_ asked: SyncStorageID) throws {
        if case .none(let reason) = storage { throw SyncScheduleError.unavailable(reason: reason) }
        guard storage.id == asked else { throw SyncScheduleError.changedMeanwhile }
    }
    /// One URL for a folder, however it was written. Asks the disk, so not for the main thread or an actor: what it says is kept.
    public static func plain(_ folder: URL) -> URL { URL(fileURLWithPath: folder.resolvingSymlinksInPath().standardizedFileURL.path, isDirectory: true) }
    private func syncClosedAgain() { for folder in closedFolders { syncClosed(folder, after: nil) } }

    private func closed(_ folder: URL, is state: ClosedBookSyncs.State?) {
        var status = overview.closed[folder] ?? BookSyncStatus(.notYetKnown)
        status.isSyncing = false
        switch state {
        case nil:
            // Stopped, or open somewhere.
            overview.closed[folder] = nil
            return tell()
        case .waiting?, .syncing?: status.isSyncing = true
        case .ended(let outcome)?:
            status.take(outcome, at: clock.date())
            status.takeOriginals(outcome)
            status.originalsHaveNoRoom = (outcome.leftError as? SyncStoreError)?.kind == .full
            switch outcome.result {
            case .inSync: if outcome.originalsLeft == 0 { closedFolders.remove(folder) }
            case .remoteBehind, .stuck: break
            case .off:
                closedFolders.remove(folder)
                overview.closed[folder] = nil
                return tell()
            case .diverged, .convertedElsewhere, .deleted, .question: closedFolders.remove(folder)
            }
        case .failed(let error)?: status.state = BookSyncState(error)
        }
        overview.closed[folder] = status
        tell()
    }

    /// Before the app ends, after its windows have closed: ends everything, and returns when that has ended or `SyncTiming.quitting` is over. False when something was left under way:
    /// the next launch goes on.
    @discardableResult
    public func shutDown() async -> Bool {
        isQuitting = true
        stopListening()
        for book in books.values {
            book.cutOff()
            book.saves?.cancel()
        }
        let open = books.values.compactMap(\.before), closedBooks = closedBooks!
        let isInTime = await clock.within(timing.quitting) {
            for task in open { await task.value }
            await closedBooks.shutDown()
        }
        for book in books.values { for listener in book.listeners.values { listener.finish() } }
        for listener in overviewListeners.values { listener.finish() }
        overviewListeners = [:]
        return isInTime
    }

    // MARK: - How it stands

    public func status(of id: OpenBookID) -> BookSyncStatus? { books[id]?.status }
    /// The status, now and whenever it changes, until the book is closed. Whoever is slow gets the latest.
    public func statuses(of id: OpenBookID) -> AsyncStream<BookSyncStatus> {
        let (stream, listener) = AsyncStream<BookSyncStatus>.makeStream(bufferingPolicy: .bufferingNewest(1)), own = UUID()
        guard let book = books[id] else { listener.finish(); return stream }
        listener.yield(book.status)
        book.listeners[own] = listener
        listener.onTermination = { [weak self] _ in Task { await self?.forget(own, id) } }
        return stream
    }
    private func forget(_ listener: UUID, _ id: OpenBookID) { books[id]?.listeners[listener] = nil }
    public var current: SyncOverview { overview }
    /// All of it, now and whenever something changes, until `shutDown`.
    public func overviews() -> AsyncStream<SyncOverview> {
        let (stream, listener) = AsyncStream<SyncOverview>.makeStream(bufferingPolicy: .bufferingNewest(1)), own = UUID()
        listener.yield(overview)
        overviewListeners[own] = listener
        listener.onTermination = { [weak self] _ in Task { await self?.forget(own) } }
        return stream
    }
    private func forget(_ listener: UUID) { overviewListeners[listener] = nil }

    func change(_ book: Book) {
        guard books[book.id] === book else { return }
        for listener in book.listeners.values { listener.yield(book.status) }
        overview.open[book.id] = book.status
        tell()
    }
    private func tell() { for listener in overviewListeners.values { listener.yield(overview) } }
}

extension SyncClock {
    /// Whether it ended within this time. Else it goes on, and nobody waits.
    func within(_ limit: TimeInterval, _ body: @escaping @Sendable () async -> Void) async -> Bool {
        let end = now() + limit, isInTime = FirstAnswer<Bool>()
        let alarm = Task {
            do { try await sleep(end) } catch { return }
            isInTime.end(.success(false))
        }
        Task {
            await body()
            isInTime.end(.success(true))
        }
        defer { alarm.cancel() }
        // Not by whoever is cancelled: a window closes all the same.
        return await Task { (try? await isInTime.answer()) ?? false }.value
    }
}
