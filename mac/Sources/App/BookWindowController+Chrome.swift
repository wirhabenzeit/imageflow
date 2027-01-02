import AppKit
import ImageFlowBook
import ImageFlowConcurrency
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowSyncSetup
import ImageFlowUI

/// The bars of the window: what they show follows its owners (`followState`), and Focus Mode, which is of all panels, is done here.
extension BookWindowController {
    // MARK: The layout of the window

    /// The panels and the canvas as this layout has them, in a window that opens. That is no choice of the user's, so it is not kept for the next one.
    func show(_ layout: BookWindowLayout) {
        isShowingLayout = true
        defer { isShowingLayout = false }
        workspace.leaveFocus()
        sidebar.show(layout.modes.sidebar, width: layout.sidebarWidth)
        inspector.show(layout.modes.inspector, width: layout.inspectorWidth)
        assetsPane.show(layout.modes.assets, height: layout.assetsHeight)
        canvasShows.show(layout.canvas)
    }

    /// The user has arranged the window: the next one opens so, and this one if macOS opens it again.
    func layoutChanged() {
        guard !isShowingLayout, !focusTransition else { return }
        services.preferences.layout = workspace.layout
        bookWindow.invalidateRestorableState()
    }

    /// A panel brought back by hand ends Focus Mode: the layout in force is the one to remember from then on.
    /// A toggle in progress (which hides the panels one by one) is left alone.
    private func endFocusIfBroken() {
        guard workspace.modesBeforeFocus != nil, !focusTransition, !workspace.hidesAllPanels else { return }
        workspace.leaveFocus()
        layoutChanged()
    }

    /// The sidebar, the assets or the Inspector was brought into another mode.
    func panelModeChanged() {
        endFocusIfBroken()
        shell?.placeSidebarButton()
    }

    /// Hides the sidebar, the assets and the inspector, or brings them back in the modes they had.
    @objc func toggleFocusMode() {
        focusTransition = true
        defer {
            focusTransition = false
            layoutChanged()
            panelModeChanged()
        }
        if workspace.isFocusMode, let modes = workspace.leaveFocus() {
            sidebar.setMode(modes.sidebar)
            assetsPane.set(modes.assets)
            inspector.setMode(modes.inspector)
        } else if workspace.hidesAllPanels {
            // Nothing to hide: show the panels in their last visible modes instead.
            sidebar.toggle()
            assetsPane.toggle()
            inspector.toggle()
        } else {
            workspace.enterFocus()
            sidebar.setMode(.hidden)
            assetsPane.set(.hidden)
            inspector.setMode(.hidden)
        }
    }

}

/// What of a window is told of changes, as AppKit cannot observe them or something they are made of cannot be observed (`BookWindowController.followState`).
@MainActor
struct ChromeFollowers {
    let canvas, position, presentation: Follower, others: [Follower]
    func end() { for follower in [canvas, position, presentation] + others { follower.end() } }
}

