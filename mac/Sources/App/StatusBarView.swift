import AppKit
import ImageFlowBookCore
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `StatusBarContentView` inside the macOS book window, bridging
/// `BookChromeState` updates, AppKit responder actions, the Book check's badge and `TestControl` geometry hooks.
@MainActor
final class StatusBarView: NSView {
    /// The bar's height.
    static let barHeight: CGFloat = StatusBarContentView.barHeight

    let chrome: BookChromeState
    private let host: NSHostingView<StatusBarContentView>
    private weak var book: BookWindowController?

    /// What the user has to know as long as it is so: it stands in front of every report.
    var problem: String? {
        get { chrome.problem }
        set { chrome.problem = newValue }
    }

    /// The status text currently shown in the bar.
    var statusText: String { chrome.displayedStatus }

    init(chrome: BookChromeState) {
        self.chrome = chrome
        host = NSHostingView(rootView: StatusBarContentView(chrome: chrome))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.barHeight),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The bar is in its window.
    func begin(of book: BookWindowController) {
        self.book = book
        chrome.onToggleAssets = { [weak book] in book?.toggleAssetStrip() }
        chrome.onChooseAssetsMode = { [weak book] mode in book?.setAssetsMode(mode, animated: true) }
        chrome.onCancelTask = { [weak book] in
            guard let book else { return }
            // The one that is on show.
            if book.jobs.progress != nil { book.jobs.cancelExport() } else { book.editing.copying?.cancel() }
        }
        chrome.onShowFindings = { [weak self] in self?.showFindings() }
        chrome.onClickSync = { [weak book] in book?.sync?.click() }
        chrome.onCancelTransfer = { [weak book] in book?.sync?.cancelOriginals() }
        chrome.onShowAgents = { NSApp.sendAction(#selector(DocumentAppDelegate.connectAgent(_:)), to: nil, from: nil) }
        chrome.onManageSyncedBooks = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil) }
        chrome.onShowSyncSettings = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncSettings(_:)), to: nil, from: nil) }
        chrome.onStopSyncing = { NSApp.sendAction(#selector(BookDocument.stopSyncing(_:)), to: nil, from: nil) }
        book.chromeChanged()
    }

    /// Sets the status text; the window controller's `report` calls this.
    func report(_ message: String) { chrome.report(message) }

    /// The editing hint, only while nothing is selected.
    static let selectionHint = BookChromeState.selectionHint
    func setSelectionHint(_ visible: Bool) { chrome.setSelectionHint(visible) }

    /// Converts a top-left SwiftUI rect measured inside `StatusBarContentView` into this non-flipped `NSView`'s coordinates.
    private func localRect(from swiftUI: CGRect) -> NSRect {
        guard swiftUI.width > 0 || swiftUI.height > 0 else { return .zero }
        return NSRect(x: swiftUI.minX, y: max(0, bounds.height - swiftUI.maxY), width: swiftUI.width, height: swiftUI.height)
    }

    /// The asset panel's toggle, for the test control.
    var assetsToggleState: [String: Any] {
        let local = localRect(from: chrome.statusGeometry.assetsToggle)
        let place = convert(local, to: nil)
        let visible = !isHiddenOrHasHiddenAncestor && local.width > 0
        return ["tip": chrome.assetsTooltip, "visible": visible,
                "rect": [place.minX, place.minY, place.width, place.height].map(Double.init),
                "menu": PanelMode.allCases.map(\.title)]
    }
    func clickAssetsToggle() { chrome.onToggleAssets() }
    /// The spread position the bar shows, for the test control.
    var positionText: String { chrome.spreadPosition }
    /// The badge's text, for the test control.
    var badgeText: String { chrome.checkBadge?.text ?? "" }
    /// Where the bar's pieces sit, for the test control.
    var fieldRect: NSRect { localRect(from: chrome.statusGeometry.statusField) }
    var spinnerRect: NSRect { chrome.showsSpinner ? localRect(from: chrome.statusGeometry.spinner) : .zero }
    var badgeRect: NSRect { chrome.checkBadge == nil ? .zero : convert(localRect(from: chrome.statusGeometry.badge), to: nil) }
    var taskVisible: Bool { chrome.activeTask != nil }
    var cancelVisible: Bool { chrome.activeTask?.canCancel == true }
    var shownSync: SyncWords? { chrome.syncWords }
    var syncTitle: String { chrome.syncWords?.label ?? "" }
    @objc func clickSync() { chrome.onClickSync() }

    /// The work the spinner stands for: an editor being opened or closed, a preview pass, or a layout batch.
    static func workInProgress(_ book: BookWindowController) -> Bool {
        book.pending != nil || book.previewTask != nil || book.renderingLayoutKey != nil
    }

    /// Reads the book into `BookChromeState`: the spinner while work runs, the export's task, the check badge,
    /// the selected spread's position, and sync wording.
    func refreshState(from book: BookWindowController) {
        let jobs = book.jobs
        let task = jobs.progress ?? jobs.importing ?? jobs.previewsLoading
        let busy = Self.workInProgress(book) || (jobs.exporting && task == nil)

        if chrome.assetsMode != book.assetsMode { chrome.assetsMode = book.assetsMode }
        if chrome.sidebarMode != book.sidebar.mode { chrome.sidebarMode = book.sidebar.mode }
        if chrome.inspectorMode != book.inspector.mode { chrome.inspectorMode = book.inspector.mode }
        if chrome.isFocusMode != book.isFocusMode { chrome.isFocusMode = book.isFocusMode }
        if chrome.isBusy != busy { chrome.isBusy = busy }
        let activeTask = task.map {
            BookChromeState.TaskProgress(text: $0.text, done: $0.done, total: $0.total, canCancel: $0.cancel == true)
        }
        if chrome.activeTask != activeTask { chrome.activeTask = activeTask }
        #if !IMAGEFLOW_RELEASE
        let editNotice = book.editing.isCopy ? "Temporary copy of the book" : "Editing the book in place"
        if chrome.editNotice != editNotice { chrome.editNotice = editNotice }
        #endif

        let checkBadge: BookChromeState.CheckBadge?
        if jobs.report != nil || jobs.checking {
            checkBadge = BookChromeState.CheckBadge(
                isChecking: jobs.checking,
                hasReport: jobs.report != nil,
                text: jobs.badgeText,
                errorCount: jobs.errorCount,
                warningCount: jobs.warningCount,
                isErrorState: jobs.report?.state == "error"
            )
        } else {
            checkBadge = nil
        }
        if chrome.checkBadge != checkBadge { chrome.checkBadge = checkBadge }

        let agents = AgentsAtWork.shown
        if chrome.agents != agents { chrome.agents = agents }
        let dock = "\(ObjectIdentifier(book))", moving = book.sync?.status?.fetching
        DockProgress.show(dock + " export", jobs.progress.map { ($0.done, $0.total) })
        DockProgress.show(dock + " import", jobs.importing.map { ($0.done, $0.total) })
        DockProgress.show(dock + " originals", moving.map { ($0.done, $0.total) })
        if chrome.syncWords != book.sync?.words { chrome.syncWords = book.sync?.words }
        let sheets = book.canvas.document.sheets.count
        let spreadPosition = sheets > 0 ? "Spread \(min(book.requested, sheets - 1) + 1) of \(sheets)" : ""
        if chrome.spreadPosition != spreadPosition { chrome.spreadPosition = spreadPosition }
    }

    /// Opens (or closes) the Book check's panel.
    @objc func showFindings() { book?.check.toggle() }

    /// The window is gone, whatever was under way in it.
    func end(of book: BookWindowController) {
        for task in ["export", "import", "originals"] { DockProgress.show("\(ObjectIdentifier(book)) " + task, nil) }
    }
}
