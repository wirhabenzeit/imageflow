import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowLiveEditor
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import Observation

/// The embedded editor of a book window: its page and the channel to it, and the one sheet that is live in it.
///
/// Selecting another sheet finishes the live one (the canvas keeps a capture of it), then opens the next. `DocumentCoordinator` owns the transition
/// rules; every command to the page waits for the previous reply, so selection changes coalesce: only the latest request opens. What goes to the page and comes
/// back is `LivePage`'s, and what the window makes of it is in EditorBridge+Page.swift. This has the browser's view, where it is, and the events over it.
@MainActor @Observable
final class EditorBridge {
    unowned let host: BookWindowController
    /// What the window shows of the book: its sheets, of which one is live here.
    let workspace: BookWorkspace
    /// Draws the sheets that are not live, and takes the picture of one that leaves the editor.
    private let previews: PreviewPipeline
    let engine: EditorEngine
    let editing: BookEditing
    let bookWindow: BookDocumentWindow
    let canvas: CanvasScrollView
    let editBar: EditBarView
    private let statusBar: StatusBarView
    private let canvasColumn: NSView
    private let assetStripEdge: NSView

    var coordinator = DocumentCoordinator() { didSet { host.editorCoordinatorDidChange() } }

    /// The embedded editor, created on the first open and moved from sheet to sheet.
    private(set) var browser: NSView?
    /// Hosts the editor over the selected sheet. While the editor is nearly transparent the container reports
    /// no hit-test target, so clicks, scrolls and gestures fall through to the sheet preview beneath.
    private(set) var editorContainer: EditorContainerView?
    /// Over the editor while it has yet to draw a swap of the sheet's pages (BookWindowController+Swap.swift).
    var swappedLiveSheet: SwappedSheetView? { didSet { if oldValue !== swappedLiveSheet { oldValue?.removeFromSuperview() } } }

    /// The editor's page, one for each editor view: what it says of itself, and how what is open in it is ended.
    private(set) var livePage: LivePage?
    let pageMenu: PageMenu
    /// The user is asked what to do about a page that cannot finish.
    var isAskingToDiscard = false

    var page: PageChannel? { livePage?.channel }
    var pageEditing: PageEditing? { livePage?.editing }
    /// Text is being typed in the page: ⌘Z is about that.
    var pageTyping: Bool { livePage?.isTyping == true }
    /// The page has edits the app has not answered, or has not even been asked for.
    var pageHasEdits: Bool { livePage?.edits.arePending == true }
    /// What the first of them is called whose answer did not reach the page: it does not know whether the book has it.
    var pageUnconfirmed: String? { livePage?.edits.unconfirmed }
    var pageHasEditor: Bool { pageEditing != nil || editBarState.kind != .none }

    /// The bar follows the page: the editor is live on a sheet.
    private var editBarFollows = false
    private var editBarVersion = -1
    /// When the bar last changed.
    private(set) var editBarAppliedAt = Date.distantPast
    #if !IMAGEFLOW_RELEASE
    /// The last note that a check had the page send back.
    private(set) var pageNote = ""
    #endif
    /// Whether the user is editing in the page, as `reportEditing` last said.
    private(set) var isEditingInPage = false
    private(set) var editBarState: EditBarState = .none { didSet { host.editorEditBarDidChange(editBarState) } }

    /// Where a drop can land on the sheets that the page showed last, by spread (`BookWindowController+Drops.swift`).
    var livePlaces: [String: SheetPlaces] { livePage?.places ?? [:] }
    /// What the user is dragging out of a box of the live page, until the drag leaves the sheet.
    private var carried: DraggedContent?
    /// What the editor page last said of the page that is selected there. Which one the window is about the workspace has (`requestedSide`).
    var reportedSelection: PageSelected? { livePage?.selection }

