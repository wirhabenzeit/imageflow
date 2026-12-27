import AppKit
import ImageFlowSync
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Synced Books (src/SyncWindow.tsx): hosts the cross-platform SwiftUI `SyncedBooksContentView` in a macOS window.
@MainActor
final class SyncedBooksWindow: NSWindowController, NSWindowDelegate {
    let books: SyncedBooks
    let state = SyncedBooksState()
    private var timer: Timer?

    init(_ books: SyncedBooks) {
        self.books = books
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Synced Books"
        (window.isReleasedWhenClosed, window.isRestorable, window.isExcludedFromWindowsMenu, window.minSize) = (false, false, true, NSSize(width: 620, height: 280))
        window.delegate = self
        QuietChecks.keepBack(window)
        state.onShowSettings = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncSettings(_:)), to: nil, from: nil) }
        state.onCleanUp = { [weak self] in self?.clean() }
        state.onPerform = { [weak self] action, id in _ = self?.perform(action, id) }
        let host = NSHostingController(rootView: SyncedBooksContentView(state: state))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 760, height: 460))
        window.center()
        if !BookJobs.automated { windowFrameAutosaveName = "SyncedBooksWindow" }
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
        books.perform(action, on: row, window)
        return true
    }

    private func clean() { if let window { books.cleanUp(window) } }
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
