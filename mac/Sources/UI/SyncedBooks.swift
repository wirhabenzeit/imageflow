import CoreGraphics
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// What the list of synced books needs of the app beside its sync (`SyncApp`).
@MainActor
public protocol SyncedBooksApp: SyncApp {
    /// Why nothing syncs though the user chose a storage.
    var problem: String? { get }
    /// The setting, its storage or the state of any book is another one.
    func onChange(_ body: @escaping () -> Void)
    /// What the scheduler said last of all books.
    var overview: SyncOverview { get }
    /// The books that sync on this Mac, wherever they are now.
    func syncing() async -> [BookSession.Syncing]
    func unlist(_ bookID: String) async throws
    /// Where this Mac has a book, and how it syncs here.
    func known(_ bookID: String) async -> (folder: URL, record: SyncRecord)?
    func download(_ bookID: String, to folder: URL, progress: @escaping @Sendable (SyncProgress) async -> Void) async throws
}

/// The books of the app and its windows, for that list.
@MainActor
public protocol SyncedBooksLibrary: AnyObject {
    /// How far the download of a book is; nil once it has ended.
    func shows(download bookID: String, _ progress: (done: Int, total: Int)?)
    func noted(download bookID: String, _ failure: (any Error)?)
    /// The books that have a window.
    var openBooks: [OpenSyncedBook] { get }
    /// Opens a book in a window; nil if it has no sync.
    func open(_ folder: URL) async throws -> BookSyncModel?
    func reveal(_ folder: URL)
}

/// A book that has a window.
@MainActor
public struct OpenSyncedBook {
    let session: BookSession, sync: BookSyncModel
    public init(session: BookSession, sync: BookSyncModel) { (self.session, self.sync) = (session, sync) }
}

/// The window in which something is done with the list: it asks there.
@MainActor
public protocol SyncedBooksAsking {
    var isOpen: Bool { get }
    /// The number of the button. The last one for a question that was taken down.
    func ask(_ question: SyncQuestion) async -> Int
    func tell(_ error: any Error) async
    /// Where a book is to be downloaded to; nil when the user cancels.
    func placeForDownload(named name: String) async -> URL?
}