    private var started = 0.0
    private var captureTask: Task<Void, Never>?
    /// A click on the selected sheet's preview, replayed into the editor once it shows that sheet.
    private var queuedClick: (sheet: String, at: CGPoint)?
    private var wheelMonitor: Any?
    private var pinchMonitor: Any?
    private var carryMonitor: Any?
    /// Whether the trackpad pinch in progress began over the editor, latched for the whole gesture
    /// (AppKit latches a gesture to the view under the cursor where the gesture began; see `show(menu:)`).
    private var pinchInEditor = false

    init(host: BookWindowController, workspace: BookWorkspace, previews: PreviewPipeline, engine: EditorEngine, editing: BookEditing, bookWindow: BookDocumentWindow,
         canvas: CanvasScrollView, editBar: EditBarView, statusBar: StatusBarView,
         canvasColumn: NSView, assetStripEdge: NSView) {
        self.host = host
        pageMenu = PageMenu(host.ports)
        self.workspace = workspace
        self.previews = previews
        self.engine = engine
        self.editing = editing
        self.bookWindow = bookWindow
        self.canvas = canvas
        self.editBar = editBar
        self.statusBar = statusBar
        self.canvasColumn = canvasColumn
        self.assetStripEdge = assetStripEdge
        previews.editor = self
    }

    /// Whether the window takes an edit: the book is open, and not for reading only.
    var acceptsEdits: Bool { coordinator.acceptsEdits && !isReadOnly }
    var isReadOnly: Bool { editing.session.isReadOnly }

    /// The sheet the editor shows, from its open request until it finishes.
    var active: String? { coordinator.active }
    /// Where that is on the canvas; nil also for a sheet that the book has lost.
    var activeIndex: Int? { workspace.index(of: active) }
    /// The sheet that is selected is the one in the editor, or none is and the editor is empty.
    var holdsRequestedSheet: Bool { active == workspace.requestedSheetID }
    /// The serial number of the command awaiting its reply (or the capture blocking further commands).
    var pending: Int? { coordinator.blockingID }

    /// The window goes: nothing is captured any more, and the events are left alone.
    func end() {
        captureTask?.cancel()
        removeEventMonitors()
    }
    /// The book has other sheets, or another order of them. The page would wait in vain to show the sheet once more as it was, and the picture would have the page numbers of before:
    /// the sheet stays out of date, and is drawn again.
    func abandonCapture() {
        guard coordinator.capturing else { return }
        captureTask?.cancel()
        finishEndedUI()
        coordinator.completeCapture()
    }
    func closeEditor() {
        if let browser { engine.closeEditorView(browser) }
        browser = nil
    }

    // MARK: - The selected page

    func take(_ selection: PageSelected) {
        // While the page opens another sheet it speaks of the one before.
        guard selection.spread == active, holdsRequestedSheet, pending == nil else { return }
        setSide(selection.page.flatMap(PageSide.init))
    }

    /// The page has opened the sheet: it shows the page that was chosen meanwhile, or the app takes the one it shows.
    func matchSelectedPage() {
        guard let spread = workspace.requestedSheetID else { return }
        if let side = workspace.requestedSide {
            if reportedSelection != PageSelected(spread: spread, page: side.rawValue) { page?.send(PageAsksSelectPage(spread: spread, page: side.rawValue)) { _ in } }
        } else if let reportedSelection, reportedSelection.spread == spread { setSide(reportedSelection.page.flatMap(PageSide.init)) }
    }

    /// The page of the selected sheet that the panels and Place on Current Spread are about, as a click on it chooses it.
    func choosePage(_ side: PageSide) {
        setSide(side)
        matchSelectedPage()
    }

    private func setSide(_ side: PageSide?) {
        let before = workspace.requestedPage
        workspace.request(side: side)
        showPageOutline()
        guard workspace.requestedPage != before else { return }
        host.editorSideDidChange()
    }

