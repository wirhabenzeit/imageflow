import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowLibrary
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// Welcome (src/StartWindow.tsx): what the app starts with when no book is asked for.
@MainActor
final class WelcomeWindow: NSWindowController, NSWindowDelegate {
    /// Checks choose where a book is without the panel.
    static var place: URL?

    let state = WelcomeState()
    private let recents: RecentBooks, synced: SyncedBooks, books: BookDocumentController
    /// Where those are that were looked for.
    private var places: [String: URL]?, looked: Set<String> = [], looking: Task<Void, Never>?, timer: Timer?

    init(_ recents: RecentBooks, _ synced: SyncedBooks, _ books: BookDocumentController, _ updates: UpdatesState) {
        (self.recents, self.synced, self.books) = (recents, synced, books)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 470), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        (window.title, window.titleVisibility, window.titlebarAppearsTransparent, window.isMovableByWindowBackground) = ("Welcome to ImageFlow", .hidden, true, true)
        (window.isReleasedWhenClosed, window.isRestorable, window.isExcludedFromWindowsMenu, window.minSize) = (false, false, true, NSSize(width: 660, height: 420))
        window.delegate = self
        state.version = SettingsWindow.version
        state.onCommand = { command in
            let action = switch command {
            case .newBook: #selector(DocumentAppDelegate.newBook(_:))
            case .open: #selector(NSDocumentController.openDocument(_:))
            case .templates: #selector(DocumentAppDelegate.showTemplates(_:))
            case .sync: synced.app.setting == nil ? #selector(DocumentAppDelegate.showSyncSettings(_:)) : #selector(DocumentAppDelegate.showSyncedBooks(_:))
            }
            NSApp.sendAction(action, to: nil, from: nil)
        }
        state.onPerform = { [weak self] in self?.perform($0, $1) }
        state.onRename = { [weak self] book, title in
            guard let self, let folder = book.folder else { return }
            attempt { try await self.books.retitle(folder, title) }
        }
        let host = NSHostingController(rootView: WelcomeContentView(state: state, icon: NSImage(named: NSImage.applicationIconName).map(Image.init(nsImage:))).overlay(alignment: .bottomTrailing) { UpdateNoticeView(state: updates) })
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 800, height: 470))
        window.center()
        if !BookJobs.automated { windowFrameAutosaveName = "WelcomeWindow" }
        QuietChecks.keepBack(window)
        recents.onChange = { [weak self] in self?.look() }
        synced.onChange { [weak self] in self?.show() }
        synced.app.onChange { [weak self] in if self?.window?.isVisible == true { self?.synced.refresh() } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        show()
        look()
        synced.look()
        Task { await books.keepCovers() }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.synced.look() } }
    }
    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
    func windowDidBecomeKey(_ notification: Notification) { look() }

    /// Finds out where the books are now, which can take a while on a disk that is asleep.
    private func look() {
        guard window?.isVisible == true else { return }
        looking?.cancel()
        looking = Task {
            let books = recents.books, places = await RecentBooks.places(of: books)
            guard !Task.isCancelled else { return }
            (self.places, looked) = (places, Set(books.map(\.id)))
            show()
        }
        show()
    }
    private func show() {
        guard window?.isVisible == true else { return }
        let app = synced.app, rows = synced.rows
        state.isSyncSetUp = app.setting != nil
        state.problem = app.setting == nil ? nil : (app.problem ?? synced.problem).map { "Couldn’t load the books in sync. " + $0 }
        // One that was added a moment ago has no place yet.
        let known = places?.merging(recents.books.filter { !looked.contains($0.id) }.map { ($0.id, $0.folder) }) { old, _ in old }
        let books = WelcomeBook.list(recents.books, at: known, rows)
        if state.books != books { state.books = books }
        state.covers = Dictionary(uniqueKeysWithValues: books.map { book in
            let file = book.recentID.map(recents.cover), changed = file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date }
            return (book.id, .init(image: changed == nil ? book.bookID.flatMap { synced.covers[$0]?.image } : nil, file: changed == nil ? nil : file, changed: changed))
        })
        let downloads = synced.downloading
        state.downloads = Dictionary(uniqueKeysWithValues: books.compactMap { book in book.bookID.flatMap { downloads[$0] }.map { (book.id, $0) } })
    }

    // MARK: Doing

    private func attempt(_ body: @escaping () async throws -> Void) {
        Task { do { try await body() } catch is CancellationError {} catch { tell(error) } }
    }
    private func tell(_ error: any Error) {
        Logs.app("told the user: " + LogFile.words(of: error))
        guard (error as? CocoaError)?.code != .userCancelled, let window, window.isVisible else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    private func perform(_ action: WelcomeBook.Action, _ book: WelcomeBook) {
        guard let window else { return }
        switch action {
        case .open:
            guard let folder = book.folder else { return }
            books.openDocument(withContentsOf: folder, display: true) { [weak self] _, _, error in if let error { self?.tell(error) } }
        case .showInFinder: if let folder = book.folder { Outside.show(folder) }
        // Asked for by the view.
        case .rename: break
        case .locate: attempt { [self] in try await locate(book, window) }
        case .manageSync: NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil)
        case .remove: if let id = book.recentID { recents.remove(id) }
        case .download, .cancelDownload: if let row = synced.rows.first(where: { $0.id == book.syncedID }) { synced.perform(action == .download ? .download : .cancelDownload, on: row, window) }
        }
    }

    private struct AnotherBook: LocalizedError {
        let title: String, isBook: Bool
        var errorDescription: String? { isBook ? "This is not “\(title)” but another book." : "This is not an ImageFlow book." }
        var recoverySuggestion: String? { isBook ? "To work on it, open it with Open…." : "Choose the book “\(title)”." }
    }
    private func locate(_ book: WelcomeBook, _ window: NSWindow) async throws {
        guard let id = book.recentID, let place = await place(of: book, window) else { return }
        let names = await BookSession.names(in: place)
        guard let names else { throw AnotherBook(title: book.title, isBook: false) }
        if let known = book.bookID, let found = names.id, known.lowercased() != found.lowercased() { throw AnotherBook(title: book.title, isBook: true) }
        recents.move(id, to: BookPlace.canonical(place))
    }
    private func place(of book: WelcomeBook, _ window: NSWindow) async -> URL? {
        if BookJobs.automated { return Self.place }
        let panel = NSOpenPanel()
        (panel.title, panel.message, panel.prompt) = ("Locate Book", "Where is “\(book.title)” now?", "Locate")
        if let type = UTType(BookDocument.type) { panel.allowedContentTypes = [type] }
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.url : nil
    }
}

