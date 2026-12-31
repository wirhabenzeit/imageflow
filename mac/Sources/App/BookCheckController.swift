import AppKit
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI
import SwiftUI

/// The Book check's panel as a window of its own that floats over the book: it stays open while findings are looked at
/// and fixed. A click in it leaves the book window the key one, so that typing and Undo stay the book's.
final class BookCheckPanel: NSPanel {
    /// Escape.
    override func cancelOperation(_ sender: Any?) { close() }
}

/// Keeps the panel's state as the book's check has it, and does in the book what is asked for in the panel.
@MainActor
final class BookCheckController: NSObject, NSWindowDelegate {
    let state = BookCheckState()
    private let workspace: BookWorkspace, jobs: BookJobs, bookWindow: NSWindow
    /// Has a mark at each sheet with a problem.
    private let sheets: SheetListModel
    /// What is done in the window with a finding.
    var goToSheet: (Int) -> Void = { _ in }
    var page: () -> PageChannel? = { nil }
    var thumbnailPath: (_ photo: String) -> String? = { _ in nil }
    private(set) var panel: BookCheckPanel?
    /// The page outlines a box.
    private var isOutlining = false
    private var wanted: Set<String> = []

    init(workspace: BookWorkspace, jobs: BookJobs, sheets: SheetListModel, bookWindow: NSWindow, isReadOnly: Bool) {
        (self.workspace, self.jobs, self.sheets, self.bookWindow) = (workspace, jobs, sheets, bookWindow)
        super.init()
        state.canLocate = !isReadOnly
        state.onGo = { [weak self] in self?.go(to: $0) }
        state.onClear = { [weak self] in self?.outline(nil) }
        state.onCopy = { words in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(words, forType: .string)
        }
        state.onNeedsThumbnail = { [weak self] in self?.thumbnail($0) }
    }

    var isShown: Bool { panel?.isVisible ?? false }

    /// Shows the findings of the sheet `scope`, or of the whole book, and gives the panel the keys.
    func show(scope: String?) {
        state.open(scope: scope)
        refresh()
        let panel = self.panel ?? make()
        if panel.parent == nil { bookWindow.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
    }

    /// A click on the badge: the cover's findings while the cover is selected, else the book's.
    func toggle() {
        if isShown { return close() }
        show(scope: selectedSheet == ".cover" ? ".cover" : nil)
    }

    func close() { panel?.close() }

    func windowWillClose(_ notification: Notification) {
        state.close()
        if let panel { bookWindow.removeChildWindow(panel) }
    }

    private var selectedSheet: String? { workspace.requestedSheetID }

    /// Reads the check and the book into the panel's state; with every change of what the window shows.
    func refresh() {
        state.update(rows: jobs.rows, checking: jobs.checking, hasReport: jobs.report != nil)
        let numbers = Dictionary((workspace.sheets?.rows ?? []).map { ($0.id.text, $0.pages) }, uniquingKeysWith: { first, _ in first })
        if state.pageNumbers != numbers { state.pageNumbers = numbers }
        let selected = selectedSheet
        if state.selectedSheet != selected { state.selectedSheet = selected }
        let marks = jobs.rows.marks
        if sheets.marks != marks { sheets.marks = marks }
    }

    private func make() -> BookCheckPanel {
        let panel = BookCheckPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                                   styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: true)
        panel.title = "Book Check"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.delegate = self
        let host = NSHostingController(rootView: BookCheckPanelView(state: state))
        // The panel has the size the user gives it, not the list's.
        host.sizingOptions = [.minSize]
        panel.contentViewController = host
        panel.setContentSize(NSSize(width: 420, height: 480))
        // Above the badge that opens it, at the window's lower right.
        let window = bookWindow.frame
        panel.setFrameOrigin(NSPoint(x: window.maxX - panel.frame.width - 16, y: window.minY + 44))
        if !BookJobs.automated { panel.setFrameAutosaveName("BookCheckPanel") }
        self.panel = panel
        return panel
    }

    private static let checkSpread = "app:check-spread"

    /// The page's sheet menu, with Check This Spread before Delete where the selected sheet has findings. The page's own
    /// findings are those of what it has drawn; the app's are the whole book's.
    func added(to ask: AppAsksShowMenu) -> AppAsksShowMenu {
        guard ask.sheet == true, let sheet = selectedSheet, jobs.rows.marks[sheet] != nil else { return ask }
        var items = ask.items
        let end = items.lastIndex { $0.id == nil && $0.submenu == nil } ?? items.count
        items.insert(contentsOf: [PageMenuItem(), PageMenuItem(id: Self.checkSpread, label: "Check This Spread")], at: end)
        return AppAsksShowMenu(items: items, sheet: ask.sheet)
    }

    /// The entry that was chosen is the app's own, and done.
    func takes(_ chosen: String?) -> Bool {
        guard chosen == Self.checkSpread, let sheet = selectedSheet else { return false }
        jobs.checkByHand(scope: sheet)
        return true
    }

    private func go(to item: BookCheckRow.Item) {
        guard let index = workspace.index(of: item.target) else { QuietChecks.beep(); return }
        goToSheet(index)
        outline(item)
    }

    /// Has the live editor outline the box or element a finding is about, or none.
    private func outline(_ item: BookCheckRow.Item?) {
        let box = item?.box ?? item?.element
        guard box != nil || isOutlining else { return }
        isOutlining = box != nil
        page()?.send(PageAsksShowFinding(spread: box == nil ? nil : item?.target, box: box, page: item?.page), mustGo: true) { _ in }
    }

    private func thumbnail(_ photo: String) {
        guard state.thumbnails[photo] == nil, !wanted.contains(photo),
              let path = thumbnailPath(photo) else { return }
        wanted.insert(photo)
        _ = AssetThumbnailCache.shared.request(path: path) { [weak self] image in
            guard let self else { return }
            self.wanted.remove(photo)
            if let image { self.state.thumbnails[photo] = image }
        }
    }
}