    func showPageOutline() {
        guard let spread = workspace.requestedSheetID, let index = workspace.requestedIndex, let sheets = workspace.shownSheets else { return canvas.document.pageOutline = nil }
        let isSplit = sheets.split.contains(spread), side = sheets.pages.side(of: index, selected: workspace.requestedSide) ?? (isSplit ? .left : nil)
        let isWhole = sheets.pages.halves.indices.contains(index) && sheets.pages.halves[index].count < 2
        canvas.document.pageOutline = isWhole ? nil : side.map { PageOutline(side: $0, isSplit: isSplit) }
        // Over an editor that came since.
        canvas.document.showPageOutline()
    }

    // MARK: - Selection and handoff

    /// A sheet, and the page of it that was clicked or stepped to.
    func select(_ sheet: String, side: PageSide? = nil) {
        guard !coordinator.isClosing, let index = workspace.index(of: sheet) else { return }
        let changed = sheet != workspace.requestedSheetID, page = workspace.requestedPage
        if changed {
            forgetQueued()
            previews.abandonLayoutPreviewBatch()
        }
        workspace.request(sheet)
        if let side { workspace.request(side: side) }
        coordinator.selected()
        if canvas.document.selection != index { canvas.document.selection = index }
        host.editorSelectionDidMove(changed: changed)
        showPageOutline()
        if !changed, workspace.requestedPage != page { host.editorSideDidChange() }
        advance()
        // Otherwise it is told when the sheet is open.
        if !changed, side != nil, holdsRequestedSheet, pending == nil { matchSelectedPage() }
    }

    func select(_ sheet: String, at point: CGPoint) {
        select(sheet, side: workspace.index(of: sheet).flatMap { workspace.shownSheets?.pages.side(of: $0, selected: point.x < 0.5 ? .left : .right) })
    }

    /// The selected sheet is to be in the editor, also if it could not be opened before.
    func selectAgain() {
        if let sheet = workspace.requestedSheetID { select(sheet) }
    }

    /// Takes the next step towards the selected sheet: finish the live one, or open this one. Does
    /// nothing while a command is in flight; its reply calls this again.
    func advance() {
        // Before the first preview there is no place to open a sheet in; that preview calls this again.
        if workspace.requestedSheetID != nil, canvas.document.sheets.isEmpty { return }
        switch coordinator.advance(to: workspace.requestedSheetID) {
        case .open(let sheet): open(sheet)
        case .finish(let sheet): finishPage(sheet)
        case nil: break
        }
    }

    func openFailed(_ sheet: String, _ message: String) {
        coordinator.openFailed(sheet)
        host.reportStatus(message)
    }

    private func open(_ sheet: String) {
        guard let index = previews.place(of: sheet), canvas.document.sheetFrames.indices.contains(index) else { return openFailed(sheet, "Cannot prepare the embedded editor.") }
        swappedLiveSheet = nil
        if page?.hasEnded == true { dropEditor() }
        let rect = expectedEditorFrame(for: index)
        if let container = editorContainer, let browser {
            prepareEditor(browser, container: container, rect: rect)
        } else {
            let next = makeLivePage()
            guard let view = engine.makeEditorView(frame: NSRect(origin: .zero, size: rect.size), url: EditorPage.url(at: engine.origins),
                                                   renderURL: engine.origins.render + "/",
                                                   sites: editing.sites.reachable, channel: next.channel, server: editing.pages.editor) else {
                forgetQueued()
                return openFailed(sheet, "Cannot create the embedded editor.")
            }
            let container = EditorContainerView(frame: rect)
            view.frame = container.bounds
            setEditorVisible(view, false)
            container.addSubview(view)
            browser = view
            next.view = engine.page(in: view)
            livePage = next
            editorContainer = container
            prepareEditor(view, container: container, rect: rect)
        }
        host.report(.preparing("Preparing spread \(index + 1)…"))
        sendOpen(sheet)
    }

