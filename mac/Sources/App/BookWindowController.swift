import AppKit
import enum ImageFlowBookCore.PageSide
import ImageFlowBookPages
import ImageFlowPictures
import ImageFlowUI
import Photos
import PhotosUI
import UniformTypeIdentifiers

/// One book window: the native canvas and sidebar, with the embedded editor placed over the selected sheet.
///
/// Only one sheet is live in the editor at a time. Selecting another sheet finishes the live one (the document
/// service saves it and the canvas keeps a capture of it), then opens the next. `DocumentCoordinator` owns the
/// transition rules; every command to the document service waits for the previous reply, so selection changes
/// coalesce: only the latest request opens.
@MainActor
final class BookWindowController: NSObject, NSWindowDelegate, NSMenuItemValidation, PHPickerViewControllerDelegate {
    let engine: EditorEngine
    /// The document service, which a restart replaces by a new one (`BookWindowController+Restart.swift`); nil for a book that the app edits itself.
    var service: DocumentService?
    /// How the app starts a service, which a restart does again.
    let launch: LaunchOptions
    let previewCache: PreviewCache
    /// Where the canvas reads its previews from. Removed with the app's temporary folder.
    let directory: URL

    let window: NSWindow
    /// An `NSDocument` owns the window and decides about closing it (not with `--document-service`).
    let isDocumentWindow: Bool
    /// Edits the book, where the app does that itself; nil where the document service does.
    let editing: BookEditing?
    /// The changes that are not drawn yet, by the number of the book they led to (`BookWindowController+Editing.swift`).
    var changesToShow: [(number: Int, sheets: Set<String>?)] = []
    /// The book whose sheets the sidebar lists, where the app edits it.
    var shownSheets: ShownSheets?
    /// The strip's assets are of a book whose photos, texts and files were others or elsewhere.
    var assetsOutdated = false
    /// `StripAssets` is being asked.
    var isReadingAssets = false
    /// A spread that was moved is selected at its new place.
    var sheetToSelect: String?
    var previewsDue: DispatchWorkItem?
    var assetsDue: DispatchWorkItem?
    let canvas = CanvasScrollView(frame: .zero)
    /// The canvas and the asset strip below it: the pane between the sidebar and the Inspector.
    let canvasColumn = NSView()
    let assetStrip = AssetStripView(frame: .zero)
    let editBar = EditBarView(frame: .zero)
    /// The way to the editor page and back, one for each editor view. The page tells what the edit bar shows and whether
    /// the user is in the middle of something; it is asked only to act (README, "The channel between the page and the app").
    private(set) var page: PageChannel?
    private var editBarActions: EditBarActions?
    /// The last the connected page said of each.
    private var pageBar: EditBarState?
    private(set) var pageEditing: PageEditing? { didSet { sync?.lookAtWork() } }
    /// Text is being typed in the page: ⌘Z is about that.
    private(set) var pageTyping = false { didSet { sync?.lookAtWork() } }
    /// The page has edits the app has not answered, or has not even been asked for.
    private(set) var pageHasEdits = false { didSet { sync?.lookAtWork() } }
    /// A sheet of the sidebar or a tile of the strip is being dragged.
    var isDraggingInList = false { didSet { sync?.lookAtWork() } }
    /// Of a book that the app edits: its sync.
    weak var sync: DocumentSync?
    /// The book on the whole screen, while it is shown there.
    var bookPresentation: BookPresentation?
    func syncChanged() { chromeChanged() }
    var pageHasEditor: Bool { pageEditing != nil || editBarState.kind != .none }
    /// The bar follows the page: the editor is live on a sheet.
    private var editBarFollows = false
    private var editBarVersion = -1
    /// When the bar last changed, and the last note a check had the page send back.
    private(set) var editBarAppliedAt = Date.distantPast
    private(set) var pageNote = ""
    /// A dropped or placed asset whose placement the strip does not show yet: the page's next save brings it.
    private var awaitedPlacement: AwaitedPlacement?
    /// Whether the service was last told that the user is editing in the page, and which service (a new one knows nothing).
    private(set) var reportedEditing: (service: ObjectIdentifier?, active: Bool)?
    private(set) var editBarState: EditBarState = .none
    /// The compact or hidden strip's height, and the one an expanded strip is dragged to: less than a window's own size, so that a
    /// small window shortens the strip and not the strip the window.
    private var assetStripHeight: NSLayoutConstraint!
    private var assetStripWanted: NSLayoutConstraint!
    /// The strip's top edge, dragged to pass the strip through its modes like a split view divider.
    private let assetStripEdge = PanelEdgeView()
    /// While the strip's edge is dragged: its height before.
    private var assetStripBeforeDrag: CGFloat?
    /// How the strip shows: expanded (the control bar and the tiles), compact (one row of small tiles) or
    /// hidden. Expanded by default, so the book's assets are visible at once.
    private(set) var assetsMode: PanelMode = .expanded
    /// The mode the status bar's toggle and ⌥⌘3 bring a hidden strip back to.
    private var assetsLastVisibleMode: PanelMode = .expanded
    var assetsVisible: Bool { assetsMode != .hidden }
    /// The latest asset state, as the strip shows it.
    private(set) var assets: AssetState?
    /// Drags from the strip, bridged into the editor's own drop targets (`dragMove`, `dragDrop`).
    private(set) lazy var dragBridge = AssetDragBridge(self)
    /// Where a drop can land on the sheets that the page showed last, by spread (`BookWindowController+Drops.swift`).
    var livePlaces: [String: SheetPlaces] = [:]
    var dropSession: DropSession?
    /// What was just dropped and imported, until the strip shows it.
    var importedSources: [String] = [] { didSet { showImported() } }
    /// What the user is dragging out of a box of the live page, until the drag leaves the sheet.
    var carried: DraggedContent?
    var carryMonitor: Any?
    /// The page of the selected sheet that the user chose, or that the editor page says is selected.
    var selectedSide: PageSide?
    /// What the editor page last said of it.
    var reportedSelection: PageSelected?
    /// What the editor page told the user.
    let notices = PageNoticeState()
    /// For the checks: what would have been opened.
    var filesOpened: [String] = []
    /// The windows in which its texts are edited.
    lazy var textEditors = TextEditors(self)
    /// Manage Assets, once it was opened.
    private(set) var assetManager: ManageAssetsWindow?
    @objc func manageAssets() {
        guard editing != nil else { return refuseUnsupported() }
        if assetManager == nil { assetManager = ManageAssetsWindow(self) }
        assetManager?.showWindow(nil)
    }
    /// The window that a command came from, which is to ask what it needs to know: Manage Assets or the book's own.
    var askingWindow: NSWindow { assetManager.flatMap { $0.asks ? $0.window : nil } ?? window }
    /// Observable workspace chrome state shared between the status bar and toolbar.
    let chrome = BookChromeState()
    /// The window's bottom bar: the reported status with a spinner while work runs, the selected spread's
    /// position, and the disposable-copy notice.
    lazy var statusBar = StatusBarView(chrome: chrome)
    /// The status text the window currently displays.
    var statusText: String { chrome.displayedStatus }
    /// The SwiftUI workspace shell (`NavigationSplitView`, `.inspector`, `.toolbar`) hosting the panes.
    var windowToolbar: WorkspaceShell { sidebar.split }
    /// The print export and the book check, which the document service runs beside the editor.
    lazy var jobs = BookJobs(book: self)
    lazy var check = BookCheckController(book: self)
    lazy var canvasShows = CanvasController(book: self)
    /// The panels' modes before Focus Mode hid them; nil outside Focus Mode.
    var focusRestore: (sidebar: PanelMode, assets: PanelMode, inspector: PanelMode)?
    /// Focus Mode is hiding or restoring the panels one after another.
    var focusTransition = false
    private(set) var sidebar: SidebarController!
    /// The right-hand inspector pane: the layout picker with the parameter inspector below it.
    private(set) var inspector: InspectorController!
    var coordinator = DocumentCoordinator() { didSet { chromeChanged() } }
    /// `refreshChrome` is on its way (`chromeChanged`).
    var chromeDue = false

    // MARK: Restarting the document service (BookWindowController+Restart.swift)

    /// Whether the window starts a new service when this one ends, and when it gives up.
    var supervisor = ServiceSupervisor() { didSet { chromeChanged() } }
    /// Says that the window reconnects, what a crash cost, or why it stopped trying.
    let banner = ServiceBannerView()
    let emptyBook = EmptyBookView()
    let pageMenu = PageMenu()
    /// The sheet that asks whether to trust the book's template with the sites it declares (BookTrust.swift).
    let trustQuestion = BookTrustQuestion()
    var restartTask: Task<Void, Never>?
    /// A book that the app edits is being drawn for the first time.
    private var opening: Task<Void, Never>?
    /// Numbers the services, so a late callback of an older one is ignored.
    var serviceGeneration = 0
    /// What the command in flight would lose if the service ended now.
    var inFlight: LostRequest<ParameterValue>?
    /// What the service held when it ended (the request in flight, an edit still waiting to go out), to compare the
    /// reopened book with.
    var lostRequests: [LostRequest<ParameterValue>] = []
    /// The text of an inline editor that was open when the service ended.
    var rescued: RescuedText?
    /// Things a crash cost that the notice says, besides the request and the text.
    var restartNotes: [String] = []
    /// The inline-text backups: the page's own copy is bound to one service's origin, so the app keeps them.
    var drafts = InlineDraftStore()
    /// The editor page that holds the app's backups, and the count of reads that mirror its own copy out.
    var draftsSeeded: ObjectIdentifier?
    /// The last read of the page's backups, which the next one waits for.
    var draftMirror: Task<Void, Never>?
    /// A copy of the page's backups is due in a moment (`mirrorDrafts`).
    var draftMirrorDue = false
    /// The key the editor page files this book's drafts under (the service tells it), and the whole of the texts that no
    /// field could take back after a restart (the banner's Copy Text).
    var bookDraftKey: String?
    var unplacedTexts: [String] = []
    /// The sheet whose save was out when the service ended.
    var finishLostSheet: Int?
    /// The edits waiting behind a command have been noted for the death of this service (`noteWaitingEdits`).
    var waitingNoted = false

    /// The embedded editor, created on the first open and moved from sheet to sheet.
    var browser: NSView?
    /// Hosts the editor over the selected sheet. While the editor is nearly transparent the container reports
    /// no hit-test target, so clicks, scrolls and gestures fall through to the sheet preview beneath.
    var editorContainer: EditorContainerView?
    /// Over the editor while it has yet to draw a swap of the sheet's pages (BookWindowController+Swap.swift).
    var swappedLiveSheet: SwappedSheetView? { didSet { if oldValue !== swappedLiveSheet { oldValue?.removeFromSuperview() } } }
    let presentation = EditorPresentation()
    /// The editor URL from the document service.
    var base: URL?
    /// Set with `base`; nil once the book's session cookie has been removed.
    var cookieName: String?
    /// The sheet the editor shows, from its open request until it finishes.
    var active: Int? { coordinator.active }
    /// The serial number of the command awaiting its reply (or the capture blocking further commands).
    var pending: Int? { coordinator.blockingID }
    /// The sheet the user selected last.
    var requested: Int {
        get { coordinator.requested }
        set { coordinator.setRequested(newValue) }
    }
    private var started = 0.0
    private var settling: DispatchWorkItem?
    private var lastSelection = 0.0
    private var wheelMonitor: Any?
    private var pinchMonitor: Any?
    /// Whether the trackpad pinch in progress began over the editor, latched for the whole gesture
    /// (AppKit latches a gesture to the view under the cursor where the gesture began; see `show(menu:)`).
    private var pinchInEditor = false
    /// A click on the selected sheet's preview, replayed into the editor once it shows that sheet.
    var queuedClick: CGPoint?
    /// Dropped on a sheet that is not live yet (BookWindowController+Drops.swift).
    var queuedDrop: QueuedDrop?

    var previewTask: Task<Void, Never>? { didSet { chromeChanged() } }
    /// The pass that runs, as long as it takes sheets whose pictures are still to be drawn.
    var previewPass: PreviewPass?
    /// The sheets, by ID, whose preview lacks a picture that its template draws, or shows that one failed: not one to keep for the next launch.
    var lackingPreviews: Set<String> = []
    var captureTask: Task<Void, Never>?
    /// The sheet whose preview file a capture wrote after the pass wrote one last.
    var capturedSheet: Int?
    /// Preview passes are serialized by generation: only the newest pass may clear `previewTask` when it ends,
    /// so a cancelled pass cannot wipe the reference of one that has already replaced it.
    var previewGeneration = 0
    /// The service loaded the book again before the window had it.
    private var changeBeforeOpen: BookChanged?
    var previewURLs: [String] = []
    /// The service loaded the book again while the pass that shows the first sheet was drawing it. That sheet is shown all the
    /// same, and `previewURLs` are newer than the pass has.
    var changedBeforeShown = false
    /// The book revision in the latest render URLs, and the one when the live edit session opened.
    var currentRevision: String?
    private var sessionRevision: String?

    /// The layout picker's batch render, one at a time: the newest state supersedes any running one. The
    /// generation numbers them, so a cancelled batch cannot clear the reference of its replacement.
    var layoutRenderTask: Task<Void, Never>?
    var layoutRenderGeneration = 0
    /// The preview key whose batch `layoutRenderTask` is rendering; nil when none is in flight.
    var renderingLayoutKey: String? { didSet { chromeChanged() } }
    /// Times the picker's tiles from the last choice of a sheet.
    var tileClock: TileClock?
    /// The picker's own preview renderer, created on demand and shared by every batch; closed on shutdown.
    var layoutPreviewRenderer: PreviewRenderer?
    /// Whether the tiles of the sheet on show are being drawn for the first time: the previews of other sheets wait for that.
    var layoutPreviewBusy = false
    /// The picker's tiles render this many pixels wide; the cards draw them aspect-fitted.
    static let layoutTilePixelWidth = 360

