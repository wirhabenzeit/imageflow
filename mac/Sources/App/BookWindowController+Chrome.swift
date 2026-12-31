import AppKit
import ImageFlowBook
import ImageFlowMacViews
import ImageFlowUI

/// The bars of the window: what they show follows its owners (`followState`), and what belongs to no one panel is done here: Focus Mode, and the File menu's export items.
extension BookWindowController {
    // MARK: The layout of the window

    /// The panels and the canvas as this layout has them, in a window that opens. That is no choice of the user's, so it is not kept for the next one.
    func show(_ layout: BookWindowLayout) {
        isShowingLayout = true
        defer { isShowingLayout = false }
        workspace.leaveFocus()
        sidebar.show(layout.modes.sidebar, width: layout.sidebarWidth)
        inspector.show(layout.modes.inspector, width: layout.inspectorWidth)
        assetsPane.set(layout.modes.assets)
        canvasShows.show(layout.canvas)
    }

    /// The user has arranged the window: the next one opens so, and this one if macOS opens it again.
    func layoutChanged() {
        guard !isShowingLayout, !focusTransition else { return }
        PanelPreferences.layout = workspace.layout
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

    @objc func exportContentPDF() { jobs.export(cover: false) }
    @objc func exportCoverPDF() { jobs.export(cover: true) }
    @objc func exportProofPDF() { jobs.exportProof() }
}

/// What the followers of a window keep up to date (`BookWindowController.followState`), and those of them that are told of what cannot be observed.
@MainActor
struct ChromeFollowers {
    let canvas, position, presentation: Follower, others: [Follower]
    func end() { for follower in [canvas, position, presentation] + others { follower.end() } }
}

extension BookWindowController {
    /// The bars and the panels show what the owners of the state have: each part is worked out again when something it is made of changes, and nothing else is.
    /// Zoom, Undo and Redo are AppKit's and say so themselves (`showZoom`, `historyChanged`).
    func followState() {
        followers = ChromeFollowers(
            canvas: Follower { [weak self] in self?.canvasShows.refresh() },
            position: Follower { [weak self] in
                guard let self else { return }
                let place = editorBridge.requested, count = canvas.document.sheets.count
                chrome.set(\.spreadPosition, count > 0 ? "Spread \(min(place, count - 1) + 1) of \(count)" : "")
            },
            presentation: Follower { [weak self] in
                guard let self else { return }
                chrome.set(\.canPresent, offersPresentation)
            },
            others: [
                Follower { [weak self] in self?.showWork() },
                Follower { [weak self] in self?.showExports() },
                Follower { [weak self] in self?.showCheckBadge() },
                Follower { [weak self] in self?.check.refresh() },
                Follower { [weak self] in self?.showSync() },
                Follower { [weak self] in
                    guard let self else { return }
                    emptyBook.isEnabled = acceptsEdits
                },
            ]
        )
        let center = NotificationCenter.default
        for name in [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification] { center.addObserver(self, selector: #selector(sheetsOfWindowChanged), name: name, object: bookWindow) }
        chrome.agents = AgentsAtWork.shown
        #if !IMAGEFLOW_RELEASE
        chrome.editNotice = editing.isCopy ? "Temporary copy of the book" : "Editing the book in place"
        #endif
        showZoom()
    }
    /// A presentation does not begin under a question.
    @objc private func sheetsOfWindowChanged() { followers?.presentation.again() }

    /// The spinner while an editor is opened or closed or pictures are drawn, and the task that the bar tells of.
    private func showWork() {
        let task = jobs.progress ?? jobs.importing ?? jobs.previewsLoading
        chrome.set(\.isBusy, isDrawing || jobs.exporting && task == nil)
        chrome.set(\.activeTask, task.map { .init(text: $0.text, done: $0.done, total: $0.total, canCancel: $0.cancel == true) })
        showInDock("export", jobs.progress.map { ($0.done, $0.total) })
        showInDock("import", jobs.importing.map { ($0.done, $0.total) })
    }
    private func showExports() {
        chrome.set(\.isExporting, jobs.exporting)
        chrome.set(\.canExportContent, jobs.canExport(cover: false))
        chrome.set(\.canExportCover, jobs.canExport(cover: true))
        chrome.set(\.canExportProof, jobs.canExport(cover: false))
    }
    private func showCheckBadge() {
        guard jobs.report != nil || jobs.checking else { return chrome.set(\.checkBadge, nil) }
        chrome.set(\.checkBadge, .init(isChecking: jobs.checking, hasReport: jobs.report != nil, text: jobs.badgeText, errorCount: jobs.errorCount, warningCount: jobs.warningCount,
                                      isErrorState: jobs.report?.state == "error"))
    }
    private func showSync() {
        chrome.set(\.syncWords, sync?.words)
        showInDock("originals", (sync?.status?.fetching).map { ($0.done, $0.total) })
    }
    private func showInDock(_ task: String, _ progress: (done: Int?, total: Int?)?) { DockProgress.show("\(ObjectIdentifier(self)) " + task, progress) }

    /// How the canvas is zoomed, after everything that changes it: the canvas tells of its view (`CanvasScrollView.onViewportChange`).
    func showZoom() {
        let zoom = canvas.magnification, isFitted = canvas.isFitted, isApproximate = canvas.displayScale.approximate
        chrome.set(\.zoomLabel, isFitted ? "Fit" : "\(Int((canvas.printZoom * 100).rounded()))%")
        chrome.set(\.isZoomFitted, isFitted)
        chrome.set(\.zoomApproximate, isApproximate)
        chrome.set(\.zoomTooltip, BookChromeState.makeZoomTooltip(fitted: isFitted, hasSheetWidth: canvas.sheetWidthMM != nil, approximate: isApproximate))
        chrome.set(\.canZoomOut, zoom > canvas.minMagnification + 0.001)
        chrome.set(\.canZoomIn, zoom < canvas.maxMagnification - 0.001)
    }

    /// What a click in the status bar does.
    func connectStatusBar() {
        chrome.onToggleAssets = { [weak self] in self?.assetsPane.toggle() }
        chrome.onChooseAssetsMode = { [weak self] mode in self?.assetsPane.set(mode, animated: true) }
        chrome.onCancelTask = { [weak self] in
            guard let self else { return }
            // The one that is on show.
            if jobs.progress != nil { jobs.cancelExport() } else { editing.copying?.cancel() }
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
        for task in ["export", "import", "originals"] { showInDock(task, nil) }
    }
}

extension BookWindowController {
    /// Undo and Redo in the toolbar may be about something else now (`UndoRouting`).
    func historyChanged() { shell?.historyChanged() }

    /// Where the book of this window is.
    var folderOfDocument: URL? { (document as? NSDocument)?.fileURL }
}