    private func sendOpen(_ sheet: String) {
        let opened = { [weak self] in
            guard let self else { return }
            let live = { [weak self] in
                guard let self else { return false }
                return !self.coordinator.isClosing && self.active == sheet && self.holdsRequestedSheet
            }
            // The user may have selected another one meanwhile.
            self.advance()
            if live() {
                self.placeBrowser()
                self.matchSelectedPage()
                self.showPageOutline()
                // The canvas scrolls to the sheet's preview, and the editor takes its place once it is there.
                self.canvas.document.whenScrollEnds {
                    guard live() else { return }
                    // One that is only read is shown as its preview has it: the page would take edits.
                    guard !self.isReadOnly else {
                        self.host.reportStatus("This book is open for reading only.")
                        return self.host.editorSideDidChange()
                    }
                    if let browser = self.browser { self.setEditorVisible(browser, true) }
                    LaunchClock.note("live sheet")
                    self.startEditBar()
                    self.syncSelectionHint()
                    self.deliverClickIfReady()
                    // The sheet is live: its layout and parameter state read at the revision the book has now —
                    // after a save, a sidebar edit, an inspector edit or an undo reopened it here.
                    self.host.editorDidBecomeLive()
                }
            }
        }
        guard let page, let command = coordinator.beginCommand(.open, sheet: sheet) else { return }
        started = ProcessInfo.processInfo.systemUptime
        page.afterActions { [weak self] in
            guard self?.pending == command.id else { return }
            page.send(PageAsksOpenSheet(spread: sheet, page: self?.pageToOpen(of: sheet)?.rawValue), timeout: .seconds(60), mustGo: true) { [weak self] result in
                guard let self, let command = self.coordinator.acknowledgeReply(command.id) else { return }
                if case .failure = result, self.workspace.index(of: sheet) == nil {
                    self.coordinator.openOvertaken(command)
                    return self.advance()
                }
                if self.completed(command, result) != nil { opened() }
            }
        }
    }
    /// The page of it that was chosen, unless the user has gone on to another sheet since.
    private func pageToOpen(of sheet: String) -> PageSide? { workspace.requestedSheetID == sheet ? workspace.requestedSide : nil }

    /// The page of the editor is gone, and nothing can be read from it: the next sheet gets another one.
    func dropEditor() {
        stopEditBar()
        closePage()
        if let browser { engine.closeEditorView(browser) }
        editorContainer?.removeFromSuperview()
        (browser, editorContainer) = (nil, nil)
    }

    /// Where the app edits the book itself, only the page has something to finish: its edits then are in the book.
    private func finishPage(_ sheet: String) {
        guard let command = coordinator.beginCommand(.finish, sheet: sheet) else { return }
        started = ProcessInfo.processInfo.systemUptime
        let ended = { @MainActor @Sendable [weak self] (result: Result<PageFinished, PageFailure>) in
            guard let self, let command = self.coordinator.acknowledgeReply(command.id) else { return }
            var revision: String?
            switch result {
            case .success(let reply): revision = reply.revision
            // It keeps what it could not save. A page that is gone keeps nothing.
            case .failure(let failure) where failure.code == .failed || failure.code == .timeout:
                _ = self.completed(command, result)
                return
            case .failure: break
            }
            self.finished(command, revision: revision)
        }
        guard let livePage, livePage.channel.isConnected else { return ended(.success(PageFinished())) }
        livePage.finish(within: LivePage.patience.work, isWanted: { [weak self] in self?.pending == command.id }, ended: ended)
    }