    /// `documentWindow`: the class of the window when a document owns it.
    init(engine: EditorEngine, options: LaunchOptions, documentWindow: NSWindow.Type? = nil, editing: BookEditing? = nil) {
        self.editing = editing
        window = (documentWindow ?? NSWindow.self).init(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 892),
                                                        styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                                        backing: .buffered, defer: false)
        isDocumentWindow = documentWindow != nil
        self.engine = engine
        launch = options
        directory = options.work
        previewCache = PreviewCache(engine: engine.name)
        super.init()
        if editing == nil { service = makeService() }
        buildCanvasColumn()
        connectAssetStrip()
        connectEditBar()
        // The inspector comes first: the sidebar's controller makes the window's panes, and its pane is one of them.
        inspector = InspectorController(self)
        sidebar = SidebarController(self)
        sidebar.list.onDragging = { [weak self] in self?.isDraggingInList = $0 }
        connectEditing()
    }

    /// The canvas above, the strip below: the canvas takes whatever the strip leaves, and the strip keeps its height
    /// while open (the toggle at the left end of the status bar collapses it to nothing).
    private func buildCanvasColumn() {
        canvas.translatesAutoresizingMaskIntoConstraints = false
        assetStrip.translatesAutoresizingMaskIntoConstraints = false
        editBar.translatesAutoresizingMaskIntoConstraints = false
        canvasColumn.addSubview(canvas)
        emptyBook.place(over: canvas, in: canvasColumn)
        canvasColumn.addSubview(assetStrip)
        canvasColumn.addSubview(editBar)
        assetStripEdge.translatesAutoresizingMaskIntoConstraints = false
        canvasColumn.addSubview(assetStripEdge, positioned: .above, relativeTo: nil)
        assetStripEdge.onDrag = { [weak self] extent, ended in self?.assetStripDragged(to: extent, ended: ended) }
        assetStripEdge.extentOrigin = { [weak self] in
            guard let self else { return 0 }
            return self.canvasColumn.convert(NSPoint.zero, to: nil).y
        }
        banner.translatesAutoresizingMaskIntoConstraints = false
        canvasColumn.addSubview(banner, positioned: .above, relativeTo: nil)
        placeNotices()
        assetStripHeight = assetStrip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        assetStripWanted = assetStrip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        assetStripWanted.priority = NSLayoutConstraint.Priority(480)
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 10),
            banner.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: canvas.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(lessThanOrEqualTo: canvas.trailingAnchor, constant: -16),
            banner.widthAnchor.constraint(lessThanOrEqualToConstant: 760),

            canvas.topAnchor.constraint(equalTo: canvasColumn.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: canvasColumn.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: canvasColumn.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: assetStrip.topAnchor),

            assetStrip.leadingAnchor.constraint(equalTo: canvasColumn.leadingAnchor),
            assetStrip.trailingAnchor.constraint(equalTo: canvasColumn.trailingAnchor),
            assetStrip.bottomAnchor.constraint(equalTo: canvasColumn.bottomAnchor),
            assetStripWanted,
            assetStrip.heightAnchor.constraint(lessThanOrEqualTo: canvasColumn.heightAnchor, multiplier: 0.5),

            // A few points either side of the strip's top edge; along the column's bottom while hidden.
            assetStripEdge.leadingAnchor.constraint(equalTo: canvasColumn.leadingAnchor),
            assetStripEdge.trailingAnchor.constraint(equalTo: canvasColumn.trailingAnchor),
            assetStripEdge.centerYAnchor.constraint(equalTo: assetStrip.topAnchor),
            assetStripEdge.heightAnchor.constraint(equalToConstant: 8),

            // Its width follows the canvas (`availableWidth`), and must not hold the canvas open.
            editBar.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            editBar.bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -14),
        ])
    }

    private func connectEditBar() {
        editBar.onAction = { [weak self] name, payload in self?.performEditBarAction(name, payload) }
        editBar.settings.onChooseFile = { [weak self] types in await self?.chooseFile(of: types) }
        editBar.settings.files = { [weak self] in self?.inspector.files ?? [] }
        presentation.onRevealed = { [weak self] in self?.applyEditBar() }
    }

    /// Runs one of the open crop or text editor's edit-bar actions (`zoom`, `reset`, `turn`, `remove`, `caption`,
    /// `format`, `done`, `discard`) in the embedded page. The selected-photo inspector's Caption button uses the same
    /// path to raise the page's on-canvas caption editor.
    func performEditBarAction(_ name: String, _ payload: [String: ParameterValue]?) {
        guard let browser, browser.alphaValue >= 0.5, pending == nil else { return }
        // What it changed comes back as the bar's next state.
        editBarActions?.perform(name, payload)
    }

    /// The channel of a new editor view, and what the window does with what its page says.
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
        next.observe(PageEventPending.self) { [weak self] pending in self?.pageHasEdits = pending.active }
        next.observe(PageEventPlaces.self) { [weak self] in self?.livePlaces[$0.spread] = $0 }
        next.observe(PageEventCarrying.self) { [weak self] in self?.carrying($0) }
        next.observe(PageEventTyping.self) { [weak self] typing in self?.pageTyping = typing.active }
        editing?.connect(next)
        connectPage(next)
        next.answer(AppAsksShowMenu.self) { [weak self] ask in
            guard let self, let browser = self.browser else { return PageMenuChoice() }
            let chosen = await self.pageMenu.show(self.check.added(to: ask), in: browser)
            return PageMenuChoice(id: self.check.takes(chosen) ? nil : chosen)
        }
        next.answer(AppAsksCanvasInfo.self) { [weak self] ask in
            self?.canvasShows.take(ask)
            return PageActionResult(ok: self != nil)
        }
        next.answer(AppAsksStartPresentation.self) { [weak self] in PageActionResult(ok: self?.present(from: $0.spread) ?? false) }
        next.answer(AppAsksSpreadCommand.self) { [weak self] ask in PageActionResult(ok: self?.perform(ask) ?? false) }
        next.observe(PageEventSaved.self) { [weak self] _ in self?.pageSaved() }
        var connectedBefore = false
        next.onChange = { [weak self, weak next] connected in
            guard let self, let next, self.page === next else { return }
            if connected {
                // What the page before this one saved, it may not have lived to say.
                if connectedBefore || self.awaitedPlacement != nil { self.readAssetsAgain() }
                connectedBefore = true
                return
            }
            // The page is gone with whatever was open in it, and the next one counts its states from the start.
            self.pageBar = nil
            self.pageEditing = nil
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

    /// A command of the page's menu for a spread, as the sidebar carries it out.
    private func perform(_ ask: AppAsksSpreadCommand) -> Bool {
        guard acceptsEdits, let ids = sidebar.state?.ids, let sheet = ids.firstIndex(of: ask.spread) else { return false }
        // Asked of one of several selected spreads, it is asked of all of them.
        let groupOps = ["duplicate-spread": "duplicate", "delete-spread": "delete", "move-spread-up": "up", "move-spread-down": "down", "move-spread-start": "start", "move-spread-end": "end"]
        if sidebar.list.isGroup, sidebar.list.selectedIDs.contains(ask.spread), let op = groupOps[ask.command] {
            sidebar.list.runAction(op)
            return true
        }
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
        pageTyping = false
        pageHasEdits = false
    }

    private func startEditBar() {
        editBarFollows = true
        editBarVersion = -1
        applyEditBar()
    }

    func stopEditBar() {
        editBarFollows = false
        hideEditBar()
        statusBar.setSelectionHint(false)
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
    }

    /// The page gets the keys back from a field of the bar that goes.
    private func applyToEditBar(_ state: EditBarState) {
        let hadKeys = (window.firstResponder as? NSView)?.isDescendant(of: editBar) == true
        editBar.apply(state)
        if hadKeys, state.kind == .none, let browser { window.makeFirstResponder(browser) }
    }

    /// Tells what draws the book whether the user is editing in the page (an open editor, typing, a drag): it holds back the
    /// reloads that arriving previews cause meanwhile, and makes one when the editing ends (`editing`).
    func reportEditing(_ active: Bool) {
        let id = service.map { ObjectIdentifier($0) }
        let before = reportedEditing.map { $0.service == id && $0.active } ?? false
        guard active != before else { return }
        reportedEditing = (id, active)
        editing?.pictures?.setEditing(active)
        if !active { jobs.checkIfQuiet() }
        service?.send(EditingRequest(active: active)) { _ in }
    }

    /// The status line's editing hint shows only while the editor is live and nothing in it is selected.
    func syncSelectionHint() {
        let live = (browser?.alphaValue ?? 0) >= 0.5 && active != nil
        statusBar.setSelectionHint(live && editBarState.kind == .none)
    }

    /// Brings the bar to what the page last said, as far as the bar shows the page at all: called when the page says
    /// something new and whenever the answer to that changes (the editor appears, goes, or the window closes).
    func applyEditBar() {
        guard editBarFollows, !presentation.isRevealing else { return }
        guard let browser, browser.alphaValue >= 0.5, !coordinator.isClosing else { return hideEditBar() }
        reportEditing(pageEditing != nil)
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
        if next.kind == .text || wasText { mirrorDrafts() }
    }

    /// Whether a place in the window shows the live sheet. The browser's view is as large as the sheet: it goes on behind the asset
    /// panel, the sidebar and the Inspector, where a scroll is theirs.
    private func isOverEditor(_ windowPoint: NSPoint) -> Bool {
        guard let browser, browser.bounds.contains(browser.convert(windowPoint, from: nil)),
              canvas.bounds.contains(canvas.convert(windowPoint, from: nil)) else { return false }
        return !assetStripEdge.frame.contains(canvasColumn.convert(windowPoint, from: nil))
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

    /// The strip owns only its list; the canvas takes the drags it starts. Imports and repairs ask the document service
    /// through the queued book-change path (runBookChange), the dialogs — the Import… panel, the locate
    /// pickers, the Photos picker, the Lightroom questions — shown here.
    private func connectAssetStrip() {
        canvas.dropTarget = self
        canvas.onContentDragEnded = { [weak self] in self?.isDraggingInList = false }
        assetStrip.onDragging = { [weak self] dragging in
            guard let self else { return }
            guard !dragging else { return self.isDraggingInList = true }
            // The page is still told of the drop.
            Task { @MainActor in
                await self.dragBridge.whenDone()
                self.isDraggingInList = false
            }
        }
        assetStrip.onPlace = { [weak self] kind, ids in self?.placeAssets(kind: kind, ids: ids) }
        assetStrip.canPlace = { [weak self] in self?.editorShowsSheet ?? false }
        assetStrip.onGoTo = { [weak self] sheet in self?.goToSheet(sheet) }
        assetStrip.onImport = { [weak self] in self?.runImportPanel() }
        assetStrip.onImportFiles = { [weak self] files, mode in self?.importDropped(files, mode: mode) }
        assetStrip.onLocate = { [weak self] kind, id in self?.locateAsset(kind: kind, id: id) }
        assetStrip.onLocateFolder = { [weak self] in self?.locateMissingAssets() }
        assetStrip.onRetry = { [weak self] in self?.retrySources() }
        if editing != nil {
            assetStrip.editsAwayTexts = true
            assetStrip.programOf = { [weak self] in self?.program(of: $0) }
            assetStrip.onChoose = { [weak self] in
                guard let self else { return }
                inspector?.asset.strip(selected: assetStrip.selectedIDs, assetStrip.activeTab)
            }
            assetStrip.onManage = { [weak self] in self?.manageAssets() }
            assetStrip.onRefresh = { [weak self] in self?.refreshFromLightroom($0) }
            assetStrip.onCopy = { [weak self] chosen in self?.copyIntoBook(chosen.map { Self.key($0.kind, $0.id) }) }
            assetStrip.onShowInPhotos = { [weak self] in self?.showInPhotos($0) }
        }
        assetStrip.onShowInLightroom = { [weak self] _, ids in self?.showInLightroom(photoIDs: ids) }
        assetStrip.onLaunchLightroom = { [weak self] in self?.launchLightroomClassic() }
        assetStrip.onAllowPhotos = { [weak self] in self?.allowPhotosAccess() }
        assetStrip.onRemove = { [weak self] kind, ids in self?.removeAssets(kind: kind, ids: ids) }
        assetStrip.onRename = { [weak self] kind, id, name in self?.renameAsset(kind: kind, id: id, currentName: name) }
        assetStrip.onNewText = { [weak self] in self?.createText() }
        assetStrip.onEditText = { [weak self] in self?.edit($0) }
        assetStrip.onPreferredHeightChanged = { [weak self] in self?.assetStripResized() }
    }

    /// The strip wants another height: the canvas takes the difference, by the same resize as a window's (C-14).
    private func assetStripResized() {
        guard assetsMode == .expanded else { return }
        placeAssetStrip()
        panelsResized()
    }
    private func placeAssetStrip() {
        let height = assetsMode == .hidden ? 0 : assetStrip.preferredHeight
        (assetStripHeight.constant, assetStripWanted.constant) = (height, height)
        // In this order when both change: never two at once.
        if assetsMode == .expanded { assetStripHeight.isActive = false; assetStripWanted.isActive = true }
        else { assetStripWanted.isActive = false; assetStripHeight.isActive = true }
    }

    /// Remove from Book (C-12, C-13): what is placed is confirmed first, then the service removes the entries
    /// and clears their placements as one undoable step, as the Electron asset menu's removal does.
    func removeAssets(kind: AssetKind, ids: [String]) {
        guard let items = assets?.items else { return }
        removeAssets(ids.compactMap { id in items.first { $0.kind == kind && $0.source == id } })
    }
    func removeAssets(_ items: [AssetItem]) {
        guard !items.isEmpty else { return }
        let placed = items.filter { !$0.isUnused }, run = { [weak self] in self?.removeSources(items.map(\.id)) ?? () }
        guard !placed.isEmpty else { return run() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1 ? "Remove “\(placed[0].name)” from the book?" : "Remove \(items.count) assets from the book?"
        alert.informativeText = "\(items.count == 1 ? "It is" : placed.count == 1 ? "One of them is" : "\(placed.count) of them are") placed in the book. Removing takes \(placed.count == 1 ? "it" : "them") out of those places. Undo brings everything back."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: askingWindow) { if $0 == .alertFirstButtonReturn { run() } }
    }

    /// Rename… for a text or file the book owns (C-13): its stored copy keeps its ID prefix and extension, the
    /// service applies the Electron rules (a linked original keeps its name; the menu offers it only for the book's own).
    func renameAsset(kind: AssetKind, id: String, currentName: String) {
        guard kind != .photo else { return }
        askForName(title: "Rename", message: "Enter a new name for “\(currentName)”.", initial: currentName, button: "Rename") { [weak self] name in
            guard name != currentName else { return }
            self?.renameSource(Self.key(kind, id), to: name)
        }
    }

    /// New Text, the Texts tab's button: asks for the name, adds an empty Markdown text to the book (one undoable
    /// step) and opens it.
    func createText() {
        askForName(title: "New Text", message: "Name the new text.", initial: "", button: "Create") { [weak self] name in
            let file = name.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ".md", with: "", options: [.caseInsensitive, .anchored, .backwards]) + ".md"
            if self?.editing != nil { return self?.addText(file) ?? () }
            self?.runBookChange(.source, completion: { [weak self] result in
                guard case .success(let reply) = result, let text = reply.assets?.texts.first(where: { $0.fileName == file }),
                      let path = text.originalPath else { return }
                self?.editText(path: path)
            }) { CreateTextRequest(sheet: $0, name: name) }
        }
    }

    /// Edit Text… in a window of the document service: the default app opens the text's file.
    func editText(path: String) {
        // Checks drive the strip with the test control; they never open an editor window.
        guard ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] != "1" else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    /// A one-line name prompt as a sheet on the book window.
    private func askForName(title: String, message: String, initial: String, button: String, done: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.setAccessibilityIdentifier("assets.nameField")
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: askingWindow) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            if response == .alertFirstButtonReturn, !name.isEmpty { done(name) }
        }
    }

    /// Whether the live editor shows the selected sheet: it sits at 0.01 while it prepares one.
    var editorShowsSheet: Bool {
        guard let browser else { return false }
        return browser.alphaValue >= 0.5 && active == requested
    }

    /// The asset menu's Go to Page: the same navigation as a sidebar click, with the sheet brought into view.
    func goToSheet(_ index: Int) {
        guard !sidebar.busy, !inspector.busy, canvas.document.sheetFrames.indices.contains(index) else {
            NSSound.beep()
            return
        }
        select(index)
        canvas.focusSheetForEditing(index, animated: true)
    }

    /// The asset menu's Place on Current Spread: the editor's own SourceCommand (App.tsx placeSources, the
    /// Electron menu's path), sent over the page's channel, so the placement plan, its notice and its save
    /// are the editor's. The strip catches up as it does after a drop.
    func placeAssets(kind: AssetKind, ids: [String]) {
        guard editorShowsSheet, let page, !ids.isEmpty else {
            NSSound.beep()
            return
        }
        let keys = ids.map { (kind == .photo ? "photo:" : "markdown:") + $0 }
        let before = assets
        page.send(PageAsksPlaceSources(keys: keys), mustGo: true) { [weak self] result in
            switch result {
            case .success(let reply) where reply.ok:
                self?.refreshAssetsAfterDrop(kind: kind, id: ids[0], since: before)
            case .success: NSSound.beep()
            case .failure: self?.lookForLostDrop(kind: kind, id: ids[0], since: before)
            }
        }
    }

    // MARK: - Import and repairs

    /// One book change waiting to run: how its command goes out, and who to tell if it never does. A change queues
    /// exactly like a sidebar edit — the live editor finishes first — and its reply carries the strip's fresh state.
    private struct BookChange {
        /// What the notice names if the service ends before this goes out.
        let name: String
        let send: @MainActor (_ sheet: Int) -> Void
        let abandon: @MainActor (ServiceFailure) -> Void
    }
    private var bookChanges: [BookChange] = []
    /// Tells the import or repair in flight that it was given up, until its reply arrives.
    private var abandonPendingBookChange: (@MainActor (ServiceFailure) -> Void)?

    private static let unavailable = ServiceFailure(message: "The document service is not available.")
    /// The service is up: what reads from it may ask. An edit asks `acceptsEdits`, which also waits for a restart.
    var serviceAvailable: Bool { coordinator.ready && !coordinator.isFailed && !coordinator.isClosing }

    /// Runs a book-changing service command (an import or a source repair) once the live editor has finished. The
    /// command waits for one already in flight, exactly as the sidebar's edits do. `request` makes it for the sheet
    /// selected when it goes out; `completion` hears how it ended (the check's; the panel and picker need none).
    func runBookChange<R: ServiceRequest>(_ operation: DocumentCoordinator.Operation,
                                          completion: (@MainActor (Result<BookEdit, ServiceFailure>) -> Void)? = nil,
                                          request: @escaping (_ sheet: Int) -> R) where R.Reply == BookEdit {
        if editing != nil {
            refuseUnsupported()
            completion?(.failure(ServiceFailure(message: BookEditing.unsupported)))
            return
        }
        guard acceptsEdits else {
            refuseWhileUnavailable()
            completion?(.failure(Self.unavailable))
            return
        }
        queue(BookChange(name: operation == .importCommand ? "The import was not applied" : "The change to the book’s files was not applied", send: { [weak self] sheet in
            guard let self else { return }
            self.abandonPendingBookChange = { completion?(.failure($0)) }
            self.send(operation, sheet: sheet, request(sheet)) { [weak self] result, _ in
                guard let self else { return }
                self.abandonPendingBookChange = nil
                completion?(result)
                self.bookChangeReply(result)
                // The queued next change or the reopened sheet follows.
                self.advance()
            }
        }, abandon: { completion?(.failure($0)) }))
    }

    /// Starts a print export once the live editor has saved, as a book change does. Unlike one it does not wait for
    /// its reply, which comes when the PDF is rendered: `sent` gets the request's ID, which cancels it.
    func runExport(surface: String, sent: @escaping @MainActor (Int) -> Void,
                   completion: @escaping ServiceChannel.Completion<ExportBookRequest>) {
        guard acceptsEdits else {
            refuseWhileUnavailable()
            completion(.failure(Self.unavailable))
            return
        }
        queue(BookChange(name: "The PDF export was not started", send: { [weak self] sheet in
            guard let self, let command = self.coordinator.beginCommand(.exportCommand, sheet: sheet) else {
                completion(.failure(Self.unavailable))
                return
            }
            sent(self.ask(ExportBookRequest(surface: surface), then: completion))
            // The command is out: after this pass through the effects, the book is free again.
            Task { @MainActor [weak self] in
                guard let self, self.coordinator.acknowledgeReply(command.id) != nil else { return }
                self.refreshLayouts()
                self.advance()
            }
        }, abandon: { completion(.failure($0)) }))
    }

    /// A request for a change that arrives while the window has no service for it says so, where the user looks (it
    /// replaces a status such as "Looking for the originals…" that was shown before the request was known to fail).
    private func refuseWhileUnavailable() {
        report(supervisor.stoppedReason == nil
            ? "The document service is starting again. Try again when the book is open."
            : "The document service is not running. Choose Try Again or Close Book.")
        NSSound.beep()
    }

    /// The edits the window holds back when a service ends (it asks `operation`, the command that was out, or none):
    /// they were never sent, so they are told apart from the request in flight. A parameter set is compared with the
    /// reopened book like the one in flight; the others are named in the notice.
    func noteWaitingEdits(whileSending operation: DocumentCoordinator.Operation?) {
        var waiting: [LostRequest<ParameterValue>?] = [inspector.waitingLoss(sending: operation), sidebar.waitingLoss(sending: operation)]
        waiting += bookChanges.map { .notSent($0.name) }
        for lost in waiting.compactMap({ $0 }) where !lostRequests.contains(lost) { lostRequests.append(lost) }
    }

    private func queue(_ change: BookChange) {
        bookChanges.append(change)
        coordinator.bookChangeQueued = true
        advance()
    }

    /// The coordinator's `.requestBookChange` effect: the first queued change goes out.
    fileprivate func sendBookChange() {
        guard !bookChanges.isEmpty else { return }
        let change = bookChanges.removeFirst()
        coordinator.bookChangeQueued = !bookChanges.isEmpty
        change.send(requested)
    }

    /// An import's or a repair's reply: the strip has already refreshed from the reply's assets; the book's
    /// revision, previews and history follow, and the notice is reported.
    private func bookChangeReply(_ result: Result<BookEdit, ServiceFailure>) {
        let reply: BookEdit
        switch result {
        case .success(let value): reply = value
        case .failure(let failure):
            forgetQueued()
            report(failure.message)
            NSSound.beep()
            return
        }
        sidebar.accept(reply.sidebar)
        if !reply.previews.isEmpty { previewURLs = reply.previews }
        currentRevision = reply.revision
        if let message = reply.message { report(message) }
        // Imports and repairs move no spread's output, so no preview pass runs; the mounted editor's page
        // reloads on the next open (the service's refreshPending), and the picker's state is re-read at the
        // new revision so its captures stay honest.
        refreshLayouts()
    }

    /// Drops the queue after a failure (the coordinator's `.failBookChange` effect): its report has already
    /// been shown, so only the waiting completions are answered.
    func abandonBookChanges(_ message: String) {
        let queued = bookChanges
        bookChanges = []
        let inFlight = abandonPendingBookChange
        abandonPendingBookChange = nil
        let failure = ServiceFailure(message: message)
        for change in queued { change.abandon(failure) }
        inFlight?(failure)
    }

    /// Asks the service something beside the commands: it neither queues behind the editor nor blocks the
    /// handoff, as the Lightroom queries, the check and an export's answers need.
    func callService<R: ServiceRequest>(_ request: R, completion: @escaping ServiceChannel.Completion<R>) {
        guard serviceAvailable else {
            completion(.failure(Self.unavailable))
            return
        }
        ask(request, then: completion)
    }

    func cancelRequest(_ id: Int) {
        service?.cancel(id)
    }

    /// Sends a request and, when it is answered, takes in what the reply says about the book before anything else.
    @discardableResult
    func ask<R: ServiceRequest>(_ request: R, then completion: @escaping ServiceChannel.Completion<R>) -> Int {
        guard let service else {
            completion(.failure(Self.unavailable))
            return 0
        }
        return service.send(request) { [weak self] result in
            if case .success(let reply) = result, let news = (reply as? BookNewsCarrying)?.news { self?.apply(news) }
            completion(result)
        }
    }

    /// Imports `paths` (files or folders) with the chosen mode (`copy` or `link`), as the panel chose or a
    /// drop delivered. The service walks folders, skips what the book cannot take and reports in `message`.
    func importFiles(paths: [String], mode: String) {
        guard !paths.isEmpty else { return }
        guard acceptsEdits else {
            NSSound.beep()
            return
        }
        report("Importing files…")
        if editing != nil {
            // Read before anything else is dragged.
            let dragged = paths.contains(where: PhotosDrop.isInLibrary) ? PhotosLibraries.shared.dragged() : []
            return changeSources { try await $0.importFiles(paths, mode: mode, dragged: dragged).words }
        }
        runBookChange(.importCommand) { ImportFilesRequest(sheet: $0, paths: paths, mode: mode) }
    }

    /// The strip's and the menu's Import…: the panel the Electron app shows, files and folders together, with
    /// its "Copy into book" accessory checked as the book's policy says (ADR 0011; unchecked links).
    @objc func runImportPanel() {
        guard acceptsEdits else { return }
        let panel = NSOpenPanel()
        panel.title = "Import"
        panel.message = "Choose photos, Markdown texts or other files this book accepts"
        panel.prompt = "Import"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = true
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 34))
        let copyIntoBook = NSButton(checkboxWithTitle: "Copy into book", target: nil, action: nil)
        copyIntoBook.state = (assets?.importPolicy ?? "copy") == "copy" ? .on : .off
        copyIntoBook.translatesAutoresizingMaskIntoConstraints = false
        accessory.addSubview(copyIntoBook)
        NSLayoutConstraint.activate([
            copyIntoBook.leadingAnchor.constraint(equalTo: accessory.leadingAnchor, constant: 4),
            copyIntoBook.centerYAnchor.constraint(equalTo: accessory.centerYAnchor)
        ])
        panel.accessoryView = accessory
        panel.beginSheetModal(for: askingWindow) { [weak self] response in
            guard let self, response == .OK, !panel.urls.isEmpty else { return }
            self.importFiles(paths: panel.urls.map(\.path), mode: copyIntoBook.state == .on ? "copy" : "link")
        }
    }

    /// Import from Photos… (ADR 0013): the system photo picker as a sheet on this window. Picking needs no
    /// access; naming the photos (their archival cloud identifiers, the same ones the addon's cloudIdentifiers
    /// reads) needs this app's, so the plain Node service — which has no bundle and cannot ask — is spared it.
    @objc func importFromPhotos() {
        guard acceptsEdits else { return }
        guard #available(macOS 15.2, *) else {
            alertSheet("Photos from Apple Photos need macOS 15.2 or later.",
                       detail: "To use these photos anyway, export them from Photos (File → Export) and import the files.")
            return
        }
        // Through the app's Photos library (PhotosBridge), so that an answer to the system prompt reaches the document
        // service as the library's status: the pictures imported here do not show as unreadable.
        let library = photosLibrary
        switch library?.status ?? "unsupported-build" {
        case "authorized":
            showPhotosPicker()
        case "notDetermined":
            // The system prompt names this app; the answer re-enters with the picker.
            Task { @MainActor [weak self] in
                // Asked once: an answer other than "not yet" re-enters, so this cannot loop on a library that stays unasked.
                if let answer = await library?.requestAccess(), answer != "notDetermined" { self?.importFromPhotos() }
            }
        default:
            alertSheet("ImageFlow may not read the Photos library, so it cannot link photos from it.",
                       detail: "Allow it in System Settings → Privacy & Security → Photos.")
        }
    }

    @available(macOS 15.2, *)
    private func showPhotosPicker() {
        var configuration = PHPickerConfiguration(photoLibrary: PHPhotoLibrary.shared())
        configuration.selectionLimit = 0
        configuration.selection = .ordered
        configuration.filter = .images
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        let sheet = NSWindow(contentViewController: picker)
        sheet.setContentSize(NSSize(width: min(980, max(640, window.frame.width - 120)),
                                     height: min(720, max(480, window.frame.height - 120))))
        window.beginSheet(sheet)
    }

    /// The photos picked, named by their local identifiers: resolved into the portable cloud identifiers the
    /// book stores, with their original file names as the hint the strip shows until its title is edited.
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        if let sheet = picker.view.window { window.endSheet(sheet) }
        let locals = results.compactMap(\.assetIdentifier)
        guard !locals.isEmpty else { return }
        if editing != nil { return importPicked(locals) }
        guard #available(macOS 15.2, *) else { return }
        report("Importing \(locals.count) photo\(locals.count == 1 ? "" : "s")…")
        let mappings = PHPhotoLibrary.shared().cloudIdentifierMappings(forLocalIdentifiers: locals)
        let names = photoFileNames(locals)
        var locators: [PhotoLocatorEntry] = []
        for local in locals {
            // The SDK hands each mapping back as a Result; a photo the library cannot name is left out.
            let identifier: PHCloudIdentifier?
            switch mappings[local] {
            case .some(.success(let found)): identifier = found
            default: identifier = nil
            }
            guard let cloud = identifier?.archivalString, !cloud.isEmpty else { continue }
            locators.append(PhotoLocatorEntry(provider: "photos", cloud: cloud, local: local, name: names[local]))
        }
        guard !locators.isEmpty else {
            alertSheet("Only still photos can be linked from Photos.", detail: nil)
            return
        }
        runBookChange(.importCommand) { ImportPhotosRequest(sheet: $0, locators: locators) }
    }

    /// The file name of each picked photo, from its asset's resources, as the addon's facts read it.
    @available(macOS 15.2, *)
    private func photoFileNames(_ locals: [String]) -> [String: String] {
        var names: [String: String] = [:]
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: locals, options: nil)
        assets.enumerateObjects { asset, _, _ in
            if let name = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .photo })?.originalFilename {
                names[asset.localIdentifier] = name
            }
        }
        return names
    }

    /// Import Selected from Lightroom Classic…: the plugin answers with the catalog's selection; the dialogs
    /// match the Electron app's (desktop/main.ts importFromLightroom), minus its Settings window.
    @objc func importSelectedFromLightroom() {
        guard acceptsEdits else { return }
        if editing != nil { return importFromLightroom() }
        callService(GetLightroomConnectionRequest()) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let failure): self.alertSheet(failure.message, detail: nil)
            case .success(let status):
                guard status.lightroom != nil else {
                    self.alertSheet("Lightroom Classic is not connected",
                        detail: "Open Lightroom Classic with the ImageFlow plugin installed (Settings → Sources), select the photos to add, and choose Import Selected from Lightroom Classic… again.",
                        buttons: [("Open Lightroom Classic", { self.launchLightroomClassic() })])
                    return
                }
                self.importLightroomSelection()
            }
        }
    }

    private func importLightroomSelection() {
        callService(GetLightroomSelectionRequest()) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let failure): self.alertSheet(failure.message, detail: nil)
            case .success(let reply):
                let selection = reply.selection
                self.askToImport(selected: selection.photos.count) {
                    let locators = selection.photos.map {
                        PhotoLocatorEntry(provider: "lightroom", catalog: selection.catalog, uuid: $0.uuid, name: $0.name)
                    }
                    self.runBookChange(.importCommand) { ImportPhotosRequest(sheet: $0, locators: locators) }
                }
            }
        }
    }
    /// Asks before `add` puts what is selected in Lightroom into the book.
    func askToImport(selected total: Int, _ add: @escaping () -> Void) {
        guard total > 0 else {
            return alertSheet("No photos are selected in Lightroom Classic",
                detail: "Select the photos to add in Lightroom Classic, then choose Import Selected from Lightroom Classic… again. Videos are left out.")
        }
        alertSheet("Import \(total == 1 ? "the photo" : "\(total) photos") selected in Lightroom Classic?",
            detail: "Their previews come from Lightroom. Photos the book holds already are not added again.",
            buttons: [("Import", { [weak self] in
                self?.report("Importing \(total) photo\(total == 1 ? "" : "s")…")
                add()
            })])
    }

    /// The repair menu's Retry: the book reads its sources again, as the Electron asset menu's Retry does.
    @objc func retrySources() {
        if let pictures = editing?.pictures {
            report("Looking for the missing sources again…")
            return pictures.retry()
        }
        if editing != nil { return refuseUnsupported() }
        report("Reading the sources again…")
        runBookChange(.source) { RetrySourcesRequest(sheet: $0) }
    }

    /// The repair menu's Locate…: the file this asset's original moved to. The panel's types follow the
    /// asset's kind, as the Electron dialog's filter does.
    func locateAsset(kind: AssetKind, id: String) {
        let panel = NSOpenPanel()
        panel.title = "Locate Original"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        switch kind {
        case .photo: panel.allowedContentTypes = [.image]
        case .text: panel.allowedContentTypes = UTType(filenameExtension: "md").flatMap { [$0] } ?? []
        case .file:
            panel.allowedContentTypes = (assets?.fileTypes ?? []).compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        }
        panel.beginSheetModal(for: askingWindow) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.locateAsset(Self.key(kind, id), at: url.path)
        }
    }

    /// The repair menu's Locate Folder…: every missing source the chosen folder holds is located and approved,
    /// not only the selected ones (F-045).
    @objc func locateMissingAssets() {
        let panel = NSOpenPanel()
        panel.title = "Locate Missing Assets in Folder"
        panel.prompt = "Locate"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = true
        panel.beginSheetModal(for: askingWindow) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.locateMissing(in: url.path)
        }
    }

    /// Show in Lightroom Classic: the plugin selects the photos and brings Lightroom to the front.
    func showInLightroom(photoIDs: [String]) {
        if let editing {
            Task {
                do {
                    let words = try await editing.showInLightroom(photoIDs)
                    try? await Self.lightroom?.launch()
                    if let words { report(words) }
                } catch { alertSheet(error.localizedDescription, detail: nil) }
            }
            return
        }
        callService(ShowInLightroomRequest(keys: photoIDs.map { "photo:" + $0 })) { [weak self] result in
            self?.lightroomNotice(result)
        }
    }

    /// Open Lightroom Classic, the repair while its photos are offline: the plugin connects by itself, the
    /// provider's watch reports the photos and the book observes them again (ADR 0011).
    func launchLightroomClassic() {
        if editing != nil, let lightroom = Self.lightroom {
            Task {
                do {
                    try await lightroom.launch()
                    report("Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects.")
                } catch { alertSheet(error.localizedDescription, detail: nil) }
            }
            return
        }
        callService(LaunchLightroomRequest()) { [weak self] result in
            self?.lightroomNotice(result)
        }
    }

    /// Lightroom Classic on this Mac, with the plugin that the app brings. No check opens it or installs anything.
    private static let lightroom = BookJobs.automated ? nil : Bundle.main.resourceURL.map(LightroomApp.init(resources:))

    /// The plugin is not connected: opens Lightroom Classic, or first installs the plugin where that helps.
    func offerLightroom() {
        let open = ("Open Lightroom Classic", { self.launchLightroomClassic() })
        guard let lightroom = Self.lightroom, case let status = lightroom.pluginStatus(), status.canInstall else {
            return alertSheet("Lightroom Classic is not connected",
                              detail: "Open Lightroom Classic, select the photos to add, and choose Import Selected from Lightroom Classic… again.", buttons: [open])
        }
        alertSheet("Lightroom Classic is not connected",
                   detail: "ImageFlow reads Lightroom’s photos through a plugin, which is \(status.state == .missing ? "not installed" : "not the one of this version"). It is copied into Lightroom’s Modules folder.",
                   buttons: [(status.state == .missing ? "Install Plugin" : "Update Plugin", {
                       Task {
                           do { self.alertSheet(try await lightroom.installPlugin(), detail: nil, buttons: [open]) } catch { self.alertSheet(error.localizedDescription, detail: nil) }
                       }
                   }), open])
    }

    private func lightroomNotice(_ result: Result<ServiceNotice, ServiceFailure>) {
        switch result {
        case .failure(let failure): alertSheet(failure.message, detail: nil)
        case .success(let notice): if let message = notice.message { report(message) }
        }
    }

    /// The Assets menu (Electron's, minus what the native shell has no window for): the imports, then the
    /// repair items, enabled by `validateMenuItem` as the book's sources are.
    func installAssetControls(menu: NSMenu) {
        let assets = NSMenu(title: "Assets")
        let importItem = assets.addItem(withTitle: "Import…", action: #selector(runImportPanel), keyEquivalent: "i")
        importItem.keyEquivalentModifierMask = [.command, .shift]
        importItem.target = self
        let photosItem = assets.addItem(withTitle: "Import from Photos…", action: #selector(importFromPhotos), keyEquivalent: "")
        photosItem.target = self
        let lightroomItem = assets.addItem(withTitle: "Import Selected from Lightroom Classic…", action: #selector(importSelectedFromLightroom), keyEquivalent: "")
        lightroomItem.target = self
        if isDocumentWindow { MainMenu.add("Copy Imported Files into Book", #selector(toggleCopiesImports), to: assets).target = self }
        assets.addItem(.separator())
        let retryItem = assets.addItem(withTitle: "Retry", action: #selector(retrySources), keyEquivalent: "")
        retryItem.target = self
        let locateItem = assets.addItem(withTitle: "Locate…", action: #selector(locateChosenAsset), keyEquivalent: "")
        locateItem.target = self
        let folderItem = assets.addItem(withTitle: "Locate Folder…", action: #selector(locateMissingAssets), keyEquivalent: "")
        folderItem.target = self
        if isDocumentWindow {
            assets.addItem(.separator())
            MainMenu.add("Copy into Book…", #selector(copyChosenIntoBook), to: assets).target = self
            MainMenu.add("Copy All into Book…", #selector(copyAllIntoBook), to: assets).target = self
            assets.addItem(.separator())
            MainMenu.add("Manage Assets…", #selector(manageAssets), to: assets).target = self
        }
        menu.addItem(withTitle: "Assets", action: nil, keyEquivalent: "").submenu = assets
    }

    /// The menu's Locate…, for the strip's selection: one asset, or none to disable the item.
    @objc func locateChosenAsset() {
        let selected = assetStrip.selectedIDs
        guard selected.count == 1 else { NSSound.beep(); return }
        if let state = assets, let photo = state.photos.first(where: { $0.id == selected[0] }) {
            locateAsset(kind: .photo, id: photo.id)
        } else if let state = assets, let text = state.texts.first(where: { $0.id == selected[0] }) {
            locateAsset(kind: .text, id: text.id)
        } else if let state = assets, let file = state.fileList.first(where: { $0.id == selected[0] }) {
            locateAsset(kind: .file, id: file.id)
        }
    }

    /// An alert as a sheet on the book window, with optional detail and buttons that do more than
    /// dismiss; the service's errors and the Lightroom questions both read here.
    func alertSheet(_ message: String, detail: String?, buttons: [(String, () -> Void)] = []) {
        let alert = NSAlert()
        alert.messageText = message
        if let detail { alert.informativeText = detail }
        for (title, _) in buttons { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: askingWindow) { response in
            let chosen = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if buttons.indices.contains(chosen) { buttons[chosen].1() }
        }
    }

    // MARK: - Window

    func show(menu: NSMenu) {
        window.isReleasedWhenClosed = false
        window.title = "ImageFlow"
        let split = sidebar.split
        window.minSize = NSSize(width: split.minimumWidth, height: 440)
        window.delegate = self
        // The Assets menu lands between Edit and View, where the Electron app's does. The panels build the
        // View menu; their toggles live in the toolbar from here on.
        installAssetControls(menu: menu)
        installFileMenu(menu: menu)
        sidebar.installControls(menu: menu)
        statusBar.begin(of: self)
        split.attach(to: window)
        // The panels open as those of the last window did, sized against the window's real width.
        window.contentView?.layoutSubtreeIfNeeded()
        sidebar.restoreModes()
        window.center()
        QuietChecks.keepBack(window)
        window.makeKeyAndOrderFront(nil)
        QuietChecks.activate()

        canvas.document.integralSheetFrames = !presentation.usesDocumentSurface
        canvas.document.fallbackImage = { SidebarThumbnailStore.shared.cachedImage(for: $0) }
        canvas.document.onSelect = { [weak self] index, point in
            self?.inspector?.asset.hide()
            self?.select(index, at: point)
        }
        canvas.document.onArrowKey = { [weak self] in
            self?.inspector?.asset.hide()
            self?.step($0)
        }
        if engine.forwardsClicks {
            // Only clicks that began on the preview reach this. The editor may be ready by mouse up.
            canvas.document.onSelectedClick = { [weak self] index, point in
                guard let self, index == self.requested else { return }
                self.queuedClick = point
                self.deliverClickIfReady()
            }
        }
        canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
        canvasShows.start()
        // Scrolling and Ctrl+scroll zoom over the editor go straight to the canvas, except Ctrl+scroll
        // over an open CropEditor's photo box, which zooms the photo inside its frame via the edit bar bridge.
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window, let browser = self.browser else { return event }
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
            guard let self, event.window === self.window, let browser = self.browser else { return event }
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
        report("Rendering previews…")
        banner.onRetry = { [weak self] in self?.tryAgain() }
        banner.onClose = { [weak self] in self?.window.performClose(nil) }
        guard let service else { return openBook() }
        attach(service)
        do {
            try service.start()
            greetService()
        } catch { report(error.localizedDescription) }
    }

    func showItems(_ items: [SheetItem]) {
        canvas.document.sheets = items
        sidebar.sync()
        window.contentView!.layoutSubtreeIfNeeded()
        canvas.updateDocumentLayout(preservingViewport: false)
    }

    func report(_ message: String) {
        statusBar.report(message)
        assetManager?.note(message)
        // The report may name a state the chrome shows: work in flight, a new spread, a new revision.
        refreshChrome()
        fputs(message + "\n", stderr)
    }

    private func deliverClickIfReady() {
        guard let point = queuedClick, pending == nil, active == requested,
              let browser, browser.alphaValue == 1 else { return }
        queuedClick = nil
        engine.click(browser, at: CGPoint(x: point.x * browser.bounds.width, y: point.y * browser.bounds.height))
    }

    @objc func resetZoomToFit() {
        if zoomsPresentation(.zoomFit) { return }
        canvas.resetZoomToFit()
        settleEditorZoom()
        placeBrowser()
        refreshChrome()
    }

    /// What the bars show of the canvas. The rest of what they show calls `chromeChanged`.
    private struct ViewportChrome: Equatable {
        let zoom, printZoom, minimum, maximum: Double
        let width: CGFloat?
        let approximate: Bool
        let sheets: Int

        @MainActor init(_ canvas: CanvasScrollView) {
            (zoom, printZoom) = (Double(canvas.magnification), canvas.printZoom)
            (minimum, maximum) = (Double(canvas.minMagnification), Double(canvas.maxMagnification))
            (width, approximate, sheets) = (canvas.sheetWidthMM, canvas.displayScale.approximate, canvas.document.sheets.count)
        }
    }
    private var viewportChrome: ViewportChrome?

    /// A scroll that moves the edited sheet entirely out of view selects the sheet at the viewport centre, but never
    /// right after a click (focusing a sheet moves the viewport too).
    private func viewportChanged() {
        placeBrowser()
        editBar.availableWidth = canvas.frame.width - 24
        // Not with every step of a scroll: setting the toolbar's items lays it out again, which costs more than the scroll.
        let shown = ViewportChrome(canvas)
        if shown != viewportChrome {
            viewportChrome = shown
            refreshChrome()
        }
        guard !sidebar.busy else { return }
        settling?.cancel()
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.canvas.document.isAnimatingScroll, ProcessInfo.processInfo.systemUptime - self.lastSelection > 0.4 else { return }
            let visible = self.canvas.documentVisibleRect
            let frames = self.canvas.document.sheetFrames
            if frames.indices.contains(self.requested), frames[self.requested].intersects(visible) { return }
            guard let index = frames.firstIndex(where: { $0.minY <= visible.midY && $0.maxY >= visible.midY }) else { return }
            if index != self.requested { self.select(index) }
        }
        settling = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: task)
    }

    func cancelSettling() { settling?.cancel() }

    /// A panel changed its mode or size: lay the window out, keep the edited sheet in view, and let the live
    /// editor follow. The canvas's resize can carry the selected sheet out of the viewport, and the settle that
    /// follows a scroll would then select whichever sheet is at the centre: a panel change never selects.
    /// While the strip's edge is dragged the canvas stays where it was scrolled to, also when the edited sheet leaves it: jumping back
    /// to that sheet in the middle of a drag would lose the place.
    func panelsResized() {
        window.contentView?.layoutSubtreeIfNeeded()
        lastSelection = ProcessInfo.processInfo.systemUptime
        settling?.cancel()
        let frames = canvas.document.sheetFrames
        if assetStripBeforeDrag == nil, frames.indices.contains(requested), !frames[requested].intersects(canvas.documentVisibleRect) {
            _ = canvas.document.ensureRectVisible(frames[requested], padding: 10)
        }
        placeBrowser()
    }

    // MARK: - Editor handoff

    func select(_ index: Int) {
        settling?.cancel()
        lastSelection = ProcessInfo.processInfo.systemUptime
        if sidebar.busy || inspector.busy { return }
        if index != coordinator.requested {
            forgetQueued()
            abandonLayoutPreviewBatch()
            tileClock = TileClock(sheet: index)
            selectedSide = nil
        }
        let previous = coordinator.requested
        let effects = coordinator.select(index, sidebarBusy: sidebar.busy, layoutBusy: inspector.busy)
        if coordinator.requested == index {
            if canvas.document.selection != index { canvas.document.selection = index }
            sidebar.sync()
            showPageOutline()
        }
        perform(effects)
        // The inspector follows the selection: its state queries are reads, so they never block the handoff.
        if coordinator.requested != previous {
            refreshLayouts()
            refreshInspector()
        }
    }

    /// Takes the next step towards the requested state: finish the live sheet, run a queued edit (sidebar or
    /// layout switch), or open the requested sheet. Does nothing while a command is in flight; its reply
    /// calls this again.
    func advance() {
        // Before the first preview there is no place to open a sheet in; that preview calls this again.
        if editing != nil, coordinator.hasSheets, canvas.document.sheets.isEmpty { return }
        if sidebar.busy || inspector.busy { forgetQueued() }
        perform(coordinator.advance(sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
    }

    private func open(_ index: Int) {
        guard let base, canvas.document.sheetFrames.indices.contains(index) else {
            perform(coordinator.openFailed(index, message: "Cannot prepare the embedded editor.",
                                          sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
            return
        }
        swappedLiveSheet = nil
        sessionRevision = currentRevision
        clearZoomTransform()
        if page?.hasEnded == true { dropEditor() }
        let rect = expectedEditorFrame(for: index)
        if let container = editorContainer, let browser {
            prepareEditor(browser, container: container, rect: rect)
        } else {
            var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "sheet", value: String(index))]
            let channel = makePageChannel()
            guard let view = engine.makeEditorView(frame: NSRect(origin: .zero, size: rect.size), url: parts.url!.absoluteString,
                                                   renderURL: editing != nil ? BookPageServer.origin + "/" : previewURLs.first { !$0.isEmpty },
                                                   sites: editing?.sites.reachable, channel: channel, server: editing?.pages.editor) else {
                forgetQueued()
                perform(coordinator.openFailed(index, message: "Cannot create the embedded editor.",
                                              sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
                return
            }
            let container = EditorContainerView(frame: rect)
            view.frame = container.bounds
            setEditorVisible(view, false)
            container.addSubview(view)
            browser = view
            page = channel
            editorContainer = container
            prepareEditor(view, container: container, rect: rect)
        }
        report("Preparing spread \(index + 1)…")
        sendOpen(index)
    }

    /// Sends a command the coordinator waits for. `reply` gets its answer and the command it answers, unless the
    /// coordinator no longer waits for it.
    private func send<R: ServiceRequest>(
        _ operation: DocumentCoordinator.Operation, sheet: Int, _ request: R,
        reply: @escaping @MainActor (Result<R.Reply, ServiceFailure>, DocumentCoordinator.Command) -> Void) {
        guard let command = coordinator.beginCommand(operation, sheet: sheet) else { return }
        // These two finish or replace the page's editor, and reach it through the service: what the user did in it comes
        // first. No other command does (`session.ts`: an edit is refused while an editor is open).
        guard operation == .finish || operation == .open, let page else {
            return send(operation, command, request, reply: reply)
        }
        page.afterActions { [weak self] in
            // Not for a service that ended meanwhile: the command went with it.
            guard let self, self.pending == command.id else { return }
            self.send(operation, command, request, reply: reply)
        }
    }

    private func send<R: ServiceRequest>(
        _ operation: DocumentCoordinator.Operation, _ command: DocumentCoordinator.Command, _ request: R,
        reply: @escaping @MainActor (Result<R.Reply, ServiceFailure>, DocumentCoordinator.Command) -> Void) {
        let sheet = command.sheet
        started = ProcessInfo.processInfo.systemUptime
        inFlight = lossIfLost(operation, sheet: sheet, request)
        ask(request) { [weak self] result in
            // A request the service held when it ended may or may not have been carried out: what it was is kept for
            // the restart to compare the reopened book with.
            if case .failure(let failure) = result, failure.isServiceStop, let self {
                if let lost = self.inFlight, !self.lostRequests.contains(lost) { self.lostRequests.append(lost) }
                if operation == .finish { self.finishLostSheet = sheet }
                // The edits queued behind this command are dropped as its failure is taken in: noted first.
                if !self.waitingNoted {
                    self.waitingNoted = true
                    self.noteWaitingEdits(whileSending: operation)
                }
            }
            self?.inFlight = nil
            guard let command = self?.coordinator.acknowledgeReply(command.id) else { return }
            reply(result, command)
        }
    }

    /// The sidebar's edit, once nothing is in its way. The book revision it carries names the sheets its index
    /// means: it is refused if the book's manifests changed outside since.
    func sendSidebarEdit<R: ServiceRequest>(_ sheet: Int, _ request: R) where R.Reply == BookEdit {
        send(.sidebar, sheet: sheet, request) { [weak self] result, _ in
            self?.sidebar.receive(result)
            self?.advance()
        }
    }

    /// The Inspector's edit (a layout switch or a parameter), as `sendSidebarEdit` sends the sidebar's.
    func sendInspectorEdit<R: ServiceRequest>(_ operation: DocumentCoordinator.Operation, _ sheet: Int, _ request: R)
        where R.Reply == BookEdit {
        send(operation, sheet: sheet, request) { [weak self] result, _ in
            self?.inspector.receive(result)
            self?.advance()
        }
    }

    private func sendOpen(_ index: Int) {
        let opened = { [weak self] (succeeded: Bool, command: DocumentCoordinator.Command) in
            guard let self, succeeded else { return }
            let effects = self.coordinator.openSucceeded(command, sidebarBusy: self.sidebar.busy, layoutBusy: self.inspector.busy)
            self.perform(effects)
            let live = { [weak self] in
                guard let self else { return false }
                return !self.coordinator.isClosing && !self.sidebar.busy && !self.inspector.busy
                    && self.coordinator.active == command.sheet && self.coordinator.requested == command.sheet
            }
            if effects.isEmpty, live() {
                self.placeBrowser()
                self.matchSelectedPage()
                self.showPageOutline()
                // A new editor page holds the app's backups before it is shown, or a click replayed into it opens a
                // field that does not offer them.
                self.whenDraftsSeeded { [weak self] in
                    // The canvas scrolls to the sheet's preview, and the editor takes its place once it is there.
                    self?.canvas.document.whenScrollEnds {
                        guard let self, live() else { return }
                        // One that is only read is shown as its preview has it: the page would take edits.
                        guard !self.isReadOnly else {
                            self.report("This book is open for reading only.")
                            return self.refreshInspector()
                        }
                        if let browser = self.browser { self.setEditorVisible(browser, true) }
                        LaunchClock.note("live sheet")
                        self.startEditBar()
                        self.syncSelectionHint()
                        self.deliverClickIfReady()
                        self.deliverDropIfReady()
                        // The sheet is live: its layout and parameter state read at the revision the book has now —
                        // after a save, a sidebar edit, an inspector edit or an undo reopened it here.
                        self.refreshLayouts()
                        self.refreshInspector()
                    }
                }
            }
        }
        guard editing != nil else {
            return send(.open, sheet: index, OpenSheetRequest(sheet: index)) { [weak self] result, command in opened(self?.completed(command, result) != nil, command) }
        }
        // The page opens its sheet by itself, without the document service.
        guard let ids = sidebar.state?.ids, ids.indices.contains(index), let page, let command = coordinator.beginCommand(.open, sheet: index) else { return }
        started = ProcessInfo.processInfo.systemUptime
        page.afterActions { [weak self] in
            guard self?.pending == command.id else { return }
            page.send(PageAsksOpenSheet(spread: ids[index], page: self?.selectedSide?.rawValue), timeout: .seconds(60), mustGo: true) { [weak self] result in
                guard let self, let command = self.coordinator.acknowledgeReply(command.id) else { return }
                if case .failure = result, self.sidebar.state?.ids.contains(ids[index]) != true {
                    return self.perform(self.coordinator.openOvertaken(command, sidebarBusy: self.sidebar.busy, layoutBusy: self.inspector.busy))
                }
                opened(self.completed(command, result.mapError { ServiceFailure(message: $0.message) }) != nil, command)
            }
        }
    }
    /// The page of the editor is gone, and nothing can be read from it: the next sheet gets another one.
    private func dropEditor() {
        stopEditBar()
        closePageChannel()
        if let browser { engine.closeEditorView(browser) }
        editorContainer?.removeFromSuperview()
        (browser, editorContainer, draftsSeeded) = (nil, nil, nil)
    }

    private func sendFinish(_ index: Int) {
        if editing != nil { return finishPage(index) }
        send(.finish, sheet: index, FinishSheetRequest(sheet: index)) { [weak self] result, command in
            guard let self, let saved = self.completed(command, result) else { return }
            self.sidebar.accept(saved.sidebar)
            let index = command.sheet
            if self.coordinator.isClosing {
                // The page forgot the text this save took; the app's copy follows before the window goes.
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.mirrorDraftsNow()
                    self.finishEndedUI()
                    self.perform(self.coordinator.finishSucceeded(command, sidebarBusy: self.sidebar.busy,
                                                                  layoutBusy: self.inspector.busy))
                }
                return
            }
            self.mirrorDrafts()
            if let preview = saved.preview, self.previewURLs.indices.contains(index) {
                self.finished(index, preview: preview, command: command)
            } else {
                self.finishEnded(command)
            }
        }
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
                _ = self.completed(command, Result<PageFinished, ServiceFailure>.failure(ServiceFailure(message: failure.message)))
                return
            case .failure: break
            }
            self.mirrorDrafts()
            self.finished(command.sheet, revision: revision, command: command)
        }
        guard let page, page.isConnected else { return ended(.success(PageFinished())) }
        page.afterActions { [weak self] in
            guard self?.pending == command.id else { return }
            page.send(PageAsksFinishEditing(), timeout: .seconds(30), mustGo: true, then: ended)
        }
    }

    /// The reply of an open or a finish; nil when it failed, which the coordinator is told.
    private func completed<Reply>(_ command: DocumentCoordinator.Command, _ result: Result<Reply, ServiceFailure>) -> Reply? {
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
            }
            perform(coordinator.fail(command, message: failure.message, sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
            return nil
        }
    }

    func perform(_ effects: [DocumentCoordinator.Effect]) {
        for effect in effects {
            switch effect {
            case .report(let message):
                report(message)
            case .failSidebar(let message):
                sidebar.abandon(message)
            case .failBookChange(let message):
                abandonBookChanges(message)
            case .failLayoutSwitch(let message):
                inspector.abandon(message)
            case .openSheet(let index):
                open(index)
            case .finishSheet(let index):
                sendFinish(index)
            case .requestSidebarEdit:
                sidebar.sendEdit()
            case .requestLayoutSwitch:
                inspector.sendEdit()
            case .requestBookChange:
                sendBookChange()
            case .cancelClose:
                cancelShutdown()
            case .stopService:
                stopServiceForShutdown()
            }
        }
    }

    /// Takes in what a reply or an event says about the book, before anything else it means: the jobs' facts, the
    /// strip's state (it rides every reply that can follow a book change) and the sheet's layouts and parameters.
    private func apply(_ news: BookNews) {
        jobs.note(revision: news.revision ?? news.previews?.lazy.compactMap(ServiceURL.revision).first, info: news.info)
        showSheetWidth()
        // The strip of a book that the app edits is the app's own.
        if let next = news.assets, editing == nil { apply(assets: next) }
        // Only the sheet the user is on is worth applying: a query for a sheet navigated away from is stale.
        guard let sheet = news.sheet, sheet == requested else { return }
        if let layouts = news.layouts { inspector.applyLayouts(layouts, for: sheet) }
        // The sidebar's Book settings section reads the document sections of the same state.
        if let state = news.inspector.map({ InspectorForm($0) }) {
            inspector.applyInspector(state, for: sheet)
            sidebar.applyBookSettings(state)
        }
    }

    func showSheetWidth() {
        if let mm = jobs.info?.sheetWidthMM, canvas.sheetWidthMM != CGFloat(mm) { canvas.sheetWidthMM = CGFloat(mm) }
    }

    func apply(assets next: AssetState) {
        assets = next
        assetStrip.apply(next)
        assetManager?.refresh()
        showImported()
        askForPhotosAccessIfNeeded(next)
        inspector?.refreshPhotoChoices()
    }

    /// For checks: what the service told of the book by itself, each time "load" or the sheets it draws again.
    var changesHeard: [Any] = []

    func receive(_ event: ServiceEvent) {
        switch event {
        case .bookChanged(let change):
            if BookJobs.automated { changesHeard.append(change.building == true ? "load" : change.redraw.map { $0 as Any } ?? change.error ?? "all") }
            // Before the window has the book: its first previews are to be of this one.
            guard sidebar.state != nil else {
                if change.previews != nil { changeBeforeOpen = change }
                return
            }
            apply(change.news)
            bookChanged(change)
        case .previewProgress(let progress): jobs.previewProgress(progress)
        // Only of a book that the app edits.
        case .photoFacts: break
        case .exportProgress(let progress): jobs.exportProgress(progress)
        }
    }

    /// Shows a book that the app edits. One that cannot be drawn, because its template does not compile, is tried again after each change.
    private func openBook() {
        guard let editing else { return }
        opening = Task { [weak self] in
            var changes = editing.session.updates.makeAsyncIterator()
            _ = await changes.next()
            while !Task.isCancelled {
                do {
                    try await editing.drawings.open()
                    let sheets = try? await editing.panels.sheets(), snapshot = await editing.session.current.snapshot
                    guard let self, !Task.isCancelled, !self.coordinator.isClosing, let drawing = editing.panels.drawing else { return }
                    self.startFailure = nil
                    self.sidebar.list.bookSettings.book = snapshot.bookID ?? snapshot.folder.path
                    var info = sheets?.info ?? BookInfo(title: snapshot.folder.deletingPathExtension().lastPathComponent, hasCover: false)
                    info.draftKey = PageBook.viewKey(snapshot)
                    self.apply(BookNews(revision: drawing.id, info: info))
                    self.showAssets()
                    let state = sheets?.state ?? SidebarState(ids: [], movable: [], swappable: [], canUndo: false, canRedo: false)
                    self.opened(OpenedBook(book: snapshot.folder.path, url: EditorPage.url, cookieName: "", previews: [], sidebar: state, revision: drawing.id, history: BookHistory(canUndo: false, canRedo: false), info: info), sheets)
                    return
                } catch is CancellationError { return } catch {
                    guard let self, !Task.isCancelled, !self.coordinator.isClosing else { return }
                    if self.startFailure != error.localizedDescription { self.startFailed(error.localizedDescription) }
                }
                guard await changes.next() != nil else { return }
            }
        }
    }

    /// Agrees on the protocol version with the service, then has it open the book.
    func greetService(restarting: Bool = false) {
        guard let service else { return }
        let generation = serviceGeneration
        // With the Photos library's status as it is now: a service that replaces a dead one learns it here too.
        let greeting = service.photos?.hello(protocolVersion: ServiceProtocol.version, hiddenPages: service.hostsHiddenPages)
            ?? HelloRequest(protocolVersion: ServiceProtocol.version, hiddenPages: service.hostsHiddenPages)
        // A service started over fails to start as a reopen fails: the window offers to try again, it does not quit.
        let failed = { [weak self] (message: String, serviceEnded: Bool) in
            guard let self, generation == self.serviceGeneration else { return }
            if restarting {
                // A service that ends while it opens the book is a death like any other: its end is counted
                // (`serviceEnded`), not taken for a book that cannot be opened.
                if !serviceEnded { self.restartFailed(message) }
            } else {
                self.startFailed(message)
            }
        }
        service.send(greeting) { [weak self] result in
            guard let self, generation == self.serviceGeneration else { return }
            switch result {
            case .failure(let failure): failed(failure.message, failure.isServiceStop)
            case .success(let hello):
                guard hello.protocolVersion == ServiceProtocol.version else {
                    failed("ImageFlow and its document service do not match: the service speaks protocol version "
                        + "\(hello.protocolVersion) and the app version \(ServiceProtocol.version). "
                        + "Install ImageFlow again, or rebuild it.", false)
                    return
                }
                service.pages?.printFolder = hello.printFolder
                service.photos?.helloAnswered()
                let answered = { [weak self] (result: Result<OpenedBook, ServiceFailure>) in
                    guard let self, generation == self.serviceGeneration else { return }
                    switch result {
                    case .failure(let failure): failed(failure.message, failure.isServiceStop)
                    case .success(let book): if restarting { self.reopened(book) } else { self.opened(book) }
                    }
                }
                self.ask(OpenBookRequest(), then: answered)
            }
        }
    }

    /// `sheets`: where the app edits the book, unless it knows nothing of the template yet.
    private func opened(_ book: OpenedBook, _ sheets: ShownSheets? = nil) {
        var previews = book.previews, state = book.sidebar
        if let change = changeBeforeOpen, let newer = change.previews, let sheets = change.sidebar {
            apply(change.news)
            (previews, state) = (newer, sheets)
        }
        changeBeforeOpen = nil
        supervisor.opened()
        loadDrafts(for: book)
        base = URL(string: book.url)
        cookieName = book.cookieName.isEmpty ? nil : book.cookieName
        coordinator.serviceReady()
        if editing == nil { sidebar.accept(state) } else { showFirst(sheets, book) }
        coordinator.hasSheets = sidebar.state?.ids.isEmpty == false
        showEmptyBook()
        guard coordinator.hasSheets else {
            previewURLs = []
            return report("This book has no spreads yet.")
        }
        // A book opens on its first spread, as Electron's does, the cover being one click above it.
        if coordinator.requested == 0, sidebar.state?.ids.first == ".cover", (sidebar.state?.ids.count ?? 0) > 1 {
            coordinator.setRequested(1)
        }
        if canvas.document.sheets.isEmpty { return editing == nil ? beginPreviewPass(previews, first: coordinator.requested) : drawFirstPreviews() }
        previewURLs = previews
        currentRevision = previews.lazy.compactMap(ServiceURL.revision).first
        select(coordinator.requested)
    }

    /// The book changed outside the app and the service loads it again (`bookChanged`). The page in the live
    /// editor follows by itself, so the live sheet stays unless its sheet moved or went.
    ///
    /// Only the sheets it draws differently are drawn again (`redraw`), and only a change on the disk is said to be one (`fromDisk`): pictures
    /// that come, and a Lightroom or Photos library that answers, load the book again as it was.
    func bookChanged(_ change: BookChanged) {
        coordinator.bookLoading = change.building == true
        if let error = change.error {
            report(error)
            NSSound.beep()
            return
        }
        if change.building == true {
            if change.fromDisk == true { report("Reading the changed book…") }
            return
        }
        guard !coordinator.isClosing, let next = change.sidebar, let previous = sidebar.state, let urls = change.previews,
              !next.ids.isEmpty, urls.count == next.ids.count else { return }
        let moved = previous.ids != next.ids, shown = !canvas.document.sheets.isEmpty
        arrange(next, dirty: change.redraw.map(Set.init))
        coordinator.bookLoaded()
        previewURLs = urls
        currentRevision = change.revision ?? currentRevision
        // Without a first preview yet, the pass that draws it is not begun again: a Lightroom or Photos library that answers
        // loads the book again a moment after it opened, mostly as it was.
        if shown { drawOutdatedPreviews() } else if previewTask != nil, !moved { changedBeforeShown = true }
        else { beginPreviewPass(urls, first: requested) }
        if change.fromDisk == true { report("Loaded the book as it changed on disk.") }
        refreshLayouts()
        refreshInspector()
        advance()
    }

    /// Shows other sheets in the sidebar and on the canvas. One that stays keeps its preview, wherever it is now, and a live editor its sheet; one that is new gets a placeholder.
    /// `dirty`: the sheets to draw again, nil for all. `placeholder`: how large one is, also in a canvas that is still empty; else as the first sheet there.
    func arrange(_ next: SidebarState, dirty: Set<String>?, placeholder: CGSize? = nil, animated: Bool = false) {
        let ids = sidebar.state?.ids ?? [], sheets = canvas.document.sheets
        let place = { (index: Int) in ids.indices.contains(index) ? next.ids.firstIndex(of: ids[index]) : nil }
        let moved = ids != next.ids
        coordinator.hasSheets = !next.ids.isEmpty
        if moved {
            forgetQueued()
            captureTask?.cancel()
            // As the page does for a selected sheet that is gone: the sheet now in its place.
            coordinator.sheetsChanged(selected: place(requested) ?? max(0, min(requested, next.ids.count - 1)), place: place)
        }
        let old = Dictionary(zip(ids, sheets), uniquingKeysWith: { first, _ in first })
        sidebar.bookChanged(next, dirty: dirty)
        guard moved || placeholder != nil, let size = placeholder ?? sheets.first?.pixelSize else { return }
        if sheets.count != next.ids.count { canvas.document.selection = -1 }
        showItems(next.ids.enumerated().map { index, id in old[id] ?? SheetItem(url: previewFile(index), placeholderSize: size) })
        canvas.document.selection = requested
        if animated { canvas.document.animateReorder(from: sheets.map(\.id)) }
        sidebar.sync()
        placeBrowser()
    }

    /// The live sheet was saved. A save changes the book's revision for every sheet, so only a sheet edited in this
    /// session (or one still without a preview) is captured; the others keep their preview.
    private func finished(_ index: Int, preview: String, command: DocumentCoordinator.Command) {
        let revision = ServiceURL.revision(preview)
        let edited = preview != previewURLs[index] && (revision == nil || revision != sessionRevision)
        if let revision { currentRevision = revision }
        previewURLs[index] = preview
        capture(index, edited: edited, revision: revision, spread: ServiceURL.spread(preview), preview: preview, command: command)
    }

    private func finished(_ index: Int, revision: String?, command: DocumentCoordinator.Command) {
        guard let ids = sidebar.state?.ids, ids.indices.contains(index), previewURLs.indices.contains(index), canvas.document.sheets.indices.contains(index) else { return finishEnded(command) }
        capture(index, edited: sidebar.dirtyIDs.contains(ids[index]), revision: revision, spread: ids[index], preview: previewURLs[index], command: command)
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
        captureTask = Task { @MainActor [weak self] in
            defer { self?.captureTask = nil }
            guard let self else { return }
            var cancelled = false
            do {
                let places = spread.flatMap { self.livePlaces[$0] }
                let live = try await LiveSheetSnapshot.capture(browser, engine: self.engine, revision: revision, spread: spread)
                try Task.checkCancellation()
                guard !self.coordinator.isClosing else { cancelled = true; return }
                // A preview with its pictures that a pass installed meanwhile is better than a capture without them.
                if live.pictures != .drawing || self.sidebar.isPreviewOwed(index) {
                    let file = self.previewFile(index)
                    try live.png.write(to: file, options: .atomic)
                    places?.keep(with: file)
                    self.capturedSheet = index
                    let item = SheetItem(url: file)
                    await self.prepareReplacement(item, at: index)
                    try Task.checkCancellation()
                    guard !self.coordinator.isClosing else { cancelled = true; return }
                    self.canvas.document.sheets[index] = item
                    self.note(live.pictures, of: index)
                    if live.pictures != .drawing { self.sidebar.previewReady(index) } else { self.sidebar.sync() }
                    self.canvas.document.displayIfNeeded()
                }
                // Keep the capture for the next launch, under the new content revision. Strictly off the
                // handoff path: the summary POST, the resize and the disk write must never delay the next
                // sheet, so the handoff completes without waiting for them.
                // Not under a book that is older than the picture.
                if live.pictures == .drawn, self.changesToShow.isEmpty { self.storeInCache(live.png, places: places, index: index, previewURL: preview) }
            } catch {
                if !Task.isCancelled && !self.coordinator.isClosing {
                    fputs("Live preview of spread \(index + 1) failed: \(error.localizedDescription)\n", stderr)
                }
                cancelled = Task.isCancelled || self.coordinator.isClosing
            }
            fputs("preview spread \(index + 1): \(Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) ms\n", stderr)
            guard !cancelled, !self.coordinator.isClosing else { return }
            if self.sidebar.isPreviewOwed(index) { self.drawOwedPictures(index) }
            self.finishEndedUI()
            self.perform(self.coordinator.completeCapture(sidebarBusy: self.sidebar.busy, layoutBusy: self.inspector.busy))
        }
    }

    func hideEditor() {
        swappedLiveSheet = nil
        guard let browser else { return }
        setEditorVisible(browser, false)
        applyEditBar()
    }

    private func finishEndedUI() {
        stopEditBar()
        clearZoomTransform()
        hideEditor()
        if !sidebar.hasFocus { window.makeFirstResponder(canvas) }
    }

    private func finishEnded(_ command: DocumentCoordinator.Command) {
        finishEndedUI()
        perform(coordinator.finishSucceeded(command, sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
    }

    // MARK: - Asset strip

    /// Hides the strip, or brings a hidden one back in its last visible mode.
    @objc func toggleAssetStrip() {
        setAssetsMode(assetsMode == .hidden ? assetsLastVisibleMode : .hidden)
    }

    @objc func chooseAssetsMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PanelMode(rawValue: raw) else { return }
        setAssetsMode(mode)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // While the service starts over, or once the window has given up on it, nothing that changes the book runs.
        if !acceptsEdits, let action = menuItem.action, [
            #selector(runImportPanel), #selector(importFromPhotos), #selector(importSelectedFromLightroom),
            #selector(retrySources), #selector(locateMissingAssets), #selector(locateChosenAsset), #selector(toggleCopiesImports),
            #selector(copyChosenIntoBook), #selector(copyAllIntoBook),
        ].contains(action) { return false }
        if let offered = offersPresentation(menuItem) { return offered }
        if menuItem.action == #selector(toggleCopiesImports) {
            menuItem.state = assets?.importPolicy == "link" ? .off : .on
            return editing != nil && assets != nil
        }
        if menuItem.action == #selector(copyChosenIntoBook) { return canCopyChosen && editing?.copying == nil }
        if menuItem.action == #selector(copyAllIntoBook) { return !question(of: nil).keys.isEmpty && editing?.copying == nil }
        if menuItem.action == #selector(exportContentPDF) { return jobs.canExport(cover: false) }
        if menuItem.action == #selector(exportCoverPDF) { return jobs.canExport(cover: true) }
        if menuItem.action == #selector(exportProofPDF) { return jobs.canExportProof }
        if menuItem.action == #selector(runSpreadCommand(_:)) { return canRun(menuItem.representedObject as? String ?? "") }
        if menuItem.action == #selector(checkBook) { return coordinator.ready && !coordinator.isFailed && !coordinator.isClosing }
        if menuItem.action == #selector(toggleAssetStrip) { menuItem.title = assetsVisible ? "Hide Assets" : "Show Assets" }
        if menuItem.action == #selector(toggleFocusMode) { menuItem.state = isFocusMode ? .on : .off }
        if menuItem.action == #selector(chooseAssetsMode(_:)) {
            menuItem.state = menuItem.representedObject as? String == assetsMode.rawValue ? .on : .off
        }
        // The Assets menu's repair items, enabled as the book's sources are: Retry and Locate Folder… need a
        // source that is not available; Locate… needs the strip's one selection to be one its provider offers.
        if menuItem.action == #selector(retrySources) || menuItem.action == #selector(locateMissingAssets) {
            guard let state = assets else { return false }
            return state.photos.contains { $0.sourceState != nil && $0.sourceState != "available" }
                || state.texts.contains { $0.sourceState != nil && $0.sourceState != "available" }
                || state.fileList.contains { $0.sourceState != nil && $0.sourceState != "available" }
        }
        if menuItem.action == #selector(locateChosenAsset) {
            guard let state = assets else { return false }
            let selected = assetStrip.selectedIDs
            guard selected.count == 1 else { return false }
            if let photo = state.photos.first(where: { $0.id == selected[0] }) {
                guard photo.sourceState != nil, photo.sourceState != "available" else { return false }
                return (photo.repairs ?? ["locate", "locate-folder"]).contains("locate")
            }
            if let text = state.texts.first(where: { $0.id == selected[0] }) {
                guard text.sourceState != nil, text.sourceState != "available" else { return false }
                return (text.repairs ?? ["locate", "locate-folder"]).contains("locate")
            }
            if let file = state.fileList.first(where: { $0.id == selected[0] }) {
                guard file.sourceState != nil, file.sourceState != "available" else { return false }
                return (file.repairs ?? ["locate", "locate-folder"]).contains("locate")
            }
            return false
        }
        return true
    }

    func restoreAssetsMode() {
        if let saved = PanelPreferences.mode("assets"), saved != assetsMode { setAssetsMode(saved) }
    }

    /// Shows the strip in `mode`: its full height with the control bar, one row of small tiles, or nothing.
    /// Only the canvas gives up the room for it.
    func setAssetsMode(_ mode: PanelMode) {
        if mode != .hidden { assetsLastVisibleMode = mode }
        assetsMode = mode
        assetStrip.isHidden = mode == .hidden
        assetStrip.compact = mode == .compact
        placeAssetStrip()
        // The strip's tiles may hold keyboard focus; collapsing hands it back to the canvas.
        if mode == .hidden, let responder = window.firstResponder as? NSView, responder.isDescendant(of: assetStrip) {
            window.makeFirstResponder(canvas)
        }
        PanelPreferences.save("assets", mode: mode)
        panelsResized()
        refreshChrome()
    }

    /// A drag of the strip's top edge to `extent` above the column's bottom: the strip follows it down to its least height, and
    /// then snaps to the compact row and to nothing (`PanelMode.dragged`). One that ends there leaves the height as it was, for
    /// when the strip is expanded again.
    private func assetStripDragged(to extent: CGFloat, ended: Bool) {
        let (mode, height) = PanelMode.dragged(extent: extent, minimum: AssetStripView.minimumHeight, compact: AssetStripView.compactHeight)
        let before = assetStripBeforeDrag ?? assetStrip.viewOptions.height.map { CGFloat($0) } ?? AssetStripView.stripHeight
        assetStripBeforeDrag = before
        defer { if ended { assetStripBeforeDrag = nil } }
        if mode == .expanded { assetStrip.setPanelHeight(min(height, canvasColumn.bounds.height / 2), isOver: ended) }
        if mode != assetsMode { setAssetsMode(mode) }
        if mode != .expanded, ended { assetStrip.setPanelHeight(before, isOver: true) }
    }

    /// Asks the document service for the strip's state without disturbing the editor or the command in
    /// flight; the reply refreshes the strip in `apply`. A query that fails leaves the strip's last state: a dead
    /// service reports itself through `onStop`.
    func refreshAssets() {
        if editing != nil { return showAssets() }
        callService(GetAssetsRequest()) { _ in }
    }

    /// A drop the React editor took queues its own save (api.saveProject through the editor bridge), so the book the
    /// document service holds catches up only once that save settles. The page says when it has (`saved`); an earlier save
    /// may come first, so the strip is read again after each until the asset's placement has changed. A drop that changed
    /// nothing saves nothing, and is forgotten after a while.
    func refreshAssetsAfterDrop(kind: AssetKind, id: String, since before: AssetState?) {
        awaitedPlacement = AwaitedPlacement(kind: kind, id: id, before: Self.placement(kind: kind, id: id, in: before),
                                            until: ProcessInfo.processInfo.systemUptime + 30)
    }

    /// The page did not say whether it took a drop: it went, or hung. It may have, and may have saved it or be about to.
    func lookForLostDrop(kind: AssetKind, id: String, since before: AssetState?) {
        refreshAssetsAfterDrop(kind: kind, id: id, since: before)
        // Now too: the next page may have connected before this was known.
        readAssetsAgain()
    }

    private struct AwaitedPlacement {
        let kind: AssetKind
        let id: String
        let before: Placement?
        let until: TimeInterval
    }

    private func pageSaved() {
        guard let awaited = awaitedPlacement else { return }
        guard ProcessInfo.processInfo.systemUptime < awaited.until else { awaitedPlacement = nil; return }
        readAwaitedPlacement()
    }

    private func readAwaitedPlacement() {
        // There a drop is an edit like any other, after which the strip is made anew.
        if editing != nil { return awaitedPlacement = nil }
        callService(GetAssetsRequest()) { [weak self] _ in
            guard let self, let now = self.awaitedPlacement else { return }
            if Self.placement(kind: now.kind, id: now.id, in: self.assets) != now.before { self.awaitedPlacement = nil }
        }
    }

    /// A page that went may have saved without saying so, and the save may still be running: the assets are read now, and,
    /// while a dropped asset's placement is still to show, a few times more.
    private func readAssetsAgain() {
        refreshAssets()
        guard awaitedPlacement != nil else { return }
        Task { @MainActor [weak self] in
            for delay in [300, 450, 700, 1000, 1200, 1200] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, self.awaitedPlacement != nil, !self.coordinator.isClosing, !self.coordinator.isFailed else { return }
                self.readAwaitedPlacement()
            }
        }
    }

    /// An asset's placement as one comparable value: its usage label and whether it is placed at all.
    private struct Placement: Equatable {
        let usage: String
        let unused: Bool
    }

    private static func placement(kind: AssetKind, id: String, in state: AssetState?) -> Placement? {
        switch kind {
        case .photo: state?.photos.first { $0.id == id }.map { Placement(usage: $0.usage, unused: $0.unused) }
        case .text: state?.texts.first { $0.id == id }.map { Placement(usage: $0.usage, unused: $0.unused) }
        case .file: state?.files?.first { $0.id == id }.map { Placement(usage: $0.usage, unused: $0.unused) }
        }
    }

    // MARK: - Layout picker

    /// Asks the document service for the selected sheet's layout state without disturbing the editor or the
    /// command in flight; the reply refreshes the picker in `apply`.
    func refreshLayouts() {
        if sidebar.state?.ids.isEmpty == true { return inspector.showNoSheet() }
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return }
        if editing != nil { return showLayouts(of: ids[requested]) }
        callService(GetLayoutsRequest(sheet: requested)) { _ in }
    }

    /// Asks the document service for the selected sheet's parameter state, as `refreshLayouts` asks for the layouts.
    func refreshInspector() {
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return }
        if editing != nil { return showInspector(of: ids[requested]) }
        callService(GetInspectorRequest(sheet: requested)) { _ in }
    }

    /// Asks the document service for the selected photo's inspector state: its box identity comes from the crop
    /// editor's edit bar (spread, page, box, attached marked edits). The reply's `selectedPhoto` refreshes the
    /// selected-photo section in `InspectorController.applyInspector`.
    func refreshSelectedPhoto(spread: String, page: String?, box: String, attached: [String]) {
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return }
        if editing != nil { return showInspector(of: spread) }
        callService(GetInspectorRequest(sheet: requested, page: page, spread: spread, box: box, attached: attached)) { _ in }
    }

    /// Renders the layout previews of the sheet the picker shows: one batch page, every choice's tile. The
    /// newest state supersedes any batch still rendering; the decode runs off the main thread and its tiles
    /// paint without reloading the picker.
    ///
    /// The tiles of a sheet the user has just chosen come at once, before the previews of other sheets, and without the pictures that the
    /// template would have to draw for them (`<RenderedImage>`: a map from network tiles takes seconds). Once nothing else is
    /// going on, they are drawn again with these; by then the editor has mostly drawn the sheet's own.
    func renderLayoutPreviews(_ state: LayoutsState, sheet: Int) {
        layoutRenderGeneration += 1
        let token = layoutRenderGeneration
        let key = state.previewKey
        renderingLayoutKey = key
        // After an edit there is no choice of a sheet to count from.
        let isChosen = tileClock.map { !$0.isDone } ?? false
        if LayoutPreviewCache.shared.cached(for: key) == nil {
            if !isChosen { tileClock = TileClock(sheet: sheet) }
            tileClock?.mark("asked")
        }
        layoutRenderTask?.cancel()
        // The batch this one replaces holds the previews up no more: this one may itself wait for them.
        layoutPreviewBusy = false
        layoutRenderTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if token == self.layoutRenderGeneration {
                    self.layoutRenderTask = nil
                    self.layoutPreviewBusy = false
                    self.renderingLayoutKey = nil
                }
            }
            do {
                let cache = LayoutPreviewCache.shared
                if cache.cached(for: key) == nil {
                    // Not after every key press.
                    if !isChosen { try await self.waitUntilQuiet(on: sheet, afterPreviews: false) }
                    try Task.checkCancellation()
                    self.layoutPreviewBusy = true
                    self.tileClock?.mark("begun")
                    try await self.drawLayoutPreviews(state, waitForPictures: false)
                    self.layoutPreviewBusy = false
                }
                if cache.isOwed(key) {
                    try await self.waitUntilQuiet(on: sheet, afterPreviews: true)
                    try await self.drawLayoutPreviews(state, waitForPictures: true)
                }
            } catch {
                if !(error is CancellationError) && !Task.isCancelled && !self.coordinator.isClosing {
                    fputs("Layout previews failed: \(error.localizedDescription)\n", stderr)
                }
            }
        }
    }

    /// Draws one batch and shows it. A batch the picker has already moved past (the user switched sheets) is ignored there; the
    /// marked text targets it reported refresh the On-this-spread list beside the tiles.
    private func drawLayoutPreviews(_ state: LayoutsState, waitForPictures: Bool) async throws {
        let batch = try await renderLayoutBatch(state.batchRenderURL, waitForPictures: waitForPictures)
        try Task.checkCancellation()
        tileClock?.mark("pictured")
        let images: [String: CGImage]
        if let decoded = batch.images {
            images = LayoutPreviewCache.shared.storeImages(decoded, for: state.previewKey, isOwed: batch.isOwed && !waitForPictures)
        } else {
            images = await LayoutPreviewCache.shared.decodeAndStore(batch.pngs, for: state.previewKey, isOwed: batch.isOwed && !waitForPictures)
        }
        try Task.checkCancellation()
        inspector.receiveLayoutTargets(batch.targets, for: state.previewKey)
        inspector.layoutPicker.applyImages(images, for: state.previewKey)
        tileClock?.finish(cached: false, page: batch.times)
    }

    /// Returns when the book has settled on this sheet and nothing is being opened, saved or typed for a moment, so that drawing
    /// maps for the tiles never competes with a handoff or a key press (the same hold Electron's book view gives its previews).
    private func waitUntilQuiet(on sheet: Int, afterPreviews: Bool) async throws {
        var quietSince: TimeInterval?
        while true {
            try Task.checkCancellation()
            if coordinator.isClosing || requested != sheet { throw CancellationError() }
            let now = ProcessInfo.processInfo.systemUptime
            let idle = pending == nil && !(afterPreviews && previewTask != nil) && active == requested
                && editBarState.kind == .none && !sidebar.busy && !inspector.busy
            if idle {
                if quietSince == nil { quietSince = now }
                if now - (quietSince ?? now) >= 0.5 { return }
            } else {
                quietSince = nil
            }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    /// One batch page through the picker's own preview renderer, created on demand and shared by every batch.
    /// A shutdown between creation and use closes the fresh renderer instead of leaking it.
    private func renderLayoutBatch(_ url: String, waitForPictures: Bool) async throws -> PreviewBatchResult {
        try Task.checkCancellation()
        guard !coordinator.isClosing, let source = previewSource() else {
            throw CancellationError()
        }
        if let renderer = layoutPreviewRenderer {
            return try await renderer.pngBatch(url: url, tilePixelWidth: Self.layoutTilePixelWidth, waitForPictures: waitForPictures)
        }
        let renderer = try await engine.makePreviewRenderer(window: window, source: source)
        if Task.isCancelled || coordinator.isClosing {
            await renderer.close()
            throw CancellationError()
        }
        layoutPreviewRenderer = renderer
        // Picturing them takes the graphics process a tenth of a second, which the sheet that is being opened would wait for.
        renderer.beforePictured = { [weak self] in
            let end = ProcessInfo.processInfo.systemUptime + 0.4
            while let self, self.pending != nil || self.active != self.requested, !Task.isCancelled, ProcessInfo.processInfo.systemUptime < end { try? await Task.sleep(for: .milliseconds(8)) }
        }
        return try await renderer.pngBatch(url: url, tilePixelWidth: Self.layoutTilePixelWidth, waitForPictures: waitForPictures)
    }

    /// Abandons the batch being drawn, if there is one. Its page stays for the next one: loading a page takes longer than what is left of a batch, and one
    /// that waits for maps is told to stop (`pngBatch`).
    private func abandonLayoutPreviewBatch() {
        layoutRenderGeneration += 1
        layoutRenderTask?.cancel()
        layoutRenderTask = nil
        layoutPreviewBusy = false
        renderingLayoutKey = nil
    }

    /// Closes the picker's preview renderer, if it ever needed one. Fire-and-forget on purpose: both engines'
    /// renderers stop their in-flight work without waiting, so nothing the shutdown waits on can hang here.
    func closeLayoutPreviewRenderer() {
        layoutRenderGeneration += 1
        layoutRenderTask?.cancel()
        layoutRenderTask = nil
        layoutPreviewBusy = false
        renderingLayoutKey = nil
        guard let renderer = layoutPreviewRenderer else { return }
        layoutPreviewRenderer = nil
        Task { @MainActor in await renderer.close() }
    }

    /// The editor viewport's CSS point under a screen point, when the pointer is over the live editor: the
    /// browser must be at least half-opaque (it sits at 0.01 while it prepares a sheet) and the point inside
    /// it. CSS y grows from the top, so an unflipped view's AppKit y, measured from the bottom, flips.
    func pointInEditor(_ inWindow: NSPoint) -> NSPoint? {
        guard let browser, browser.alphaValue >= 0.5 else { return nil }
        let inView = browser.convert(inWindow, from: nil)
        guard browser.bounds.contains(inView) else { return nil }
        return NSPoint(x: inView.x, y: browser.isFlipped ? inView.y : browser.bounds.height - inView.y)
    }

    // MARK: - Shutdown

    private var shutdownState = 0
    /// Each orderly shutdown attempt gets a number; waiters from a cancelled attempt (a rejected save emits
    /// `.cancelClose`) must not complete — or time out — a later one.
    private var shutdownGeneration = 0
    private var previewShutdownDone = false
    private var drainDone = false

    /// Lets previews stop, finishes the active editor and drains queued edits before closing the document service.
    func shouldTerminate() -> NSApplication.TerminateReply {
        if shutdownState == 2 { return .terminateNow }
        if shutdownState == 1 { return .terminateCancel }
        shutdownState = 1
        beginShutdown()
        return .terminateCancel
    }

    /// The close button runs the same orderly drain as Quit: the window stays on screen until saving
    /// completes, and the finished shutdown terminates the app (which closes the window with it).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window, !isDocumentWindow else { return true }
        _ = shouldTerminate()
        return false
    }

    /// A rejected save during close abandons it; waiters started by the abandoned attempt become stale.
    private func cancelShutdown() {
        shutdownGeneration += 1
        shutdownState = 0
        applyEditBar()
        window.makeKeyAndOrderFront(nil)
    }

    private func beginShutdown() {
        // A question for the user waits for no one once the window is closing.
        trustQuestion.dismiss()
        // A restart that has not started its service never will; one that has is stopped with the rest below.
        restartTask?.cancel()
        shutdownGeneration += 1
        let token = shutdownGeneration
        previewShutdownDone = false
        drainDone = false
        settling?.cancel()
        settling = nil
        forgetQueued()
        let preview = previewTask
        preview?.cancel()
        captureTask?.cancel()
        captureTask = nil
        closeLayoutPreviewRenderer()
        let effects = coordinator.beginClosing(sidebarBusy: sidebar.busy, layoutBusy: inspector.busy)
        applyEditBar()
        perform(effects)
        if let preview {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let finished = await TaskTimeout.wait(preview, timeout: .seconds(5))
                // A shutdown cancelled while we waited must not speak for a later one.
                guard token == self.shutdownGeneration else { return }
                if !finished { fputs("The preview pass did not stop before quitting.\n", stderr) }
                self.previewShutdownDone = true
                self.finishShutdownIfReady()
            }
        } else {
            previewShutdownDone = true
        }
        finishShutdownIfReady()
    }

    private func stopServiceForShutdown() {
        drainDone = true
        finishShutdownIfReady()
    }

    private func finishShutdownIfReady() {
        guard shutdownState == 1, previewShutdownDone, drainDone else { return }
        shutdownState = 2
        closePageChannel()
        removeEventMonitors()
        captureTask?.cancel()
        captureTask = nil
        removeSessionCookie()
        restartTask?.cancel()
        service?.stop()
        // Leave shouldTerminate before asking AppKit to terminate again.
        Task { @MainActor in NSApp.terminate(nil) }
    }

    /// Why the service could not open the book, such as another session holding its writer lock.
    var startFailure: String?

    /// The service says why before it exits: show that instead of the exit itself. UI checks get no alert.
    private func startFailed(_ message: String) {
        startFailure = message
        report(message)
        guard !BookJobs.automated else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The book could not be opened."
        alert.informativeText = message
        alert.addButton(withTitle: isDocumentWindow ? "OK" : "Quit")
        alert.beginSheetModal(for: window) { [isDocumentWindow] _ in if !isDocumentWindow { NSApp.terminate(nil) } }
    }

    /// The service ended by itself (or its output did): a new one, or the reason there is none, in
    /// `BookWindowController+Restart.swift`.
    func serviceStopped(_ stopped: String) {
        serviceEnded(message: startFailure ?? stopped)
    }

    func close() {
        statusBar.end(of: self)
        bookPresentation?.end()
        trustQuestion.dismiss()
        restartTask?.cancel()
        previewTask?.cancel()
        captureTask?.cancel()
        closeLayoutPreviewRenderer()
        removeEventMonitors()
        removeSessionCookie()
        service?.stop()
    }

    /// The document of the window is closed, and the app goes on with others: ends what belongs to this window. The document has saved
    /// the book before.
    func closeWithDocument() {
        _ = coordinator.beginClosing(sidebarBusy: false)
        opening?.cancel()
        bookPresentation?.end()
        textEditors.end()
        assetManager?.close()
        jobs.end()
        check.close()
        canvasShows.end()
        editing?.end()
        previewsDue?.cancel()
        assetsDue?.cancel()
        settling?.cancel()
        closePageChannel()
        close()
        if let browser { engine.closeEditorView(browser) }
        browser = nil
        let sheetIDs = Set(canvas.document.sheets.map(\.id))
        canvas.document.sheets = []
        SheetImageCache.shared.evict(itemIDs: sheetIDs)
        SidebarThumbnailStore.shared.evict(itemIDs: sheetIDs)
        let openBooks = (NSDocumentController.shared as? BookDocumentController)?.books.filter { $0.book !== self }.count ?? 0
        if openBooks == 0 {
            SheetImageCache.shared.clear()
            SidebarThumbnailStore.shared.clear()
            AssetThumbnailCache.shared.clear()
            AssetThumbnailCache.large.clear()
            LayoutPreviewCache.shared.clear()
        }
        let (service, directory) = (service, directory)
        Task {
            await service?.waitForExit()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// The book's servers are stopping or gone: its session cookie must not stay in the browser's store.
    func removeSessionCookie() {
        if let base, let cookieName { engine.removeSessionCookie(base: base, name: cookieName) }
        cookieName = nil
    }

    /// Takes down the wheel and pinch monitors; the two paths that end the window's life both run this.
    private func removeEventMonitors() {
        for monitor in [wheelMonitor, pinchMonitor, carryMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        wheelMonitor = nil
        carryMonitor = nil
        pinchMonitor = nil
    }
}

// MARK: - Native → editor drag bridge

/// Drags that start in the asset strip end in the React editor's own drop targets, driven through the page's
/// `dragMove`, `dragDrop` and `dragCancel` (`window.__imageflowDrag`, mac/service/live-editor.mjs). The pointer
/// moves faster than the page need answer, so requests go one at a time: only the newest move ever waits behind
/// the one in flight, while a drop always runs.
@MainActor
final class AssetDragBridge {
    private weak var book: BookWindowController?

    private enum Call {
        case move(AssetKind, String, NSPoint)
        case leave
        case drop(AssetKind, String, NSPoint, AssetState?, @MainActor (Bool) -> Void)
    }

    private var queue: [Call] = []
    private var running: Task<Void, Never>?
    private var isOverPage = false
    private var last: NSPoint?
    /// The page's latest answer. Until its first one a drop is let through: it asks again then.
    private var takes = true

    init(_ book: BookWindowController) { self.book = book }

    /// Tells the page where the drag is, and returns whether it takes a drop there, as far as it has said.
    func moved(kind: AssetKind, id: String, to point: NSPoint) -> Bool {
        if !isOverPage { (isOverPage, takes, last) = (true, true, nil) }
        if last != point {
            last = point
            dropQueuedMoves()
            enqueue(.move(kind, id, point))
        }
        return takes
    }

    /// The drag is over the page no more.
    func left() {
        guard isOverPage else { return }
        isOverPage = false
        dropQueuedMoves()
        enqueue(.leave)
    }

    /// `then` hears whether the page took the drop.
    func drop(kind: AssetKind, id: String, at point: NSPoint, then: @escaping @MainActor (Bool) -> Void) {
        // The page ends its drag with the drop.
        isOverPage = false
        dropQueuedMoves()
        enqueue(.drop(kind, id, point, book?.assets, then))
    }

    func whenDone() async {
        while let running { await running.value }
    }

    private func dropQueuedMoves() {
        queue.removeAll { if case .move = $0 { return true } else { return false } }
    }

    private func enqueue(_ call: Call) {
        queue.append(call)
        guard running == nil else { return }
        running = Task { @MainActor [weak self] in
            while let self, !self.queue.isEmpty { await self.perform(self.queue.removeFirst()) }
            self?.running = nil
        }
    }

    private func perform(_ call: Call) async {
        guard let book, let page = book.page else {
            if case .drop(_, _, _, _, let then) = call { then(false) }
            return
        }
        switch call {
        case .move(let kind, let id, let point):
            let answer = try? await page.request(PageAsksDragMove(kind: kind.rawValue, id: id, x: point.x, y: point.y))
            takes = answer?.hit ?? false
        case .leave:
            _ = try? await page.request(PageAsksDragCancel())
        case .drop(let kind, let id, let point, let before, let then):
            let drop = PageAsksDragDrop(kind: kind.rawValue, id: id, x: point.x, y: point.y)
            var dropped = false
            do {
                dropped = try await page.request(drop, mustGo: true).dropped
                if dropped { book.refreshAssetsAfterDrop(kind: kind, id: id, since: before) }
            } catch {
                book.lookForLostDrop(kind: kind, id: id, since: before)
            }
            then(dropped)
        }
    }
}

/// Pass clicks through to the native preview while the editor prepares its next spread.
final class EditorContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let editor = subviews.first, editor.alphaValue >= 0.5 else { return nil }
        return super.hitTest(point)
    }
}

/// A thin horizontal edge that resizes like a split view divider: the up-down cursor over it, and a drag that
/// reports the pointer's height above `extentOrigin` (a window y) until mouse up.
final class PanelEdgeView: NSView {
    var onDrag: ((CGFloat, Bool) -> Void)?
    var extentOrigin: (() -> CGFloat)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    /// How far from the edge itself the pointer took hold of it: a press alone moves nothing.
    private var hold: CGFloat = 0
    private var isDragged = false

    override func mouseDown(with event: NSEvent) {
        (hold, isDragged) = (event.locationInWindow.y - convert(NSPoint(x: 0, y: bounds.midY), to: nil).y, false)
    }

    override func mouseDragged(with event: NSEvent) {
        isDragged = true
        report(event, ended: false)
    }

    override func mouseUp(with event: NSEvent) {
        if isDragged { report(event, ended: true) }
        (hold, isDragged) = (0, false)
    }

    private func report(_ event: NSEvent, ended: Bool) {
        guard let origin = extentOrigin?() else { return }
        onDrag?(event.locationInWindow.y - hold - origin, ended)
    }
}

/// What a reply or an event says about the book, whatever else it means.
struct BookNews {
    var revision: String? = nil
    var previews: [String]? = nil
    var assets: AssetState? = nil
    var info: BookInfo? = nil
    /// The sheet the layouts and parameters are of.
    var sheet: Int? = nil
    var layouts: LayoutsState? = nil
    var inspector: InspectorState? = nil
}

protocol BookNewsCarrying { var news: BookNews { get } }

extension OpenedBook: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, previews: previews, assets: assets, info: info) }
}
extension FinishedSheet: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, assets: assets) }
}
extension ReloadedBook: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, assets: assets, info: info) }
}
extension BookEdit: BookNewsCarrying {
    var news: BookNews {
        BookNews(revision: revision, previews: previews, assets: assets, info: info, sheet: sheet, layouts: layouts,
                 inspector: inspector)
    }
}
extension SheetLayouts: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, sheet: sheet, layouts: layouts) }
}
extension SheetInspector: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, sheet: sheet, inspector: inspector) }
}
extension BookAssets: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, assets: assets) }
}
extension BookInfoResult: BookNewsCarrying {
    var news: BookNews { BookNews(info: info) }
}
extension BookChanged: BookNewsCarrying {
    var news: BookNews { BookNews(revision: revision, previews: previews, assets: assets, info: info) }
}
