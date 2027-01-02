import AppKit
import ImageFlowOpenBook
import ImageFlowSync
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Synced Books: hosts the cross-platform SwiftUI `SyncedBooksContentView` in a macOS window.
@MainActor
final class SyncedBooksWindow: NSWindowController, NSWindowDelegate {
    let books: SyncedBooks
    let state = SyncedBooksState()
    private var timer: Timer?

    private let ports: AppPorts

    init(_ books: SyncedBooks, _ services: WindowServices) {
        (self.books, ports) = (books, services.ports)
        let window = NSWindow([.titled, .closable, .miniaturizable, .resizable])
        super.init(window: window)
        window.title = "Synced Books"
        state.onShowSettings = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncSettings(_:)), to: nil, from: nil) }
        state.onCleanUp = { [weak self] in self?.clean() }
        state.onPerform = { [weak self] action, id in _ = self?.perform(action, id) }
        fillWindow(with: SyncedBooksContentView(state: state), size: NSSize(width: 760, height: 460), minSize: NSSize(width: 620, height: 280), savedAs: services.preferences.frameName("SyncedBooksWindow"))
        books.onChange { [weak self] in self?.show() }
        books.app.onChange { [weak self] in if self?.window?.isVisible == true { self?.books.refresh() } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        if window?.isVisible != true { books.forgetCleanUp() }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        show()
        books.look()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.books.look() } }
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }

    func windowDidBecomeKey(_ notification: Notification) { books.look() }

    private func show() {
        let app = books.app, hasStorage = app.place != nil
        state.place = app.setting?.name ?? "Sync is off"
        state.summary = hasStorage && books.remote != nil ? BookList.summary(books.rows) : ""
        if app.setting == nil {
            state.emptyMessage = "Sync is off on this Mac. Choose what books sync through in Settings."
        } else if let problem = app.problem ?? books.problem {
            state.emptyMessage = "Couldn’t load the book list. " + problem
        } else if books.remote == nil {
            state.emptyMessage = "Looking for books…"
        } else {
            state.emptyMessage = "No books on this Mac or in “\(app.place ?? "")”."
        }
        let total = books.total.map { StorageWords.size($0) + " in “\(app.place ?? "")”" } ?? ""
        state.storageFooter = books.cleaning ?? (books.rows.isEmpty ? "" : books.problem ?? total)
        state.canCleanUp = hasStorage && !books.isCleaning && books.remote != nil
        state.rows = books.rows.map { row in
            let usage = row.listing?.book.state == .synced ? row.bookID.flatMap { books.usage[$0]?.usage } : nil
            return SyncedBooksState.Row(
                row: row,
                cover: row.bookID.flatMap { books.covers[$0]?.image },
                storageText: usage.map { StorageWords.size($0.bytes) } ?? "",
                storageDetail: usage.map(StorageWords.parts)
            )
        }
    }

    /// For checks, too: does what a button or a menu item of the row does. False when the row does not offer it.
    @discardableResult func perform(_ action: SyncedBookRow.Action, _ id: String) -> Bool {
        guard let window, let row = books.rows.first(where: { $0.id == id }), row.actions.contains(action) else { return false }
        books.perform(action, on: row, SyncedBooksAsker(window: window, ports: ports))
        return true
    }

    private func clean() { if let window { books.cleanUp(SyncedBooksAsker(window: window, ports: ports)) } }
    func clickCleanUp() { if state.canCleanUp { clean() } }

    var words: [String: Any] {
        ["place": state.place, "summary": state.summary, "storage": state.storageFooter, "empty": state.rows.isEmpty ? state.emptyMessage : "",
         "rows": state.rows.map { entry in
             let row = entry.row
             return ["id": row.id, "title": row.title, "place": row.place, "status": row.status,
                     "isOn": row.isOn.map { $0 as Any } ?? NSNull(), "actions": row.actions.map(\.rawValue)] as [String: Any]
         }]
    }
}

extension AppSync: SyncedBooksApp {}

extension BookDocumentController: SyncedBooksLibrary {
    func shows(download bookID: String, _ progress: (done: Int, total: Int)?) {
        DockProgress.show("download " + bookID, progress.map { ($0.done, $0.total) })
        if progress != nil { setup?.windows.notices.began("download " + bookID) }
    }
    func noted(download bookID: String, _ failure: (any Error)?) {
        Logs.sync("download", failure.map(LogFile.words(of:)) ?? "done", book: bookID)
        setup?.windows.notices.ended("download " + bookID, failure == nil ? .downloaded : failure is CancellationError || (failure as? URLError)?.code == .cancelled ? nil : .downloadFailed)
    }
    var openBooks: [OpenSyncedBook] { books.compactMap { document in document.sync.map { OpenSyncedBook(session: document.session, sync: $0) } } }
    func open(_ folder: URL) async throws -> BookSyncModel? {
        let document: BookDocument? = try await withCheckedThrowingContinuation { answer in
            openDocument(withContentsOf: folder, display: true) { document, _, error in
                if let error { answer.resume(throwing: error) } else { answer.resume(returning: document as? BookDocument) }
            }
        }
        return document?.sync
    }
    func reveal(_ folder: URL) { ports.show(folder) }
}

/// A window of the Mac in which something is done with synced books.
struct SyncedBooksAsker: SyncedBooksAsking {
    let window: NSWindow, ports: AppPorts
    var isOpen: Bool { window.isVisible }
    func ask(_ question: SyncQuestion) async -> Int { await ports.answer(to: question, on: window) }
    func tell(_ error: any Error) async { _ = await ports.answer(to: NSAlert(error: error), on: window) }
    func placeForDownload(named name: String) async -> URL? {
        await ports.place(.init(purpose: .downloadBook, title: "Download Book", prompt: "Download", name: name), on: window)
    }
}