    /// The reply of an open or a finish; nil when it failed, which the coordinator is told.
    private func completed<Reply>(_ command: DocumentCoordinator.Command, _ result: Result<Reply, PageFailure>) -> Reply? {
        fputs("\(command.action.rawValue) spread \(number(of: command.sheet)): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
        switch result {
        case .success(let reply): return reply
        case .failure(let failure):
            forgetQueued()
            if command.action == .finish, let live = activeIndex {
                // A rejected save leaves the editor live on that sheet, so the highlights the user sees must
                // go back to it, not stay on the sheet they asked for next.
                workspace.request(command.sheet)
                if canvas.document.selection != live { canvas.document.selection = live }
                host.editorSyncSidebar()
                host.editorRevealSelection(animated: true)
            }
            coordinator.fail(command)
            host.reportStatus(failure.message)
            return nil
        }
    }

    /// As the log counts the sheets; 0 for one that is gone.
    private func number(of sheet: String) -> Int { workspace.index(of: sheet).map { $0 + 1 } ?? 0 }

    /// Keeps a picture of the sheet that leaves the editor, if it looks different. One without all the pictures its template draws is
    /// shown for now, and the sheet stays owed a preview with them.
    private func finished(_ command: DocumentCoordinator.Command, revision: String?) {
        let sheet = command.sheet, preview = workspace.preview(of: sheet)
        guard !coordinator.isClosing, let index = previews.place(of: sheet), preview.isDirty || !canvas.document.sheets[index].isReadable, let livePage,
              coordinator.beginCapture() else {
            finishEnded(command)
            return
        }
        // Hold further commands until the capture is installed.
        let started = ProcessInfo.processInfo.systemUptime
        workspace.markDirty([sheet])
        captureTask = Task { @MainActor [weak self, weak host] in
            // One that was abandoned may end after the next has begun.
            defer { if !Task.isCancelled { self?.captureTask = nil } }
            guard let self, let host else { return }
            // The window stays until its capture has ended.
            defer { withExtendedLifetime(host) {} }
            var cancelled = false
            do {
                let places = self.livePlaces[sheet]
                let live = try await SheetCapture(of: livePage).take(sheet, revision)
                try Task.checkCancellation()
                guard !self.coordinator.isClosing else { cancelled = true; return }
                // A preview with its pictures that a pass installed meanwhile is better than a capture without them.
                if live.pictures != .drawing || self.workspace.preview(of: sheet).isDirty {
                    try await self.previews.install(live, places: places, of: sheet)
                }
                // Keep the capture for the next launch, under the new content revision. Strictly off the
                // handoff path: the summary POST, the resize and the disk write must never delay the next
                // sheet, so the handoff completes without waiting for them.
                // Not under a book that is older than the picture.
                if live.pictures == .drawn, !self.previews.hasChangesToDraw, let index = self.workspace.index(of: sheet) {
                    self.previews.storeInCache(live.png, places: places, index: index, previewURL: preview.url)
                }
            } catch {
                if !Task.isCancelled && !self.coordinator.isClosing {
                    fputs("Live preview of spread \(self.number(of: sheet)) failed: \(error.localizedDescription)\n", stderr)
                }
                cancelled = Task.isCancelled || self.coordinator.isClosing
            }
            fputs("preview spread \(self.number(of: sheet)): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
            guard !cancelled, !self.coordinator.isClosing else { return }
            if let index = self.previews.place(of: sheet), self.workspace.isDirty(at: index) { self.previews.drawOwedPictures(index) }
            self.finishEndedUI()
            self.coordinator.completeCapture()
            self.advance()
        }
    }

    private func hideEditor() {
        swappedLiveSheet = nil
        guard let browser else { return }
        setEditorVisible(browser, false)
        applyEditBar()
    }

    private func finishEndedUI() {
        stopEditBar()
        hideEditor()
        if !host.sidebarHasFocus { _ = bookWindow.makeFirstResponder(canvas) }
    }

    private func finishEnded(_ command: DocumentCoordinator.Command) {
        finishEndedUI()
        coordinator.finishSucceeded(command)
        advance()
    }

    /// Whether the live editor shows the selected sheet: it sits at 0.01 while it prepares one.
    var editorShowsSheet: Bool {
        guard let browser else { return false }
        return browser.alphaValue >= 0.5 && holdsRequestedSheet
    }

    /// The page, for something the panels ask of the sheet that is open in it. Nil while none is.
    func pageToCommand() -> PageChannel? {
        guard !coordinator.isClosing, let page, let browser, browser.alphaValue >= 0.5, pending == nil else { return nil }
        host.editorRevealSelection(animated: true)
        return page
    }

    /// `point`: in parts of the selected sheet.
    func clickWhenLive(at point: CGPoint) {
        queuedClick = workspace.requestedSheetID.map { ($0, point) }
        deliverClickIfReady()
    }
    private func deliverClickIfReady() {
        guard let (sheet, point) = queuedClick, pending == nil, holdsRequestedSheet,
              let browser, browser.alphaValue == 1 else { return }
        queuedClick = nil
        // It was meant for a sheet that is gone, and this one has come in its place.
        guard sheet == active else { return }
        engine.click(browser, at: CGPoint(x: point.x * browser.bounds.width, y: point.y * browser.bounds.height))
    }

    /// The sheet that a click waits for does not become live, or another one is wanted.
    private func forgetQueued() { queuedClick = nil }

    // MARK: - The page

    /// The page of a new editor view.
    private func makeLivePage() -> LivePage {
        let next = LivePage(drafts: editing.drafts, host: self)
        editing.connect(next.channel, for: host.observation)
        #if !IMAGEFLOW_RELEASE
        // What the checks of the channel ask and say.
        next.channel.answer(AppAsksPing.self) { ping in
            if let wait = ping.waitMs { try await Task.sleep(for: .milliseconds(wait)) }
            return PagePong(text: ping.length.map { String(repeating: "x", count: $0) } ?? ping.text)
        }
        next.channel.observe(PageEventNote.self) { [weak self] note in self?.pageNote = note.text }
        #endif
        return next
    }

    /// The editor goes away with its page: what the page was asked and has not answered fails.
    func closePage() {
        livePage?.close()
        livePage = nil
        pageMenu.close()
        host.editorWorkStateDidChange()
    }

    // MARK: - Edit bar

    /// Runs one of the open crop or text editor's edit-bar actions in the page.
    func performEditBarAction(_ command: EditBarCommand) {
        guard pageToCommand() != nil else { return }
        // What it changed comes back as the bar's next state.
        livePage?.perform(command)
    }

    private func startEditBar() {
        editBarFollows = true
        editBarVersion = -1
        applyEditBar()
    }

    private func stopEditBar() {
        editBarFollows = false
        hideEditBar()
        statusBar.setSelectionHint(false)
    }

    func hideEditBar() {
        editBarVersion = -1
        if editBarState != .none {
            editBarState = .none
            editBarAppliedAt = Date()
            applyToEditBar(.none)
        }
        reportEditing(false)
        showEditedBox()
    }

    /// Outlines what the open editor of the live sheet edits.
    func showEditedBox() {
        let pageEdited = livePage?.edited, sheet = pageEdited?.spread == active ? activeIndex : nil
        guard editBarFollows, let browser, browser.alphaValue >= 0.5, let sheet, let place = pageEdited?.place else { return canvas.document.edited = nil }
        canvas.document.edited = .init(sheet: sheet, box: CGRect(x: place.x, y: place.y, width: place.width, height: place.height))
    }

    /// The page gets the keys back from a field of the bar that goes, and from the bar once it has the answer it asked for.
    private func applyToEditBar(_ state: EditBarState) {
        let hadKeys = (bookWindow.firstResponder as? NSView)?.isDescendant(of: editBar) == true, asked = editBar.settings.snapshot.asksToDiscard
        editBar.settings.recovered = livePage?.recovered
        editBar.apply(state)
        if state.asksToDiscard, !asked { _ = bookWindow.makeFirstResponder(editBar) }
        if hadKeys, state.kind == .none || asked && !state.asksToDiscard, let browser { engine.focus(browser) }
    }

    /// Tells what draws the book whether the user is editing in the page (an open editor, typing, a drag): it holds back the
    /// reloads that arriving previews cause meanwhile, and makes one when the editing ends (`editing`).
    private func reportEditing(_ active: Bool) {
        guard active != isEditingInPage else { return }
        isEditingInPage = active
        editing.pictures?.setEditing(active, in: host)
    }

    /// The status line's editing hint shows only while the editor is live and nothing in it is selected.
    private func syncSelectionHint() {
        let live = (browser?.alphaValue ?? 0) >= 0.5 && active != nil
        statusBar.setSelectionHint(live && editBarState.kind == .none)
    }

    /// Brings the bar to what the page last said, as far as the bar shows the page at all: called when the page says
    /// something new and whenever the answer to that changes (the editor appears, goes, or the window closes).
    func applyEditBar() {
        guard editBarFollows else { return }
        guard let browser, browser.alphaValue >= 0.5, !coordinator.isClosing else { return hideEditBar() }
        reportEditing(pageEditing != nil)
        showEditedBox()
        guard let next = livePage?.bar, next.version > editBarVersion else { return }
        editBarVersion = next.version
        editBarState = next
        editBarAppliedAt = Date()
        editBar.availableWidth = canvas.frame.width - 24
        applyToEditBar(next)
        syncSelectionHint()
    }

    // MARK: - Wheel and pinch over the editor

    func startEventMonitors() {
        // Scrolling and Ctrl+scroll zoom over the editor go straight to the canvas, except Ctrl+scroll
        // over an open CropEditor's photo box, which zooms the photo inside its frame via the edit bar bridge.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.bookWindow, let browser = self.browser else { return event }
            if self.engine.handlesWheel(browser, event) { return nil }
            guard self.isOverEditor(event.locationInWindow) else { return event }
            if event.modifierFlags.contains(.control), let point = self.cropPhotoPoint(for: event.locationInWindow) {
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.08
                let delta = min(max(event.scrollingDeltaY * scale, -0.35), 0.35)
                if abs(delta) > 0.0001 {
                    self.zoomActiveCropPhoto(factor: exp(delta), at: point)
                }
                return nil
            }
            self.canvas.scrollWheel(with: event)
            return nil
        }
        // Trackpad pinching over the editor zooms the canvas, except over an open CropEditor's photo box.
        pinchMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            guard let self, event.window === self.bookWindow, let browser = self.browser else { return event }
            if event.phase.contains(.began) || event.phase.isEmpty { self.engine.dismissPopup(browser) }
            if let point = self.cropPhotoPoint(for: event.locationInWindow) {
                let factor = max(0.05, 1 + event.magnification)
                if abs(event.magnification) > 0.0001 {
                    self.zoomActiveCropPhoto(factor: factor, at: point)
                }
                return nil
            }
            let overEditor = self.isOverEditor(event.locationInWindow)
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                self.pinchInEditor = overEditor
            }
            let intercept = self.pinchInEditor || (event.phase.isEmpty && overEditor)
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                self.pinchInEditor = false
            }
            guard intercept else { return event }
            self.canvas.magnify(with: event)
            return nil
        }
    }

    /// Whether a place in the window shows the live sheet. The browser's view is as large as the sheet: it goes on behind the asset
    /// panel, the sidebar and the Inspector, where a scroll is theirs.
    private func isOverEditor(_ windowPoint: NSPoint) -> Bool {
        guard let browser, browser.bounds.contains(browser.convert(windowPoint, from: nil)),
              canvas.bounds.contains(canvas.convert(windowPoint, from: nil)) else { return false }
        return !assetStripEdge.frame.contains(canvasColumn.convert(windowPoint, from: nil))
    }

    /// The editor viewport's CSS point under a screen point, when the pointer is over the live editor: the
    /// browser must be at least half-opaque (it sits at 0.01 while it prepares a sheet) and the point inside
    /// it. CSS y grows from the top, so an unflipped view's AppKit y, measured from the bottom, flips.
    private func pointInEditor(_ inWindow: NSPoint) -> NSPoint? {
        guard let browser, browser.alphaValue >= 0.5 else { return nil }
        let inView = browser.convert(inWindow, from: nil)
        guard browser.bounds.contains(inView) else { return nil }
        return NSPoint(x: inView.x, y: browser.isFlipped ? inView.y : browser.bounds.height - inView.y)
    }

    /// True when the Crop editor is open and `windowPoint` lies over the photo box being cropped.
    private func cropPhotoPoint(for windowPoint: NSPoint) -> CGPoint? {
        guard editBarState.kind == .crop, let browser, browser.alphaValue >= 0.5, isOverEditor(windowPoint) else { return nil }
        let local = browser.convert(windowPoint, from: nil)
        let y = browser.isFlipped ? local.y : browser.bounds.height - local.y
        let point = CGPoint(x: local.x, y: y)
        guard let frame = editBarState.frame else { return point }
        let rect = CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height).insetBy(dx: -4, dy: -4)
        return rect.contains(point) ? point : nil
    }

    private func zoomActiveCropPhoto(factor: CGFloat, at point: CGPoint) {
        performEditBarAction(.zoomStep(factor: Double(factor), x: Double(point.x), y: Double(point.y)))
    }

    /// Takes down the monitors of the wheel, the pinch and what is carried out of a box.
    private func removeEventMonitors() {
        for monitor in [wheelMonitor, pinchMonitor, carryMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        wheelMonitor = nil
        carryMonitor = nil
        pinchMonitor = nil
    }

    // MARK: - Out of a box

    /// The page drags a photo or text out of its box itself while the drag stays on its sheet. Where it leaves the sheet, or comes to the edge that the canvas
    /// scrolls at, the drag becomes one of the system, which goes to any sheet.
    func carrying(_ report: PageCarrying?) {
        guard let report, let kind = report.kind, let source = report.source, let spread = report.spread, let box = report.box else { return carried = nil }
        carried = DraggedContent(isPhoto: kind == "photo", source: source, spread: spread, page: report.page, box: box)
        guard carryMonitor == nil else { return }
        carryMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let self, let content = self.carried, event.window === self.bookWindow, self.acceptsEdits,
                  self.pointInEditor(event.locationInWindow) == nil || self.canvas.dropEdge(at: event.locationInWindow) != 0 else { return event }
            self.carryOut(content, event)
            return nil
        }
    }

    private func carryOut(_ content: DraggedContent, _ event: NSEvent) {
        carried = nil
        host.beginCarriedDrag()
        let item = NSDraggingItem(pasteboardWriter: content.pasteboardItem), at = canvas.convert(event.locationInWindow, from: nil), image = carriedImage(content)
        item.setDraggingFrame(NSRect(x: at.x - image.size.width / 2, y: at.y - image.size.height / 2, width: image.size.width, height: image.size.height), contents: image)
        canvas.beginDraggingSession(with: [item], event: event, source: canvas).animatesToStartingPositionsOnCancelOrFail = true
        endDragOfPage()
    }

    /// Let go far from its sheet, the page ends its own drag and changes nothing.
    func endDragOfPage() {
        if let browser { engine.endDrag(browser) }
    }

    private func carriedImage(_ content: DraggedContent) -> NSImage {
        let path = content.isPhoto ? host.thumbnailPath(forPhoto: content.source) : nil
        guard let path, let image = AssetThumbnailCache.shared.cachedImage(for: path).map({ NSImage(cgImage: $0, size: .zero) }) ?? NSImage(contentsOfFile: path),
              image.size.width > 0, image.size.height > 0 else {
            return NSImage(systemSymbolName: content.isPhoto ? "photo" : "doc.text", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .regular)) ?? NSImage(size: NSSize(width: 40, height: 40))
        }
        let scale = 140 / max(image.size.width, image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return image
    }

}

/// Pass clicks through to the native preview while the editor prepares its next spread.
final class EditorContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let editor = subviews.first, editor.alphaValue >= 0.5 else { return nil }
        return super.hitTest(point)
    }
    override func accessibilityParent() -> Any? { (superview as? SheetDocumentView)?.accessibilitySheet(under: self) ?? super.accessibilityParent() }
}