extension BookWindowController {
    /// The bars read most of what they show from its owners (`BookChromeSource`). What is left is worked out again when something it is made of changes.
    /// The zoom is AppKit's and says so itself (`showZoom`), and so does a text whose Undo is meant (`historyChanged`).
    func followState() {
        chrome.source = self
        followers = ChromeFollowers(
            canvas: Follower { [weak self] in self?.canvasShows.refresh() },
            position: Follower { [weak self] in
                guard let self else { return }
                let place = workspace.requestedIndex ?? 0, count = canvas.document.sheets.count
                chrome.set(\.spreadPosition, count > 0 ? "Spread \(min(place, count - 1) + 1) of \(count)" : "")
            },
            presentation: Follower { [weak self] in
                guard let self else { return }
                chrome.set(\.canPresent, offersPresentation)
            },
            others: [
                Follower { [weak self] in self?.check.refresh() },
                // The assets of the book, for the strip. Manage Assets and the Inspector follow them themselves.
                Follower(of: { [weak self] in self?.assets }) { [weak self] in
                    guard let self, let assets = $0 else { return }
                    assetStrip.model.apply(assets)
                    assetsPane.adopt(assetStrip.model.viewOptions.earlierHeight)
                    showImported()
                    assetOperations.askForPhotosAccessIfNeeded(assets)
                },
                Follower { [weak self] in
                    guard let self else { return }
                    emptyBook.isEnabled = acceptsEdits
                },
            ] + inspector.followers
        )
        let center = NotificationCenter.default
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] { center.addObserver(self, selector: #selector(sheetsOfWindowChanged), name: name, object: bookWindow) }
        #if !IMAGEFLOW_RELEASE
        chrome.editNotice = editing.isCopy ? "Temporary copy of the book" : "Editing the book in place"
        #endif
        showZoom()
    }
    /// A presentation does not begin under a question.
    @objc private func sheetsOfWindowChanged() { followers?.presentation.again() }

    /// How the canvas is zoomed, after everything that changes it: the canvas tells of its view (`CanvasScrollView.onViewportChange`).
    func showZoom() {
        let isFitted = canvas.isFitted, isApproximate = canvas.displayScale.approximate
        chrome.set(\.zoomLabel, isFitted ? "Fit" : "\(Int((canvas.printZoom * 100).rounded()))%")
        chrome.set(\.isZoomFitted, isFitted)
        chrome.set(\.zoomApproximate, isApproximate)
        chrome.set(\.zoomTooltip, BookChromeState.makeZoomTooltip(fitted: isFitted, hasSheetWidth: canvas.sheetWidthMM != nil, approximate: isApproximate))
        chrome.set(\.canZoomOut, canvasShows.canZoomOut)
        chrome.set(\.canZoomIn, canvasShows.canZoomIn)
    }

    /// What a click in the status bar does.
    func connectStatusBar() {
        chrome.onToggleAssets = { [weak self] in self?.assetsPane.toggle() }
        chrome.onChooseAssetsMode = { [weak self] mode in self?.assetsPane.set(mode, animated: true) }
        chrome.onCancelTask = { [weak self] in
            guard let self else { return }
            // The one that is on show.
            if editing.exports.progress != nil { editing.exports.cancel() } else { editing.copying?.cancel() }
        }
        chrome.onShowFindings = { [weak self] in self?.check.toggle() }
        chrome.onConvert = { [weak self] in (self?.document as? BookDocument)?.convertBook(nil) }
        chrome.onClickSync = { [weak self] in self?.sync?.click() }
        chrome.onCancelTransfer = { [weak self] in self?.sync?.cancelOriginals() }
        chrome.onShowAgents = { NSApp.sendAction(#selector(DocumentAppDelegate.connectAgent(_:)), to: nil, from: nil) }
        chrome.onManageSyncedBooks = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil) }
        chrome.onShowSyncSettings = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncSettings(_:)), to: nil, from: nil) }
        chrome.onStopSyncing = { NSApp.sendAction(#selector(BookDocument.stopSyncing(_:)), to: nil, from: nil) }
    }

    /// The window is gone, whatever was under way in it.
    func endChrome() {
        followers?.end()
        shell.end()
    }
}

extension BookWindowController: BookChromeSource {
    /// The jobs of the book, which all of its windows show. The previews of photos without a file (Apple Photos, Lightroom) while nothing else is on show.
    private var task: JobProgress? { editing.exports.progress ?? copying ?? previewsLoading }
    var copying: JobProgress? {
        editing.copyProgress.now.map {
            JobProgress(text: $0.stage == .preparing ? "Preparing original \(min($0.done + 1, $0.total)) of \($0.total)…" : "Copying \($0.done) of \($0.total) into the book…", done: $0.done, total: $0.total,
                        canCancel: $0.stage != .importing)
        }
    }
    private var previewsLoading: JobProgress? {
        guard let progress = editing.pictures?.progress, progress.total > 0 else { return nil }
        return JobProgress(text: "Loading previews \(progress.done) of \(progress.total)…", done: progress.done, total: progress.total)
    }
    /// The spinner, while an editor is opened or closed or pictures are drawn.
    var isBusy: Bool { isDrawing || editing.exports.isRunning && task == nil }
    var activeTask: BookChromeState.TaskProgress? { task.map { .init(text: $0.text, done: $0.done, total: $0.total, canCancel: $0.canCancel) } }
    var isExporting: Bool { editing.exports.isRunning }
    var canExportContent: Bool { jobs.canExport(cover: false) }
    var checkBadge: BookChromeState.CheckBadge? {
        let checks = editing.checks, report = checks.report
        guard report != nil || checks.checking else { return nil }
        return .init(isChecking: checks.checking, hasReport: report != nil, text: checks.badgeText, errorCount: checks.errorCount, warningCount: checks.warningCount, isErrorState: report?.state == "error")
    }
    var syncWords: SyncWords? { sync?.words }
    var agents: [String]? { AgentsAtWork.shown }
}

extension BookWindowController {
    /// Undo and Redo in the toolbar may be about something else now (`UndoRouting`).
    func historyChanged() { shell?.historyChanged() }

    /// Where the book of this window is.
    var folderOfDocument: URL? { (document as? NSDocument)?.fileURL }
}

extension BookChromeState {
    /// Only what is another one is told to the bars.
    func set<Value: Equatable>(_ property: ReferenceWritableKeyPath<BookChromeState, Value>, _ value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }
}
