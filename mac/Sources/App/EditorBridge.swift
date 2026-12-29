import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import UniformTypeIdentifiers

/// The embedded editor of a book window: its page and the channel to it, and the one sheet that is live in it.
///
/// Selecting another sheet finishes the live one (the canvas keeps a capture of it), then opens the next. `DocumentCoordinator` owns the transition
/// rules; every command to the page waits for the previous reply, so selection changes coalesce: only the latest request opens. What the page tells
/// of or asks for is answered here, and what the window has to do with it is asked of the window.
@MainActor
final class EditorBridge {
    private unowned let book: BookWindowController

    var coordinator = DocumentCoordinator() { didSet { book.chromeChanged(); book.previews.windowChanged() } }

    /// The embedded editor, created on the first open and moved from sheet to sheet.
    private(set) var browser: NSView?
    /// Hosts the editor over the selected sheet. While the editor is nearly transparent the container reports
    /// no hit-test target, so clicks, scrolls and gestures fall through to the sheet preview beneath.
    private(set) var editorContainer: EditorContainerView?
    /// Over the editor while it has yet to draw a swap of the sheet's pages (BookWindowController+Swap.swift).
    var swappedLiveSheet: SwappedSheetView? { didSet { if oldValue !== swappedLiveSheet { oldValue?.removeFromSuperview() } } }
    private let presentation = EditorPresentation()

    /// The way to the editor page and back, one for each editor view. The page tells what the edit bar shows and whether
    /// the user is in the middle of something; it is asked only to act (README, "The channel between the page and the app").
    private(set) var page: PageChannel?
    let pageMenu = PageMenu()
    private var editBarActions: EditBarActions?
    /// The last the connected page said of each.
    private var pageBar: EditBarState?
    private(set) var pageEditing: PageEditing? { didSet { book.sync?.lookAtWork() } }
    /// Text is being typed in the page: ⌘Z is about that.
    private(set) var pageTyping = false { didSet { book.sync?.lookAtWork() } }
    /// The page has edits the app has not answered, or has not even been asked for.
    private(set) var pageHasEdits = false { didSet { book.sync?.lookAtWork() } }
    /// Where on its sheet the box, element or text is that the page's open editor edits.
    private var pageEdited: PageEdited?
    var pageHasEditor: Bool { pageEditing != nil || editBarState.kind != .none }

    /// The bar follows the page: the editor is live on a sheet.
    private var editBarFollows = false
    private var editBarVersion = -1
    /// When the bar last changed, and the last note a check had the page send back.
    private(set) var editBarAppliedAt = Date.distantPast
    private(set) var pageNote = ""
    /// Whether the user is editing in the page, as `reportEditing` last said.
    private(set) var isEditingInPage = false
    private(set) var editBarState: EditBarState = .none { didSet { book.previews.windowChanged() } }

    /// Where a drop can land on the sheets that the page showed last, by spread (`BookWindowController+Drops.swift`).
    private(set) var livePlaces: [String: SheetPlaces] = [:]
    /// What the user is dragging out of a box of the live page, until the drag leaves the sheet.
    private(set) var carried: DraggedContent?
    /// The page of the selected sheet that the user chose, or that the editor page says is selected.
    private(set) var selectedSide: PageSide?
    /// What the editor page last said of it.
    private(set) var reportedSelection: PageSelected?
    /// For the checks: the files the page last asked for.
    var filesAsked: AppAsksChooseFiles?

    private var started = 0.0
    private var captureTask: Task<Void, Never>?
    /// A click on the selected sheet's preview, replayed into the editor once it shows that sheet.
    private var queuedClick: CGPoint?
    private var wheelMonitor: Any?
    private var pinchMonitor: Any?
    private var carryMonitor: Any?
    /// Whether the trackpad pinch in progress began over the editor, latched for the whole gesture
    /// (AppKit latches a gesture to the view under the cursor where the gesture began; see `show(menu:)`).
    private var pinchInEditor = false

    init(book: BookWindowController) { self.book = book }

    private var engine: EditorEngine { book.engine }
    private var editing: BookEditing { book.editing }
    private var bookWindow: BookDocumentWindow { book.bookWindow }
    private var canvas: CanvasScrollView { book.canvas }
    private var editBar: EditBarView { book.editBar }
    /// Nil while the window is being made.
    private var sidebar: SidebarController! { book.sidebar }
    private var inspector: InspectorController! { book.inspector }

