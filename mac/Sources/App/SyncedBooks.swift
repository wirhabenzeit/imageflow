import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI

/// The books that sync, on this Mac and in the storage, for the window that lists them; and what is done with them there.
@MainActor
final class SyncedBooks {
    let app: AppSync
    private unowned let controller: BookDocumentController
    private(set) var rows: [SyncedBookRow] = []
    /// nil until the storage has answered; what went wrong if it did not.
    private(set) var remote: [SyncRemote.Listing]?, problem: String?
    /// By `bookId`. A size of the storage as it was at the tips named.
    private(set) var usage: [String: (tips: [String], usage: SyncRemote.Usage)] = [:], covers: [String: (tips: [String], image: CGImage?)] = [:]
    private var downloads: [String: (task: Task<Void, Never>, progress: SyncProgress?)] = [:]
    private var listeners: [() -> Void] = []
    func onChange(_ listener: @escaping () -> Void) { listeners.append(listener) }
    private func changed() { for listener in listeners { listener() } }
    /// How much of the books that are being downloaded is here, by `bookId`; nil within it while that is not known.
    var downloading: [String: Double?] { downloads.mapValues { $0.progress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil } } }
    /// The storage the list is of.
    private var listed: SyncSetting?
    private var isLooking = false, isToLookAgain = false, isReading = false, isToReadAgain = false, isOver = false

    init(_ app: AppSync, _ controller: BookDocumentController) { (self.app, self.controller) = (app, controller) }

    // MARK: Looking

    /// Asks the storage anew.
    func look() {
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
    func refresh() {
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
    private func local() async -> [LocalSyncedBook] {
        var books: [LocalSyncedBook] = [], known: Set<URL> = []
        for document in controller.books {
            guard let sync = document.sync, let words = sync.status else { continue }
            let folder = await document.session.current.snapshot.folder
            known.insert(SyncScheduler.plain(folder))
            // One that never synced has no place here.
            if case .off(.neverStarted) = words.state { continue }
            books.append(LocalSyncedBook(folder: folder, bookID: await document.session.bookID, title: await BookSession.names(in: folder)?.title ?? "", status: words, syncs: sync.syncs))
        }
        for folder in app.settings.syncedBooks where known.insert(SyncScheduler.plain(folder)).inserted {
            let names = await BookSession.names(in: folder)
            books.append(LocalSyncedBook(folder: folder, bookID: names?.id, title: names?.title ?? "", status: app.overview.closed[SyncScheduler.plain(folder)], syncs: true, isThere: names != nil))
        }
        // Those that were stopped, or synced last with the Electron app.
        let listed = Set(books.compactMap(\.bookID))
        for listing in remote ?? [] where !listed.contains(listing.book.bookID) {
            guard let (folder, record) = await app.known(listing.book.bookID), known.insert(SyncScheduler.plain(folder)).inserted else { continue }
            books.append(LocalSyncedBook(folder: folder, bookID: listing.book.bookID, title: listing.title, status: nil, syncs: record.remoteID != nil && record.isEnabled != false))
        }
        return books
    }

    var total: Int? { usage.isEmpty ? nil : (remote ?? []).compactMap { usage[$0.book.bookID]?.usage.bytes }.reduce(0, +) }

    // MARK: Doing

    /// Checks choose the place of a download without the panel.
    static var place: URL?

    func perform(_ action: SyncedBookRow.Action, on row: SyncedBookRow, _ window: NSWindow) {
        Task {
            do { try await self.perform(action, row, window) } catch is CancellationError {} catch { _ = await NSAlert(error: error).beginSheetModal(for: window) }
            look()
        }
    }
    private func perform(_ action: SyncedBookRow.Action, _ row: SyncedBookRow, _ window: NSWindow) async throws {
        guard app.place != nil else { return }
        switch action {
        case .open: _ = try await open(row)
        case .showInFinder: if let folder = row.folder { Outside.show(folder) }
        // What has to be asked is asked in the window of the book, which shows what comes of it.
        case .start, .syncAgain, .resolve:
            guard let sync = try await open(row) else { return }
            if action == .resolve { sync.syncNow() } else { sync.start() }
        case .keepHere: try await turnOff(row, app.asked().storage)
        case .stop:
            let (place, storage) = try app.asked()
            if await SyncQuestion.stop(row.title, place).ask(on: window) == 0 { try await turnOff(row, storage) }
        case .forget: if let folder = row.folder { try app.settings.note(folder, syncs: false) }
        case .delete: try await delete(row, app.asked(), window)
        case .download: try await download(row, window)
        case .cancelDownload: if let id = row.bookID { downloads[id]?.task.cancel() }
        }
    }
    private func document(_ row: SyncedBookRow) -> DocumentSync? { row.folder.flatMap { controller.document(for: BookPlace.canonical($0)) as? BookDocument }?.sync }
    private func open(_ row: SyncedBookRow) async throws -> DocumentSync? {
        guard let folder = row.folder else { return nil }
        let document: BookDocument? = try await withCheckedThrowingContinuation { answer in
            controller.openDocument(withContentsOf: folder, display: true) { document, _, error in
                if let error { answer.resume(throwing: error) } else { answer.resume(returning: document as? BookDocument) }
            }
        }
        guard let sync = document?.sync else { return nil }
        // Until its first sync has ended nothing is known of a conflict.
        for _ in 0..<100 { if case .notYetKnown? = sync.status?.state { try await Task.sleep(for: .milliseconds(100)) } else { break } }
        return sync
    }
    private func turnOff(_ row: SyncedBookRow, _ storage: SyncStorageID) async throws {
        if let sync = document(row) { return try await app.scheduler.turnOff(sync.id, on: storage) }
        guard let folder = row.folder else { return }
        try await app.scheduler.turnOff(closed: folder, on: storage)
        try app.settings.note(folder, syncs: false)
    }
    /// Asked again for as long as other Macs add to what would go.
    private func delete(_ row: SyncedBookRow, _ asked: (place: String, storage: SyncStorageID), _ window: NSWindow) async throws {
        guard let id = row.bookID else { return }
        let (place, storage) = asked
        var again = false
        while true {
            // What cannot be told is not deleted either.
            let warning = if let sync = document(row) { try await app.scheduler.deletionWarning(sync.id, on: storage) }
                else if let folder = row.folder { try await app.scheduler.deletionWarning(closed: folder, on: storage) } else { try await app.scheduler.deletionWarning(of: id, on: storage) }
            let question = SyncQuestion.delete(row.title, place, warning, isHere: row.folder != nil, again: again)
            switch question.buttons[await question.ask(on: window)] {
            case SyncQuestion.originalsFirst: return try await open(row)?.downloadOriginals() ?? ()
            case question.buttons[0]: break
            default: return
            }
            do {
                if let sync = document(row) { return try await app.scheduler.deleteFromRemote(sync.id, after: warning, on: storage) }
                guard let folder = row.folder else { return try await app.scheduler.deleteFromRemote(id, after: warning, on: storage) }
                try await app.scheduler.deleteFromRemote(closed: folder, after: warning, on: storage)
                if warning.isSyncedHere { try app.settings.note(folder, syncs: false) }
                return
            } catch SyncEngineError.warningOutdated { again = true }
        }
    }

    private func download(_ row: SyncedBookRow, _ window: NSWindow) async throws {
        guard let id = row.bookID, downloads[id] == nil, let target = await choosePlace(row.title, window), downloads[id] == nil else { return }
        guard !SyncSetting.isInsideBook(target.deletingLastPathComponent()) else { throw SyncSetting.Refusal(errorDescription: "Choose a place outside every book.") }
        downloads[id] = (Task {
            var failure: (any Error)?
            do { try await app.download(id, to: target) { progress in await self.progress(progress, id) } } catch { failure = error }
            downloads[id] = nil
            DockProgress.show("download " + id, nil)
            Logs.sync("download", failure.map(LogFile.words(of:)) ?? "done", book: id)
            look()
            if let failure, !(failure is CancellationError), !Self.isOver(failure), window.isVisible { _ = await NSAlert(error: failure).beginSheetModal(for: window) }
        }, nil)
        refresh()
    }
    private static func isOver(_ error: any Error) -> Bool { (error as? URLError)?.code == .cancelled }
    private func progress(_ progress: SyncProgress, _ id: String) {
        guard downloads[id] != nil else { return }
        downloads[id]?.progress = progress
        DockProgress.show("download " + id, (progress.done, progress.total))
        refresh()
    }
    private func choosePlace(_ title: String, _ window: NSWindow) async -> URL? {
        if BookJobs.automated { return Self.place }
        let panel = NSSavePanel()
        (panel.title, panel.prompt, panel.nameFieldStringValue) = ("Download Book", "Download", BookDownload.name(for: title))
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.url : nil
    }

    // MARK: Clean Up

    private(set) var cleaning: String?
    /// Says what would go, and deletes it once the user has agreed.
    func cleanUp(_ window: NSWindow) {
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
                guard await question.ask(on: window) == 0 else { return say(nil) }
                say("Cleaning up…")
                say(StorageWords.freed(try await app.scheduler.cleanUp(plan, on: storage).bytes))
                usage = [:]
                look()
            } catch { say(error.localizedDescription) }
        }
    }
    private(set) var isCleaning = false
    /// What the last one said has been read once the window is opened again.
    func forgetCleanUp() { if !isCleaning { cleaning = nil } }
    private func say(_ words: String?) {
        cleaning = words
        changed()
    }
}