/// The books that sync, on this Mac and in the storage, for the window that lists them; and what is done with them there.
@MainActor
public final class SyncedBooks {
    public let app: any SyncedBooksApp
    private unowned let library: any SyncedBooksLibrary
    public private(set) var rows: [SyncedBookRow] = []
    /// nil until the storage has answered; what went wrong if it did not.
    public private(set) var remote: [SyncRemote.Listing]?, problem: String?
    /// By `bookId`. A size of the storage as it was at the tips named.
    public private(set) var usage: [String: (tips: [String], usage: SyncRemote.Usage)] = [:], covers: [String: (tips: [String], image: CGImage?)] = [:]
    private var downloads: [String: (task: Task<Void, Never>, progress: SyncProgress?)] = [:]
    private var listeners: [() -> Void] = []
    public func onChange(_ listener: @escaping () -> Void) { listeners.append(listener) }
    private func changed() { for listener in listeners { listener() } }
    /// How much of the books that are being downloaded is here, by `bookId`; nil within it while that is not known.
    public var downloading: [String: Double?] { downloads.mapValues { $0.progress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil } } }
    /// The storage the list is of.
    private var listed: SyncSetting?
    private var isLooking = false, isToLookAgain = false, isReading = false, isToReadAgain = false, isOver = false

    public init(_ app: any SyncedBooksApp, _ library: any SyncedBooksLibrary) { (self.app, self.library) = (app, library) }

    // MARK: Looking

    /// Asks the storage anew.
    public func look() {
        guard !isLooking else { isToLookAgain = true; return }
        guard app.place != nil else { return refresh() }
        isLooking = true
        Task {
            let setting = app.setting
            do {
                let found = try await app.scheduler.remoteBooks()
                if app.setting == setting { (remote, problem, listed) = (found, nil, setting) }
            } catch {
                if app.setting == setting { problem = error.localizedDescription }
            }
            isLooking = false
            refresh()
            await measure()
            if isToLookAgain {
                isToLookAgain = false
                look()
            }
        }
    }
    /// Only those that have changed.
    private func measure() async {
        for listing in remote ?? [] where listing.book.state == .synced {
            let id = listing.book.bookID, tips = listing.tips.map(\.commitID)
            if usage[id]?.tips != tips, let found = try? await app.scheduler.usage(id) { usage[id] = (tips, found) }
            if covers[id]?.tips != tips, let cover = try? await app.scheduler.cover(of: listing) { covers[id] = (tips, ThumbnailLoader.load(data: cover)) }
            changed()
        }
    }
    /// The books of this Mac as they are now, beside what the storage said last.
    public func refresh() {
        guard !isReading else { isToReadAgain = true; return }
        isReading = true
        Task {
            if app.setting != listed { remote = nil }
            let next = app.place == nil ? [] : BookList.rows(await local(), remote, downloads: downloads.mapValues(\.progress), place: app.place ?? "")
            isReading = false
            rows = next
            changed()
            if isToReadAgain {
                isToReadAgain = false
                refresh()
            }
        }
    }
    private func plain(_ folder: URL) async -> URL { await offMain { SyncScheduler.plain(folder) } }
    private func local() async -> [LocalSyncedBook] {
        var books: [LocalSyncedBook] = [], known: Set<URL> = []
        for book in library.openBooks {
            guard let words = book.sync.status else { continue }
            let folder = await book.session.current.snapshot.folder, resolved = await plain(folder)
            known.insert(resolved)
            // One that never synced has no place here.
            if case .off(.neverStarted) = words.state { continue }
            books.append(LocalSyncedBook(folder: folder, resolved: resolved, bookID: await book.session.bookID, title: await BookSession.names(in: folder)?.title ?? "", status: words, syncs: book.sync.syncs))
        }
        for book in await app.syncing() {
            let resolved = await plain(book.folder)
            guard known.insert(resolved).inserted else { continue }
            let names = book.isFound ? await BookSession.names(in: book.folder) : nil
            books.append(LocalSyncedBook(folder: book.folder, resolved: resolved, bookID: book.bookID, title: names?.title ?? "", status: app.overview.closed[resolved], syncs: true, isThere: names != nil))
        }
        // Those that were stopped, or synced last with the Electron app.
        let listed = Set(books.compactMap(\.bookID))
        for listing in remote ?? [] where !listed.contains(listing.book.bookID) {
            guard let (folder, record) = await app.known(listing.book.bookID) else { continue }
            let resolved = await plain(folder)
            guard known.insert(resolved).inserted else { continue }
            books.append(LocalSyncedBook(folder: folder, resolved: resolved, bookID: listing.book.bookID, title: listing.title, status: nil, syncs: record.remoteID != nil && record.isEnabled != false))
        }
        return books
    }

    public var total: Int? { usage.isEmpty ? nil : (remote ?? []).compactMap { usage[$0.book.bookID]?.usage.bytes }.reduce(0, +) }

    // MARK: Doing

    public func perform(_ action: SyncedBookRow.Action, on row: SyncedBookRow, _ window: any SyncedBooksAsking) {
        Task {
            do { try await self.perform(action, row, window) } catch is CancellationError {} catch { await window.tell(error) }
            look()
        }
    }
    private func perform(_ action: SyncedBookRow.Action, _ row: SyncedBookRow, _ window: any SyncedBooksAsking) async throws {
        guard app.place != nil else { return }
        switch action {
        case .open: _ = try await open(row)
        case .showInFinder: if let folder = row.folder { library.reveal(folder) }
        // What has to be asked is asked in the window of the book, which shows what comes of it.
        case .start, .syncAgain, .resolve:
            guard let sync = try await open(row) else { return }
            if action == .resolve { sync.syncNow() } else { sync.start() }
        case .keepHere: try await turnOff(row, app.asked().storage)
        case .stop:
            let (place, storage) = try app.asked()
            if await window.ask(.stop(row.title, place)) == 0 { try await turnOff(row, storage) }
        case .forget: if let id = row.bookID { try await app.unlist(id) }
        case .delete: try await delete(row, app.asked(), window)
        case .download: try await download(row, window)
        case .cancelDownload: if let id = row.bookID { downloads[id]?.task.cancel() }
        }
    }
    private func document(_ row: SyncedBookRow) async -> BookSyncModel? {
        guard let folder = row.resolved else { return nil }
        for book in library.openBooks where await plain(book.session.current.snapshot.folder) == folder { return book.sync }
        return nil
    }
    private func open(_ row: SyncedBookRow) async throws -> BookSyncModel? {
        guard let folder = row.folder, let sync = try await library.open(folder) else { return nil }
        // Until its first sync has ended nothing is known of a conflict.
        for _ in 0..<100 { if case .notYetKnown? = sync.status?.state { try await Task.sleep(for: .milliseconds(100)) } else { break } }
        return sync
    }
    private func turnOff(_ row: SyncedBookRow, _ storage: SyncStorageID) async throws {
        if let sync = await document(row) { return try await app.scheduler.turnOff(sync.id, on: storage) }
        guard let folder = row.folder else { return }
        try await app.scheduler.turnOff(closed: folder, on: storage)
    }
    /// Asked again for as long as other Macs add to what would go.
    private func delete(_ row: SyncedBookRow, _ asked: (place: String, storage: SyncStorageID), _ window: any SyncedBooksAsking) async throws {
        guard let id = row.bookID else { return }
        let (place, storage) = asked
        var again = false
        while true {
            // What cannot be told is not deleted either.
            let warning = if let sync = await document(row) { try await app.scheduler.deletionWarning(sync.id, on: storage) }
                else if let folder = row.folder { try await app.scheduler.deletionWarning(closed: folder, on: storage) } else { try await app.scheduler.deletionWarning(of: id, on: storage) }
            let question = SyncQuestion.delete(row.title, place, warning, isHere: row.folder != nil, again: again)
            switch question.buttons[await window.ask(question)] {
            case SyncQuestion.originalsFirst: return try await open(row)?.downloadOriginals() ?? ()
            case question.buttons[0]: break
            default: return
            }
            do {
                if let sync = await document(row) { return try await app.scheduler.deleteFromRemote(sync.id, after: warning, on: storage) }
                guard let folder = row.folder else { return try await app.scheduler.deleteFromRemote(id, after: warning, on: storage) }
                try await app.scheduler.deleteFromRemote(closed: folder, after: warning, on: storage)
                return
            } catch SyncEngineError.warningOutdated { again = true }
        }
    }

    private func download(_ row: SyncedBookRow, _ window: any SyncedBooksAsking) async throws {
        guard let id = row.bookID, downloads[id] == nil, let target = await window.placeForDownload(named: BookDownload.name(for: row.title)), downloads[id] == nil else { return }
        guard !SyncSetting.isInsideBook(target.deletingLastPathComponent()) else { throw SyncSetting.Refusal(errorDescription: "Choose a place outside every book.") }
        downloads[id] = (Task {
            var failure: (any Error)?
            do { try await app.download(id, to: target) { progress in await self.progress(progress, id) } } catch { failure = error }
            downloads[id] = nil
            library.shows(download: id, nil)
            library.noted(download: id, failure)
            look()
            if let failure, !(failure is CancellationError), !Self.isOver(failure), window.isOpen { await window.tell(failure) }
        }, nil)
        refresh()
    }
    private static func isOver(_ error: any Error) -> Bool { (error as? URLError)?.code == .cancelled }
    private func progress(_ progress: SyncProgress, _ id: String) {
        guard downloads[id] != nil else { return }
        downloads[id]?.progress = progress
        library.shows(download: id, (progress.done, progress.total))
        refresh()
    }

    // MARK: Clean Up

    public private(set) var cleaning: String?
    /// Says what would go, and deletes it once the user has agreed.
    public func cleanUp(_ window: any SyncedBooksAsking) {
        guard app.place != nil, !isCleaning else { return }
        isCleaning = true
        say("Looking for what no book uses…")
        Task {
            defer {
                isCleaning = false
                changed()
            }
            do {
                let (place, storage) = try app.asked(), plan = try await app.scheduler.planCleanUp(on: storage)
                say(StorageWords.plan(plan))
                guard let question = StorageWords.question(plan, place) else { return }
                guard await window.ask(question) == 0 else { return say(nil) }
                say("Cleaning up…")
                say(StorageWords.freed(try await app.scheduler.cleanUp(plan, on: storage).bytes))
                usage = [:]
                look()
            } catch { say(error.localizedDescription) }
        }
    }
    public private(set) var isCleaning = false
    /// What the last one said has been read once the window is opened again.
    public func forgetCleanUp() { if !isCleaning { cleaning = nil } }
    private func say(_ words: String?) {
        cleaning = words
        changed()
    }
}