    /// The sheet the editor shows, from its open request until it finishes.
    var active: Int? { coordinator.active }
    /// The serial number of the command awaiting its reply (or the capture blocking further commands).
    var pending: Int? { coordinator.blockingID }
    /// The sheet the user selected last.
    var requested: Int {
        get { coordinator.requested }
        set { coordinator.setRequested(newValue) }
    }

    /// The window goes: nothing is captured any more, and the events are left alone.
    func end() {
        captureTask?.cancel()
        removeEventMonitors()
    }
    func closeEditor() {
        if let browser { engine.closeEditorView(browser) }
        browser = nil
    }
    /// The sheets are others: neither a capture nor a click of before is for them.
    func forgetSheets() {
        forgetQueued()
        captureTask?.cancel()
    }

    // MARK: - The selected page

    /// The page that the panels are about, on a sheet whose pages have a layout each.
    var selectedPage: PageSide? { selectedSpread.flatMap { book.shownSheets?.split.contains($0) == true ? book.shownSheets?.pages.side(of: requested, selected: selectedSide) ?? .left : nil } }
    var selectedSpread: String? { sidebar.state.flatMap { $0.ids.indices.contains(requested) ? $0.ids[requested] : nil } }

    private func take(_ selection: PageSelected) {
        reportedSelection = selection
        // While the page opens another sheet it speaks of the one before.
        guard selection.spread == selectedSpread, active == requested, pending == nil else { return }
        setSide(selection.page.flatMap(PageSide.init))
    }

    /// The page has opened the sheet: it shows the page that was chosen meanwhile, or the app takes the one it shows.
    func matchSelectedPage() {
        guard let spread = selectedSpread else { return }
        if let side = selectedSide {
            if reportedSelection != PageSelected(spread: spread, page: side.rawValue) { page?.send(PageAsksSelectPage(spread: spread, page: side.rawValue)) { _ in } }
        } else if let reportedSelection, reportedSelection.spread == spread { setSide(reportedSelection.page.flatMap(PageSide.init)) }
    }

    /// The page of the selected sheet that the panels and Place on Current Spread are about, as a click on it chooses it.
    func choosePage(_ side: PageSide) {
        setSide(side)
        matchSelectedPage()
    }

    private func setSide(_ side: PageSide?) {
        let before = selectedPage
        selectedSide = side
        showPageOutline()
        guard selectedPage != before else { return }
        book.refreshLayouts()
        book.refreshInspector()
    }

    func showPageOutline() {
        guard let spread = selectedSpread, let sheets = book.shownSheets else { return canvas.document.pageOutline = nil }
        let isSplit = sheets.split.contains(spread), side = sheets.pages.side(of: requested, selected: selectedSide) ?? (isSplit ? .left : nil)
        let isWhole = sheets.pages.halves.indices.contains(requested) && sheets.pages.halves[requested].count < 2
        canvas.document.pageOutline = isWhole ? nil : side.map { PageOutline(side: $0, isSplit: isSplit) }
        // Over an editor that came since.
        canvas.document.showPageOutline()
    }

    // MARK: - Selection and handoff

    func select(_ index: Int) {
        if index != coordinator.requested {
            forgetQueued()
            book.previews.abandonLayoutPreviewBatch()
            book.tileClock = TileClock(sheet: index)
            selectedSide = nil
        }
        let previous = coordinator.requested
        let effects = coordinator.select(index, canOpen: !coordinator.hasSheets || !canvas.document.sheets.isEmpty)
        if coordinator.requested == index {
            if canvas.document.selection != index { canvas.document.selection = index }
            book.selectionMoved()
            sidebar.sync()
            showPageOutline()
        }
        perform(effects)
        // The inspector follows the selection: its state queries are reads, so they never block the handoff.
        if coordinator.requested != previous {
            book.refreshLayouts()
            book.refreshInspector()
        }
    }

    /// A sheet, and the page of it that was clicked or stepped to.
    func select(_ index: Int, side: PageSide?) {
        let before = requested
        select(index)
        guard requested == index, let side else { return }
        setSide(side)
        // Otherwise it is told when the sheet is open.
        if before == index, active == index, pending == nil { matchSelectedPage() }
    }

    func select(_ index: Int, at point: CGPoint) {
        select(index, side: book.shownSheets?.pages.side(of: index, selected: point.x < 0.5 ? .left : .right))
    }