/// File › Open Recent: made anew each time it opens.
@MainActor
final class RecentsMenu: NSObject, NSMenuDelegate {
    static let shared = RecentsMenu()
    var recents: RecentBooks?

    static func item() -> NSMenuItem {
        let item = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: ""), menu = NSMenu(title: "Open Recent")
        menu.delegate = shared
        item.submenu = menu
        return item
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let books = recents?.books ?? [], titles = Dictionary(grouping: books, by: \.title)
        for book in books.prefix(15) {
            // Two of the same name are told apart by their folders.
            let title = titles[book.title]!.count > 1 ? book.title + " — " + book.folder.deletingLastPathComponent().lastPathComponent : book.title
            let item = menu.addItem(withTitle: title, action: #selector(open(_:)), keyEquivalent: "")
            (item.target, item.representedObject, item.toolTip) = (self, book.id, book.folder.path)
            if let type = UTType(BookDocument.type) {
                item.image = NSWorkspace.shared.icon(for: type)
                item.image?.size = NSSize(width: 16, height: 16)
            }
        }
        if !books.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: books.isEmpty ? nil : #selector(clear(_:)), keyEquivalent: "")
        clear.target = self
    }
    @objc private func open(_ item: NSMenuItem) {
        guard let recents, let id = item.representedObject as? String, let book = recents.books.first(where: { $0.id == id }) else { return }
        Task {
            let place = await RecentBooks.places(of: [book])[id]
            onRunLoop {
                // The user finds it in the Welcome window, and says there where it is.
                guard let place else { NSSound.beep(); return (NSApp.delegate as? DocumentAppDelegate)?.showWelcome(nil) ?? () }
                let documents = NSDocumentController.shared
                documents.openDocument(withContentsOf: place, display: true) { _, _, error in if let error { documents.presentError(error) } }
            }
        }
    }
    @objc private func clear(_ item: NSMenuItem) {
        recents?.clear()
        (NSDocumentController.shared as? BookDocumentController)?.clearSystemRecents()
    }
}