    /// Takes the next step towards the requested state: finish the live sheet, or open the requested sheet. Does
    /// nothing while a command is in flight; its reply calls this again.
    func advance() {
        // Before the first preview there is no place to open a sheet in; that preview calls this again.
        if coordinator.hasSheets, canvas.document.sheets.isEmpty { return }
        perform(coordinator.advance())
    }

    private func open(_ index: Int) {
        guard canvas.document.sheetFrames.indices.contains(index) else {
            perform(coordinator.openFailed(index, message: "Cannot prepare the embedded editor."))
            return
        }
        swappedLiveSheet = nil
        if page?.hasEnded == true { dropEditor() }
        let rect = book.expectedEditorFrame(for: index)
        if let container = editorContainer, let browser {
            book.prepareEditor(browser, container: container, rect: rect)
        } else {
            var parts = URLComponents(string: EditorPage.url)!
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "sheet", value: String(index))]
            let channel = makePageChannel()
            guard let view = engine.makeEditorView(frame: NSRect(origin: .zero, size: rect.size), url: parts.url!.absoluteString,
                                                   renderURL: BookPageServer.origin + "/",
                                                   sites: editing.sites.reachable, channel: channel, server: editing.pages.editor) else {
                forgetQueued()
                perform(coordinator.openFailed(index, message: "Cannot create the embedded editor."))
                return
            }
            let container = EditorContainerView(frame: rect)
            view.frame = container.bounds
            book.setEditorVisible(view, false)
            container.addSubview(view)
            browser = view
            page = channel
            editorContainer = container
            book.prepareEditor(view, container: container, rect: rect)
        }
        book.report("Preparing spread \(index + 1)…")
        sendOpen(index)
    }

    private func sendOpen(_ index: Int) {
        let opened = { [weak self] (succeeded: Bool, command: DocumentCoordinator.Command) in
            guard let self, succeeded else { return }
            let effects = self.coordinator.openSucceeded(command)
            self.perform(effects)
            let live = { [weak self] in
                guard let self else { return false }
                return !self.coordinator.isClosing
                    && self.coordinator.active == command.sheet && self.coordinator.requested == command.sheet
            }
            if effects.isEmpty, live() {
                self.book.placeBrowser()
                self.matchSelectedPage()
                self.showPageOutline()
                // A new editor page holds the app's backups before it is shown, or a click replayed into it opens a
                // field that does not offer them.
                self.book.whenDraftsSeeded { [weak self] in
                    // The canvas scrolls to the sheet's preview, and the editor takes its place once it is there.
                    self?.canvas.document.whenScrollEnds {
                        guard let self, live() else { return }
                        // One that is only read is shown as its preview has it: the page would take edits.
                        guard !self.book.isReadOnly else {
                            self.book.report("This book is open for reading only.")
                            return self.book.refreshInspector()
                        }
                        if let browser = self.browser { self.book.setEditorVisible(browser, true) }
                        LaunchClock.note("live sheet")
                        self.startEditBar()
                        self.syncSelectionHint()
                        self.deliverClickIfReady()
                        // The sheet is live: its layout and parameter state read at the revision the book has now —
                        // after a save, a sidebar edit, an inspector edit or an undo reopened it here.
                        self.book.refreshLayouts()
                        self.book.refreshInspector()
                    }
                }
            }
        }
        guard let ids = sidebar.state?.ids, ids.indices.contains(index), let page, let command = coordinator.beginCommand(.open, sheet: index) else { return }
        started = ProcessInfo.processInfo.systemUptime
        page.afterActions { [weak self] in
            guard self?.pending == command.id else { return }
            page.send(PageAsksOpenSheet(spread: ids[index], page: self?.selectedSide?.rawValue), timeout: .seconds(60), mustGo: true) { [weak self] result in
                guard let self, let command = self.coordinator.acknowledgeReply(command.id) else { return }
                if case .failure = result, self.sidebar.state?.ids.contains(ids[index]) != true {
                    return self.perform(self.coordinator.openOvertaken(command))
                }
                opened(self.completed(command, result) != nil, command)
            }
        }
    }

    /// The page of the editor is gone, and nothing can be read from it: the next sheet gets another one.
    private func dropEditor() {
        stopEditBar()
        closePageChannel()
        if let browser { engine.closeEditorView(browser) }
        editorContainer?.removeFromSuperview()
        (browser, editorContainer, book.draftsSeeded) = (nil, nil, nil)
    }

    /// Where the app edits the book itself, only the page has something to finish: its edits then are in the book.
    private func finishPage(_ index: Int) {
        guard let command = coordinator.beginCommand(.finish, sheet: index) else { return }
        started = ProcessInfo.processInfo.systemUptime
        let ended = { [weak self] (result: Result<PageFinished, PageFailure>) in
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
            self.book.mirrorDrafts()
            self.finished(command.sheet, revision: revision, command: command)
        }
        guard let page, page.isConnected else { return ended(.success(PageFinished())) }
        page.afterActions { [weak self] in
            guard self?.pending == command.id else { return }
            page.send(PageAsksFinishEditing(), timeout: .seconds(30), mustGo: true, then: ended)
        }
    }

    /// The reply of an open or a finish; nil when it failed, which the coordinator is told.
    private func completed<Reply>(_ command: DocumentCoordinator.Command, _ result: Result<Reply, PageFailure>) -> Reply? {
        fputs("\(command.action.rawValue) spread \(command.sheet + 1): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
        switch result {
        case .success(let reply): return reply
        case .failure(let failure):
            forgetQueued()
            if command.action == .finish, let live = coordinator.active {
                // A rejected save leaves the editor live on that sheet, so the highlights the user sees must
                // go back to it, not stay on the sheet they asked for next.
                requested = live
                if canvas.document.selection != live { canvas.document.selection = live }
                sidebar.sync()
                book.revealSelection()
            }
            perform(coordinator.fail(command, message: failure.message))
            return nil
        }
    }

    private func perform(_ effects: [DocumentCoordinator.Effect]) {
        for effect in effects {
            switch effect {
            case .report(let message):
                book.report(message)
            case .openSheet(let index):
                open(index)
            case .finishSheet(let index):
                finishPage(index)
            }
        }
    }

    private func finished(_ index: Int, revision: String?, command: DocumentCoordinator.Command) {
        guard let ids = sidebar.state?.ids, ids.indices.contains(index), book.previewURLs.indices.contains(index), canvas.document.sheets.indices.contains(index) else { return finishEnded(command) }
        capture(index, edited: sidebar.dirtyIDs.contains(ids[index]), revision: revision, spread: ids[index], preview: book.previewURLs[index], command: command)
    }

    /// Keeps a picture of the sheet that leaves the editor, if it looks different. One without all the pictures its template draws is
    /// shown for now, and the sheet stays owed a preview with them.
    private func capture(_ index: Int, edited: Bool, revision: String?, spread: String?, preview: String, command: DocumentCoordinator.Command) {
        guard !coordinator.isClosing, edited || !canvas.document.sheets[index].isReadable, let browser,
              coordinator.beginCapture() else {
            finishEnded(command)
            return
        }
        // Hold further commands until the capture is installed.
        let started = ProcessInfo.processInfo.systemUptime
        sidebar.previewOwed(index)
        captureTask = Task { @MainActor [weak self, weak book] in
            defer { self?.captureTask = nil }
            guard let self, let book else { return }
            // The capture asks the window for something at every step.
            defer { withExtendedLifetime(book) {} }
            var cancelled = false
            do {
                let places = spread.flatMap { self.livePlaces[$0] }
                let live = try await LiveSheetSnapshot.capture(browser, engine: self.engine, revision: revision, spread: spread)
                try Task.checkCancellation()
                guard !self.coordinator.isClosing else { cancelled = true; return }
                // A preview with its pictures that a pass installed meanwhile is better than a capture without them.
                if live.pictures != .drawing || self.sidebar.isPreviewOwed(index) {
                    try await book.previews.install(live, places: places, at: index)
                }
                // Keep the capture for the next launch, under the new content revision. Strictly off the
                // handoff path: the summary POST, the resize and the disk write must never delay the next
                // sheet, so the handoff completes without waiting for them.
                // Not under a book that is older than the picture.
                if live.pictures == .drawn, book.changesToShow.isEmpty { book.previews.storeInCache(live.png, places: places, index: index, previewURL: preview) }
            } catch {
                if !Task.isCancelled && !self.coordinator.isClosing {
                    fputs("Live preview of spread \(index + 1) failed: \(error.localizedDescription)\n", stderr)
                }
                cancelled = Task.isCancelled || self.coordinator.isClosing
            }
            fputs("preview spread \(index + 1): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
            guard !cancelled, !self.coordinator.isClosing else { return }
            if self.sidebar.isPreviewOwed(index) { book.previews.drawOwedPictures(index) }
            self.finishEndedUI()
            self.perform(self.coordinator.completeCapture())
        }
    }

    private func hideEditor() {
        swappedLiveSheet = nil
        guard let browser else { return }
        book.setEditorVisible(browser, false)
        applyEditBar()
    }

    private func finishEndedUI() {
        stopEditBar()
        hideEditor()
        if !sidebar.hasFocus { bookWindow.makeFirstResponder(canvas) }
    }

    private func finishEnded(_ command: DocumentCoordinator.Command) {
        finishEndedUI()
        perform(coordinator.finishSucceeded(command))
    }

    /// Whether the live editor shows the selected sheet: it sits at 0.01 while it prepares one.
    var editorShowsSheet: Bool {
        guard let browser else { return false }
        return browser.alphaValue >= 0.5 && active == requested
    }

    /// The page, for something the panels ask of the sheet that is open in it. Nil while none is.
    func pageToCommand() -> PageChannel? {
        guard !coordinator.isClosing, let page, let browser, browser.alphaValue >= 0.5, pending == nil else { return nil }
        book.revealSelection()
        return page
    }

    /// `point`: in parts of the selected sheet.
    func clickWhenLive(at point: CGPoint) {
        queuedClick = point
        deliverClickIfReady()
    }
    private func deliverClickIfReady() {
        guard let point = queuedClick, pending == nil, active == requested,
              let browser, browser.alphaValue == 1 else { return }
        queuedClick = nil
        engine.click(browser, at: CGPoint(x: point.x * browser.bounds.width, y: point.y * browser.bounds.height))
    }

    /// The sheet that a click waits for does not become live, or another one is wanted.
    private func forgetQueued() { queuedClick = nil }

    // MARK: - The channel to the page

    /// The channel of a new editor view, and what is done with what its page says.
    private func makePageChannel() -> PageChannel {
        let next = PageChannel()
        editBarActions = EditBarActions(page: next)
        next.observe(PageEventEditBar.self) { [weak self] report in
            self?.pageBar = EditBarState(report)
            self?.applyEditBar()
        }
        next.observe(PageEventEditing.self) { [weak self] editing in
            self?.pageEditing = editing.active ? editing : nil
            self?.applyEditBar()
        }
        next.observe(PageEventEdited.self) { [weak self] edited in
            self?.pageEdited = edited.place == nil ? nil : edited
            self?.showEditedBox()
        }
        next.observe(PageEventPending.self) { [weak self] pending in self?.pageHasEdits = pending.active }
        next.observe(PageEventPlaces.self) { [weak self] in self?.livePlaces[$0.spread] = $0 }
        next.observe(PageEventCarrying.self) { [weak self] in self?.carrying($0) }
        next.observe(PageEventTyping.self) { [weak self] typing in self?.pageTyping = typing.active }
        // Unlike a key that is held back, what is typed is meant for the open text: the sheet is there at once, and nothing of it is lost.
        next.onInput = { [weak self] in if self?.pageTyping == true { self?.book.revealSelection(animated: false) } }
        self.editing.connect(next)
        connectPage(next)
        next.answer(AppAsksShowMenu.self) { [weak self] ask in
            guard let self else { return PageMenuChoice() }
            // The window stays for as long as the menu is open.
            let book = self.book
            defer { withExtendedLifetime(book) {} }
            let chosen = await self.pageMenu.show(book.check.added(to: ask))
            return PageMenuChoice(id: book.check.takes(chosen) ? nil : chosen)
        }
        next.answer(AppAsksCanvasInfo.self) { [weak self] ask in
            self?.book.canvasShows.take(ask)
            return PageActionResult(ok: self != nil)
        }
        next.answer(AppAsksStartPresentation.self) { [weak self] in PageActionResult(ok: self?.book.present(from: $0.spread) ?? false) }
        next.answer(AppAsksSpreadCommand.self) { [weak self] ask in PageActionResult(ok: self?.perform(ask) ?? false) }
        next.answer(AppAsksChooseLayout.self) { [weak self] ask in
            guard let self, self.book.acceptsEdits, self.sidebar.state?.ids.contains(ask.spread) == true else { return PageActionResult(ok: false) }
            // The choices are read anew: the edit is of the book they are of.
            self.book.switchLayout(of: ask.spread, page: ask.page, to: ask.layout, shown: nil, ifStale: .applyBeside)
            return PageActionResult(ok: true)
        }
        next.onChange = { [weak self, weak next] connected in
            guard let self, let next, self.page === next, !connected else { return }
            // The page is gone with whatever was open in it, and the next one counts its states from the start.
            self.pageBar = nil
            self.pageEditing = nil
            self.pageEdited = nil
            self.pageTyping = false
            self.pageHasEdits = false
            self.hideEditBar()
        }
        if BookJobs.automated {
            next.answer(AppAsksPing.self) { ping in
                if let wait = ping.waitMs { try await Task.sleep(for: .milliseconds(wait)) }
                return PagePong(text: ping.length.map { String(repeating: "x", count: $0) } ?? ping.text)
            }
            next.observe(PageEventNote.self) { [weak self] note in self?.pageNote = note.text }
        }
        return next
    }

    private func connectPage(_ page: PageChannel) {
        page.observe(PageEventSelection.self) { [weak self] in self?.take($0) }
        page.answer(AppAsksArrowKey.self) { [weak self] in PageActionResult(ok: self?.book.step($0.key) ?? false) }
        page.answer(AppAsksShowNotice.self) { [weak self] in
            self?.book.show(notice: $0.text, isError: $0.isError)
            return PageActionResult(ok: true)
        }
        page.answer(AppAsksSourceAction.self) { [weak self] in PageSourceAnswer(error: self?.perform($0) ?? nil) }
        page.answer(AppAsksChooseFiles.self) { [weak self] in PageActionResult(ok: self?.chooseFiles($0) ?? false) }
    }

    /// A command of the page's menu for a spread, as the sidebar carries it out.
    private func perform(_ ask: AppAsksSpreadCommand) -> Bool {
        guard book.acceptsEdits, let ids = sidebar.state?.ids, let sheet = ids.firstIndex(of: ask.spread) else { return false }
        switch ask.command {
        case "add-spread": sidebar.perform("add", sheet: sheet)
        case "duplicate-spread": sidebar.perform("duplicate", sheet: sheet)
        case "delete-spread": sidebar.perform("delete", sheet: sheet)
        case "move-spread-start": sidebar.perform("start", sheet: sheet)
        case "move-spread-end": sidebar.perform("end", sheet: sheet)
        case "swap-pages": sidebar.perform("swap", sheet: sheet)
        case "move-spread-up" where sheet > 0: sidebar.perform("move", sheet: sheet, target: sheet - 1)
        case "move-spread-down" where sheet + 1 < ids.count: sidebar.perform("move", sheet: sheet, target: sheet + 1)
        default: return false
        }
        return true
    }

    /// The editor goes away with its page: what the page was asked and has not answered fails.
    func closePageChannel() {
        page?.close()
        page = nil
        pageMenu.close()
        editBarActions = nil
        pageBar = nil
        pageEditing = nil
        pageEdited = nil
        pageTyping = false
        pageHasEdits = false
    }

    // MARK: - Edit bar

    /// Runs one of the open crop or text editor's edit-bar actions (`zoom`, `reset`, `turn`, `remove`, `caption`,
    /// `format`, `done`, `discard`) in the page. The selected-photo inspector's Caption button uses the same
    /// path to raise the page's on-canvas caption editor.
    func performEditBarAction(_ name: String, _ payload: [String: ParameterValue]?) {
        guard pageToCommand() != nil else { return }
        // What it changed comes back as the bar's next state.
        editBarActions?.perform(name, payload)
    }

    private func startEditBar() {
        editBarFollows = true
        editBarVersion = -1
        applyEditBar()
    }

    private func stopEditBar() {
        editBarFollows = false
        hideEditBar()
        book.statusBar.setSelectionHint(false)
    }

    private func hideEditBar() {
        editBarVersion = -1
        if editBarState != .none {
            editBarState = .none
            editBarAppliedAt = Date()
            applyToEditBar(.none)
            inspector?.updateEditBarState(.none)
        }
        reportEditing(false)
        showEditedBox()
    }

    /// Outlines what the open editor of the live sheet edits.
    private func showEditedBox() {
        let sheet = active.flatMap { index in sidebar.state?.ids.indices.contains(index) == true && sidebar.state?.ids[index] == pageEdited?.spread ? index : nil }
        guard editBarFollows, let browser, browser.alphaValue >= 0.5, let sheet, let place = pageEdited?.place else { return canvas.document.edited = nil }
        canvas.document.edited = .init(sheet: sheet, box: CGRect(x: place.x, y: place.y, width: place.width, height: place.height))
    }

    /// The page gets the keys back from a field of the bar that goes.
    private func applyToEditBar(_ state: EditBarState) {
        let hadKeys = (bookWindow.firstResponder as? NSView)?.isDescendant(of: editBar) == true
        editBar.apply(state)
        if hadKeys, state.kind == .none, let browser { bookWindow.makeFirstResponder(browser) }
    }

    /// Tells what draws the book whether the user is editing in the page (an open editor, typing, a drag): it holds back the
    /// reloads that arriving previews cause meanwhile, and makes one when the editing ends (`editing`).
    private func reportEditing(_ active: Bool) {
        guard active != isEditingInPage else { return }
        isEditingInPage = active
        editing.pictures?.setEditing(active)
        if !active { book.jobs.checkIfQuiet() }
    }

    /// The status line's editing hint shows only while the editor is live and nothing in it is selected.
    private func syncSelectionHint() {
        let live = (browser?.alphaValue ?? 0) >= 0.5 && active != nil
        book.statusBar.setSelectionHint(live && editBarState.kind == .none)
    }

    /// Brings the bar to what the page last said, as far as the bar shows the page at all: called when the page says
    /// something new and whenever the answer to that changes (the editor appears, goes, or the window closes).
    private func applyEditBar() {
        guard editBarFollows else { return }
        guard let browser, browser.alphaValue >= 0.5, !coordinator.isClosing else { return hideEditBar() }
        reportEditing(pageEditing != nil)
        showEditedBox()
        guard let next = pageBar, next.version > editBarVersion else { return }
        editBarVersion = next.version
        let wasText = editBarState.kind == .text
        editBarState = next
        editBarAppliedAt = Date()
        editBar.availableWidth = canvas.frame.width - 24
        applyToEditBar(next)
        inspector?.updateEditBarState(next)
        syncSelectionHint()
        // Typing, saving and closing a text editor change the page's backups: the app's copy follows.
        if next.kind == .text || wasText { book.mirrorDrafts() }
    }

    // MARK: - Wheel and pinch over the editor

    func startEventMonitors() {
        // Scrolling and Ctrl+scroll zoom over the editor go straight to the canvas, except Ctrl+scroll
        // over an open CropEditor's photo box, which zooms the photo inside its frame via the edit bar bridge.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.bookWindow, let browser = self.browser else { return event }
            if self.presentation.handlePopupWheel(browser, event) { return nil }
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
            if event.phase.contains(.began) || event.phase.isEmpty { self.presentation.dismissPopup(browser) }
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
        return !book.assetStripEdge.frame.contains(book.canvasColumn.convert(windowPoint, from: nil))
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
        performEditBarAction("zoomStep", ["factor": .number(Double(factor)), "x": .number(Double(point.x)),
                                          "y": .number(Double(point.y))])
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
    private func carrying(_ report: PageCarrying) {
        guard report.active, let kind = report.kind, let source = report.source, let spread = report.spread, let box = report.box else { return carried = nil }
        carried = DraggedContent(isPhoto: kind == "photo", source: source, spread: spread, page: report.page, box: box)
        guard carryMonitor == nil else { return }
        carryMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            guard let self, let content = self.carried, event.window === self.bookWindow, self.book.acceptsEdits,
                  self.pointInEditor(event.locationInWindow) == nil || self.canvas.dropEdge(at: event.locationInWindow) != 0 else { return event }
            self.carryOut(content, event)
            return nil
        }
    }

    private func carryOut(_ content: DraggedContent, _ event: NSEvent) {
        carried = nil
        book.isDraggingInList = true
        let item = NSDraggingItem(pasteboardWriter: content.pasteboardItem), at = canvas.convert(event.locationInWindow, from: nil), image = carriedImage(content)
        item.setDraggingFrame(NSRect(x: at.x - image.size.width / 2, y: at.y - image.size.height / 2, width: image.size.width, height: image.size.height), contents: image)
        canvas.beginDraggingSession(with: [item], event: event, source: canvas).animatesToStartingPositionsOnCancelOrFail = true
        endDragOfPage()
    }

    /// Let go far from its sheet, the page ends its own drag and changes nothing.
    func endDragOfPage() {
        guard let browser, let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: bookWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0) else { return }
        browser.mouseUp(with: up)
    }

    private func carriedImage(_ content: DraggedContent) -> NSImage {
        let photo = content.isPhoto ? book.assets?.photos.first { $0.id == content.source } : nil
        guard let path = photo?.thumbnailPath, let image = AssetThumbnailCache.shared.cachedImage(for: path).map({ NSImage(cgImage: $0, size: .zero) }) ?? NSImage(contentsOfFile: path),
              image.size.width > 0, image.size.height > 0 else {
            return NSImage(systemSymbolName: content.isPhoto ? "photo" : "doc.text", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 40, weight: .regular)) ?? NSImage(size: NSSize(width: 40, height: 40))
        }
        let scale = 140 / max(image.size.width, image.size.height)
        image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return image
    }

    // MARK: - The files of a box

    /// Why it was not done; nil if it was.
    private func perform(_ ask: AppAsksSourceAction) -> String? {
        let isPhoto = ask.kind == "photo"
        // Its window opens the text also where the original is away.
        if ask.action == "edit", !isPhoto {
            guard book.acceptsEdits else { return BookEditing.unsupported }
            book.editText(ask.id)
            return nil
        }
        switch ask.action {
        case "show-assets": return book.showInAssets(isPhoto ? .photo : .text, ask.id) ? nil : "The book has no such " + ask.kind + " any more."
        case "show-lightroom": book.showInLightroom(photoIDs: [ask.id]); return nil
        case "show-photos": book.showInPhotos([ask.id]); return nil
        default: break
        }
        let path = isPhoto ? book.assets?.photos.first { $0.id == ask.id }.map { $0.originalPath ?? $0.thumbnailPath ?? "" } : book.assets?.texts.first { $0.id == ask.id }.map { $0.originalPath ?? "" }
        guard let path else { return "The book has no such " + ask.kind + " any more." }
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return isPhoto ? "The photo’s original is not available." : "The text’s file is missing." }
        if BookJobs.automated { book.filesOpened.append(ask.action + " " + (path as NSString).lastPathComponent) }
        switch ask.action {
        case "quick-look":
            if book.assetStrip.model.activeTab != (isPhoto ? .photo : .text) { book.assetStrip.model.setTab(isPhoto ? .photo : .text) }
            guard book.assetStrip.quickLook(id: ask.id) else { return "The file cannot be shown." }
        case "reveal": if !BookJobs.automated { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        case "open-app": return book.assets?.texts.first { $0.id == ask.id }.flatMap(book.openText)
        case "open": if !BookJobs.automated, !NSWorkspace.shared.open(URL(fileURLWithPath: path)) { return "No app could open " + (path as NSString).lastPathComponent + "." }
        default: return "Not available in the native editor yet."
        }
        return nil
    }

    private func chooseFiles(_ ask: AppAsksChooseFiles) -> Bool {
        guard book.acceptsEdits, sidebar.state?.ids.contains(ask.spread) == true else { return false }
        // A check answers it (`place` of TestControl).
        if BookJobs.automated { filesAsked = ask; return true }
        let isPhoto = ask.kind == "photo", panel = NSOpenPanel()
        panel.title = isPhoto ? "Choose Photo" : "Choose Markdown File"
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = isPhoto ? [.image] : UTType(filenameExtension: "md").map { [$0] } ?? []
        panel.beginSheetModal(for: bookWindow) { [weak self] response in
            guard response == .OK, let path = panel.url?.path else { return }
            self?.importFile(path, for: ask)
        }
        return true
    }

    /// One step of Undo: the file into the book, and into the box.
    func importFile(_ path: String, for ask: AppAsksChooseFiles) {
        guard let sheet = sidebar.state?.ids.firstIndex(of: ask.spread) else { return }
        let place = SheetPlace(kind: ask.kind == "photo" ? "photo" : "markdown", id: ask.box, page: ask.page, x: 0, y: 0, width: 1, height: 1), mode = book.assets?.importPolicy ?? "copy"
        book.report("Importing files…")
        book.assetOperations.changeSources { try await $0.importFiles([path], mode: mode, dragged: [], onto: DropPlace(sheet: sheet, spread: ask.spread, half: ask.page.flatMap(PageSide.init) ?? .left, place: place)).words }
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
