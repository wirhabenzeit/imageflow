import AppKit
import ImageFlowAppSupport
import ImageFlowOpenBook
import enum ImageFlowBookCore.PageSide
import ImageFlowBookPages
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowUI
import Photos
import PhotosUI
import UniformTypeIdentifiers

/// One book window: the native canvas and sidebar, with the embedded editor placed over the selected sheet.
///
/// Only one sheet is live in the editor at a time. Selecting another sheet finishes the live one (the canvas keeps a
/// capture of it), then opens the next. `DocumentCoordinator` owns the transition rules; every command to the page
/// waits for the previous reply, so selection changes coalesce: only the latest request opens.
@MainActor
final class BookWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, PHPickerViewControllerDelegate {
    let engine: EditorEngine
    let previewCache: PreviewCache
    /// Where the canvas reads its previews from. Removed with the app's temporary folder.
    let directory: URL

    /// The typed document window owned by this window controller (also exposed via `NSWindowController.window`).
    let bookWindow: BookDocumentWindow
    private var isTornDown = false
    /// Edits the book. The `NSDocument` that owns the window saves it.
    let editing: BookEditing
    /// The changes that are not drawn yet, by the number of the book they led to (`BookWindowController+Editing.swift`).
    var changesToShow: [(number: Int, sheets: Set<String>?)] = []
    /// The book whose sheets the sidebar lists.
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
    /// The sync of the book.
    weak var sync: DocumentSync?
    /// Where on its sheet the box, element or text is that the page's open editor edits.
    private(set) var pageEdited: PageEdited?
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
    /// Whether the user is editing in the page, as `reportEditing` last said.
    private(set) var isEditingInPage = false
    private(set) var editBarState: EditBarState = .none
    /// The compact or hidden strip's height, and the one an expanded strip is dragged to: less than a window's own size, so that a
    /// small window shortens the strip and not the strip the window.
    private var assetStripHeight: NSLayoutConstraint!
    private var assetStripWanted: NSLayoutConstraint!
    /// Zero, or how far the strip is below the column's bottom while it slides in or out.
    private var assetStripBottom: NSLayoutConstraint!
    /// Counts the strip's changes of mode, so that the end of a slide which another one has replaced does nothing.
    private var assetStripMoves = 0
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
        if assetManager == nil { assetManager = ManageAssetsWindow(self) }
        assetManager?.showWindow(nil)
    }
    /// The window that a command came from, which is to ask what it needs to know: Manage Assets or the book's own.
    var askingWindow: NSWindow { assetManager.flatMap { $0.asks ? $0.window : nil } ?? bookWindow }
    /// Observable workspace chrome state shared between the status bar and toolbar.
    let chrome = BookChromeState()
    /// The window's bottom bar: the reported status with a spinner while work runs, the selected spread's
    /// position, and the disposable-copy notice.
    lazy var statusBar = StatusBarView(chrome: chrome)
    /// The status text the window currently displays.
    var statusText: String { chrome.displayedStatus }
    /// The SwiftUI workspace shell (`NavigationSplitView`, `.inspector`, `.toolbar`) hosting the panes.
    var windowToolbar: WorkspaceShell { sidebar.split }
    /// The print export and the book check, which run beside the editor.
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

    /// The inline-text backups that the app keeps for the page (BookWindowController+Drafts.swift).
    var drafts = InlineDraftStore()
    /// The editor page that holds the app's backups.
    var draftsSeeded: ObjectIdentifier?
    /// The last read of the page's backups, which the next one waits for.
    var draftMirror: Task<Void, Never>?
    /// A copy of the page's backups is due in a moment (`mirrorDrafts`).
    var draftMirrorDue = false
    /// The key the editor page files this book's drafts under.
    var bookDraftKey: String?

    let emptyBook = EmptyBookView()
    let pageMenu = PageMenu()
    /// The sheet that asks whether to trust the book's template with the sites it declares (BookTrust.swift).
    let trustQuestion = BookTrustQuestion()
    /// What the user was told is not in the book, as it takes no edit.
    var toldNotTaken: Set<String> = []
    /// The book is being drawn for the first time.
    private var opening: Task<Void, Never>?

    /// The embedded editor, created on the first open and moved from sheet to sheet.
    var browser: NSView?
    /// Hosts the editor over the selected sheet. While the editor is nearly transparent the container reports
    /// no hit-test target, so clicks, scrolls and gestures fall through to the sheet preview beneath.
    var editorContainer: EditorContainerView?
    /// Over the editor while it has yet to draw a swap of the sheet's pages (BookWindowController+Swap.swift).
    var swappedLiveSheet: SwappedSheetView? { didSet { if oldValue !== swappedLiveSheet { oldValue?.removeFromSuperview() } } }
    let presentation = EditorPresentation()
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
    private var wheelMonitor: Any?
    private var pinchMonitor: Any?
    /// Whether the trackpad pinch in progress began over the editor, latched for the whole gesture
    /// (AppKit latches a gesture to the view under the cursor where the gesture began; see `show(menu:)`).
    private var pinchInEditor = false
    /// A click on the selected sheet's preview, replayed into the editor once it shows that sheet.
    var queuedClick: CGPoint?

    var previewTask: Task<Void, Never>? { didSet { chromeChanged() } }
    /// The pass that runs, as long as it takes sheets whose pictures are still to be drawn.
    var previewPass: PreviewPass?
    /// The sheets, by ID, whose preview lacks a picture that its template draws, or shows that one failed: not one to keep for the next launch.
    var lackingPreviews: Set<String> = []
    var captureTask: Task<Void, Never>?
    /// The sheet whose preview file a capture wrote after the pass wrote one last.
    var capturedSheet: Int?
    /// Serial off-main writer for this window's preview files and immediate cache hard-links.
    let previewWriter = PreviewFileWriter()
    /// Monotonic per-file write tokens assigned synchronously on the main actor in FIFO submission order.
    var previewWriteTokens: [URL: Int] = [:]
    /// Preview passes are serialized by generation: only the newest pass may clear `previewTask` when it ends,
    /// so a cancelled pass cannot wipe the reference of one that has already replaced it.
    var previewGeneration = 0
    var previewURLs: [String] = []
    /// The book was drawn again while the pass that shows the first sheet was drawing it. That sheet is shown all the
    /// same, and `previewURLs` are newer than the pass has.
    var changedBeforeShown = false
    /// The book revision in the latest render URLs.
    var currentRevision: String?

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
    /// The picker's tiles render at most this many pixels along their longest edge (still >= 2x Retina at max inspector width).
    static let layoutTilePixelWidth = 320

    /// `directory` is the window's own, and goes with it.
    init(engine: EditorEngine, directory: URL, editing: BookEditing) {
        self.editing = editing
        let bookWindow = BookDocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 892),
                                            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                            backing: .buffered, defer: false)
        self.bookWindow = bookWindow
        self.engine = engine
        self.directory = directory
        previewCache = PreviewCache(engine: engine.name)
        super.init(window: bookWindow)
        buildCanvasColumn()
        connectAssetStrip()
        connectEditBar()
        // The inspector comes first: the sidebar's controller makes the window's panes, and its pane is one of them.
        inspector = InspectorController(self)
        sidebar = SidebarController(self)
        sidebar.list.onDragging = { [weak self] in self?.isDraggingInList = $0 }
        connectEditing()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the dot as the session has it, also when AppKit sets it to what it believes itself.
    override func setDocumentEdited(_ edited: Bool) {
        super.setDocumentEdited((document as? BookDocument)?.hasUnsavedEdits ?? edited)
    }

    /// The book's title. The menu below it, with Rename and Move To, is about the file.
    override func windowTitle(forDocumentDisplayName name: String) -> String {
        (document as? BookDocument)?.shownTitle ?? name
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
        placeNotices()
        assetStripHeight = assetStrip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        assetStripWanted = assetStrip.heightAnchor.constraint(equalToConstant: AssetStripView.stripHeight)
        assetStripWanted.priority = NSLayoutConstraint.Priority(480)
        assetStripBottom = assetStrip.bottomAnchor.constraint(equalTo: canvasColumn.bottomAnchor)
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: canvasColumn.topAnchor),
            canvas.leadingAnchor.constraint(equalTo: canvasColumn.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: canvasColumn.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: assetStrip.topAnchor),

            assetStrip.leadingAnchor.constraint(equalTo: canvasColumn.leadingAnchor),
            assetStrip.trailingAnchor.constraint(equalTo: canvasColumn.trailingAnchor),
            assetStripBottom,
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
    }

    /// Runs one of the open crop or text editor's edit-bar actions (`zoom`, `reset`, `turn`, `remove`, `caption`,
    /// `format`, `done`, `discard`) in the embedded page. The selected-photo inspector's Caption button uses the same
    /// path to raise the page's on-canvas caption editor.
    func performEditBarAction(_ name: String, _ payload: [String: ParameterValue]?) {
        guard pageToCommand() != nil else { return }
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
        next.observe(PageEventEdited.self) { [weak self] edited in
            self?.pageEdited = edited.place == nil ? nil : edited
            self?.showEditedBox()
        }
        next.observe(PageEventPending.self) { [weak self] pending in self?.pageHasEdits = pending.active }
        next.observe(PageEventPlaces.self) { [weak self] in self?.livePlaces[$0.spread] = $0 }
        next.observe(PageEventCarrying.self) { [weak self] in self?.carrying($0) }
        next.observe(PageEventTyping.self) { [weak self] typing in self?.pageTyping = typing.active }
        // Unlike a key that is held back, what is typed is meant for the open text: the sheet is there at once, and nothing of it is lost.
        next.onInput = { [weak self] in if self?.pageTyping == true { self?.revealSelection(animated: false) } }
        self.editing.connect(next)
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

    /// A command of the page's menu for a spread, as the sidebar carries it out.
    private func perform(_ ask: AppAsksSpreadCommand) -> Bool {
        guard acceptsEdits, let ids = sidebar.state?.ids, let sheet = ids.firstIndex(of: ask.spread) else { return false }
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
    func reportEditing(_ active: Bool) {
        guard active != isEditingInPage else { return }
        isEditingInPage = active
        editing.pictures?.setEditing(active)
        if !active { jobs.checkIfQuiet() }
    }

    /// The status line's editing hint shows only while the editor is live and nothing in it is selected.
    func syncSelectionHint() {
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

    /// The strip owns only its list; the canvas takes the drags it starts. The dialogs of imports and repairs — the Import…
    /// panel, the locate pickers, the Photos picker, the Lightroom questions — are shown here.
    private func connectAssetStrip() {
        canvas.dropTarget = self
        canvas.onContentDragEnded = { [weak self] in self?.isDraggingInList = false }
        assetStrip.viewOptionsBefore = { [weak self] in self?.shownByElectron { $0.photoView($1) } }
        assetStrip.onDragging = { [weak self] in self?.isDraggingInList = $0 }
        assetStrip.onPlace = { [weak self] kind, ids in self?.placeAssets(kind: kind, ids: ids) }
        assetStrip.canPlace = { [weak self] in self?.editorShowsSheet ?? false }
        assetStrip.onGoTo = { [weak self] sheet in self?.goToSheet(sheet) }
        assetStrip.onImport = { [weak self] in self?.runImportPanel() }
        assetStrip.onImportFiles = { [weak self] files, mode in self?.importDropped(files, mode: mode) }
        assetStrip.onLocate = { [weak self] kind, id in self?.locateAsset(kind: kind, id: id) }
        assetStrip.onLocateFolder = { [weak self] in self?.locateMissingAssets() }
        assetStrip.onRetry = { [weak self] in self?.retrySources() }
        assetStrip.programOf = { [weak self] in self?.program(of: $0) }
        assetStrip.onChoose = { [weak self] in
            guard let self else { return }
            inspector?.asset.strip(selected: assetStrip.selectedIDs, assetStrip.activeTab)
        }
        assetStrip.onManage = { [weak self] in self?.manageAssets() }
        assetStrip.onRefresh = { [weak self] in self?.refreshFromLightroom($0) }
        assetStrip.onCopy = { [weak self] chosen in self?.copyIntoBook(chosen.map { Self.key($0.kind, $0.id) }) }
        assetStrip.onShowInPhotos = { [weak self] in self?.showInPhotos($0) }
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
        assetStripBottom.constant = 0
    }

    /// Remove from Book (C-12, C-13): what is placed is confirmed first, then an edit removes the entries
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
    /// Electron rules apply (a linked original keeps its name; the menu offers it only for the book's own).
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
            self?.addText(file)
        }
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
        guard canvas.document.sheetFrames.indices.contains(index) else {
            NSSound.beep()
            return
        }
        select(index)
        canvas.focusSheetForEditing(index, animated: true)
    }

    /// The asset menu's Place on Current Spread: the editor's own SourceCommand (App.tsx placeSources, the
    /// Electron menu's path), sent over the page's channel, so the placement plan, its notice and its edit
    /// are the editor's.
    func placeAssets(kind: AssetKind, ids: [String]) {
        guard editorShowsSheet, let page, !ids.isEmpty else {
            NSSound.beep()
            return
        }
        revealSelection()
        let keys = ids.map { (kind == .photo ? "photo:" : "markdown:") + $0 }
        page.send(PageAsksPlaceSources(keys: keys), mustGo: true) { result in
            if case .success(let reply) = result, !reply.ok { NSSound.beep() }
        }
    }

    // MARK: - Import and repairs

    /// Imports `paths` (files or folders) with the chosen mode (`copy` or `link`), as the panel chose or a
    /// drop delivered. Folders are walked, and what the book cannot take is skipped and told of.
    func importFiles(paths: [String], mode: String) {
        guard !paths.isEmpty else { return }
        guard acceptsEdits else {
            NSSound.beep()
            return
        }
        report("Importing files…")
        // Read before anything else is dragged.
        let dragged = paths.contains(where: PhotosDrop.isInLibrary) ? PhotosLibraries.shared.dragged() : []
        changeSources { try await $0.importFiles(paths, mode: mode, dragged: dragged).words }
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
    /// access; naming the photos (their archival cloud identifiers) does.
    @objc func importFromPhotos() {
        guard acceptsEdits else { return }
        guard #available(macOS 15.2, *) else {
            alertSheet("Photos from Apple Photos need macOS 15.2 or later.",
                       detail: "To use these photos anyway, export them from Photos (File → Export) and import the files.")
            return
        }
        // Through the app's Photos library, so that an answer to the system prompt is its status: the pictures imported here do not show as unreadable.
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
        sheet.setContentSize(NSSize(width: min(980, max(640, bookWindow.frame.width - 120)),
                                     height: min(720, max(480, bookWindow.frame.height - 120))))
        bookWindow.beginSheet(sheet)
    }

    /// The photos picked, named by their local identifiers.
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        if let sheet = picker.view.window { bookWindow.endSheet(sheet) }
        let locals = results.compactMap(\.assetIdentifier)
        guard !locals.isEmpty else { return }
        importPicked(locals)
    }

    /// Import Selected from Lightroom Classic…: the plugin answers with the catalog's selection; the dialogs
    /// match the Electron app's (desktop/main.ts importFromLightroom), minus its Settings window.
    @objc func importSelectedFromLightroom() {
        guard acceptsEdits else { return }
        importFromLightroom()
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
        guard let pictures = editing.pictures else { return refuseUnsupported() }
        report("Looking for the missing sources again…")
        pictures.retry()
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
    @objc func locateMissingAssets() { askForFolder(on: askingWindow) }
    func askForFolder(on window: NSWindow) {
        let panel = NSOpenPanel()
        panel.title = "Locate Missing Assets in Folder"
        panel.prompt = "Locate"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.locateMissing(in: url.path)
        }
    }

    /// Show in Lightroom Classic: the plugin selects the photos and brings Lightroom to the front.
    func showInLightroom(photoIDs: [String]) {
        Task {
            do {
                let words = try await editing.showInLightroom(photoIDs)
                try? await Self.lightroom?.launch()
                if let words { report(words) }
            } catch { alertSheet(error.localizedDescription, detail: nil) }
        }
    }

    /// Open Lightroom Classic, the repair while its photos are offline: the plugin connects by itself, the
    /// provider's watch reports the photos and the book observes them again (ADR 0011).
    func launchLightroomClassic() {
        guard let lightroom = Self.lightroom else { return }
        Task {
            do {
                try await lightroom.launch()
                report("Opening Lightroom Classic. Its photos come back once the ImageFlow plugin connects.")
            } catch { alertSheet(error.localizedDescription, detail: nil) }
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

    // MARK: - Responder-chain menu actions

    @objc func toggleSidebarAction(_ sender: Any?) { sidebar.toggle() }
    @objc func chooseSidebarModeAction(_ sender: NSMenuItem) { sidebar.chooseMode(sender) }
    @objc func focusSidebarAction(_ sender: Any?) { sidebar.focus() }
    @objc func toggleInspectorAction(_ sender: Any?) { inspector.toggle() }
    @objc func chooseInspectorModeAction(_ sender: NSMenuItem) { inspector.chooseMode(sender) }
    @objc func chooseCanvasVertical(_ sender: Any?) { canvasShows.chooseVertical(sender) }
    @objc func chooseCanvasGrid(_ sender: Any?) { canvasShows.chooseGrid(sender) }
    @objc func chooseCanvasColumns(_ sender: NSMenuItem) { canvasShows.chooseColumns(sender) }
    @objc func toggleCanvasGuides(_ sender: Any?) { canvasShows.toggleGuides(sender) }
    @objc func toggleCanvasCover(_ sender: Any?) { canvasShows.toggleCover(sender) }
    @objc func zoomInAction(_ sender: Any?) { windowToolbar.zoomIn() }
    @objc func zoomOutAction(_ sender: Any?) { windowToolbar.zoomOut() }
    @objc func zoomActualSizeAction(_ sender: Any?) { windowToolbar.zoomActualSize() }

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
    /// dismiss; errors and the Lightroom questions both read here.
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

    func show() {
        bookWindow.isReleasedWhenClosed = false
        bookWindow.title = "ImageFlow"
        let split = sidebar.split
        bookWindow.minSize = NSSize(width: split.minimumWidth, height: 440)
        bookWindow.delegate = self
        statusBar.begin(of: self)
        split.attach(to: bookWindow)
        // The panels open as those of the last window did, sized against the window's real width.
        bookWindow.contentView?.layoutSubtreeIfNeeded()
        sidebar.restoreModes()
        bookWindow.center()
        QuietChecks.keepBack(bookWindow)
        bookWindow.makeKeyAndOrderFront(nil)
        QuietChecks.activate()

        canvas.document.fallbackImage = { SidebarThumbnailStore.shared.cachedImage(for: $0) }
        canvas.document.onSelect = { [weak self] index, point in
            self?.inspector?.asset.hide()
            self?.select(index, at: point)
        }
        canvas.document.onArrowKey = { [weak self] in
            self?.inspector?.asset.hide()
            self?.step($0)
        }
        // Only clicks that began on the preview reach this. The editor may be ready by mouse up.
        canvas.document.onSelectedClick = { [weak self] index, point in
            guard let self, index == self.requested else { return }
            self.queuedClick = point
            self.deliverClickIfReady()
        }
        canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
        canvasShows.start()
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
        report("Rendering previews…")
        openBook()
    }

    func showItems(_ items: [SheetItem]) {
        canvas.document.sheets = items
        sidebar.sync()
        bookWindow.contentView!.layoutSubtreeIfNeeded()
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

    /// Whether the selected sheet was in view after the last scroll or zoom. A resize that moves it out does not count.
    private var selectionInView = true
    private var lastViewport: (size: CGSize, bounds: CGRect) = (.zero, .zero)
    /// The key that `holdsBack` took last: what it repeats while it is held down is taken as well.
    private var heldBackKey: UInt16?

    /// Whether so much of the selected sheet is in view that a change of it would be seen: a quarter of it, or of what the window can show of it.
    var isSelectionVisible: Bool {
        let frames = canvas.document.sheetFrames, view = canvas.uncoveredRect
        guard frames.indices.contains(requested) else { return false }
        let sheet = frames[requested], shown = view.intersection(sheet)
        return !shown.isNull && shown.width * shown.height * 4 >= min(sheet.width, view.width) * min(sheet.height, view.height)
    }

    /// Nothing changes a sheet that the user cannot see: what acts on the selected one brings it into view first. Every way to it goes through one of
    /// `holdsBack` (keys that are not typed into a text), `PageChannel.onInput` (all that is), `BookEditing.willEdit` (the app's own edits) and
    /// `pageToCommand` (what the panels ask of the page). Returns whether the sheet was out of view, and comes.
    @discardableResult
    func revealSelection(animated: Bool = true) -> Bool {
        let document = canvas.document, frames = document.sheetFrames
        guard frames.indices.contains(requested), !isSelectionVisible else { return false }
        // Begun again with every key that repeats, the scroll would never get anywhere.
        if animated, document.isAnimatingScroll { return true }
        document.stopScroll()
        return document.ensureRectVisible(frames[requested], padding: 10, whole: true, animated: animated)
    }

    /// Whether a key goes no further because it would act on the selected sheet while that is out of view, as Delete does, and every key of an open
    /// photo or element. It only shows the sheet; pressed again, it acts. What is typed into an open text is not held back (`onInput`).
    func holdsBack(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === bookWindow else { return false }
        if event.isARepeat, event.keyCode == heldBackKey { return true }
        heldBackKey = nil
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        let isDelete = [.delete, .deleteForward, .backspace].contains(event.specialKey)
        if let browser, (bookWindow.firstResponder as? NSView)?.isDescendant(of: browser) == true {
            guard !pageTyping, pageHasEditor || isDelete, revealSelection() else { return false }
        } else {
            // In the list the tile is enough to see.
            guard isDelete, sidebar.list.hasKeysForUnseenTile, !isSelectionVisible else { return false }
            sidebar.list.showSelectedTile()
            revealSelection()
        }
        heldBackKey = event.keyCode
        return true
    }

    /// The page, for something the panels ask of the sheet that is open in it. Nil while none is.
    func pageToCommand() -> PageChannel? {
        guard !coordinator.isClosing, let page, let browser, browser.alphaValue >= 0.5, pending == nil else { return nil }
        revealSelection()
        return page
    }

    /// A scroll never selects a sheet: a click, the list and the keys do. The live editor stays on its sheet, also out of view.
    private func viewportChanged() {
        placeBrowser()
        editBar.availableWidth = canvas.frame.width - 24
        // Not with every step of a scroll: setting the toolbar's items lays it out again, which costs more than the scroll.
        let shown = ViewportChrome(canvas)
        if shown != viewportChrome {
            viewportChrome = shown
            refreshChrome()
        }
        let viewport = (size: canvas.contentView.frame.size, bounds: canvas.contentView.bounds), isVisible = isSelectionVisible
        if viewport.size == lastViewport.size, viewport.bounds != lastViewport.bounds { selectionInView = isVisible }
        lastViewport = viewport
        // While it has the keys the bar stays: hidden, it would lose them, and with them what is typed next.
        editBar.isAway = !isVisible && !editBar.hasKeys
    }

    /// A panel changed its mode or size: lay the window out, keep the edited sheet in view if it was, and let the live
    /// editor follow. One that was scrolled out of view stays there.
    /// While the strip's edge is dragged the canvas stays where it was scrolled to, also when the edited sheet leaves it: jumping back
    /// to that sheet in the middle of a drag would lose the place.
    func panelsResized() {
        bookWindow.contentView?.layoutSubtreeIfNeeded()
        let frames = canvas.document.sheetFrames
        if assetStripBeforeDrag == nil, selectionInView, frames.indices.contains(requested), !frames[requested].intersects(canvas.documentVisibleRect) {
            _ = canvas.document.ensureRectVisible(frames[requested], padding: 10)
        }
        placeBrowser()
    }

    // MARK: - Editor handoff

    func select(_ index: Int) {
        if index != coordinator.requested {
            forgetQueued()
            abandonLayoutPreviewBatch()
            tileClock = TileClock(sheet: index)
            selectedSide = nil
        }
        let previous = coordinator.requested
        let effects = coordinator.select(index)
        if coordinator.requested == index {
            if canvas.document.selection != index { canvas.document.selection = index }
            selectionInView = isSelectionVisible
            editBar.isAway = !selectionInView && !editBar.hasKeys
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
        let rect = expectedEditorFrame(for: index)
        if let container = editorContainer, let browser {
            prepareEditor(browser, container: container, rect: rect)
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
                        // The sheet is live: its layout and parameter state read at the revision the book has now —
                        // after a save, a sidebar edit, an inspector edit or an undo reopened it here.
                        self.refreshLayouts()
                        self.refreshInspector()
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
        (browser, editorContainer, draftsSeeded) = (nil, nil, nil)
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
                revealSelection()
            }
            perform(coordinator.fail(command, message: failure.message))
            return nil
        }
    }

    func perform(_ effects: [DocumentCoordinator.Effect]) {
        for effect in effects {
            switch effect {
            case .report(let message):
                report(message)
            case .openSheet(let index):
                open(index)
            case .finishSheet(let index):
                finishPage(index)
            }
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

    /// For checks: the sheets that each drawing of the book draws again.
    var changesHeard: [Any] = []

    /// Shows the book. One that cannot be drawn, because its template does not compile, is tried again after each change.
    private func openBook() {
        opening = Task { [weak self, editing] in
            var changes = editing.session.updates.makeAsyncIterator()
            _ = await changes.next()
            while !Task.isCancelled {
                do {
                    try await editing.drawings.open()
                    let sheets = try? await editing.panels.sheets(), snapshot = await editing.session.current.snapshot
                    guard let self, !Task.isCancelled, !self.coordinator.isClosing, let drawing = editing.panels.drawing else { return }
                    self.startFailure = nil
                    self.sidebar.list.bookSettings.book = snapshot.bookID ?? snapshot.folder.path
                    let info = sheets?.info ?? BookInfo(title: snapshot.folder.deletingPathExtension().lastPathComponent, hasCover: false)
                    self.jobs.note(revision: drawing.id, info: info)
                    self.showSheetWidth()
                    self.showAssets()
                    self.opened(sheets, draftKey: PageBook.viewKey(snapshot))
                    return
                } catch is CancellationError { return } catch {
                    guard let self, !Task.isCancelled, !self.coordinator.isClosing else { return }
                    if self.startFailure != error.localizedDescription { self.startFailed(error.localizedDescription) }
                }
                guard await changes.next() != nil else { return }
            }
        }
    }

    /// `sheets`: nil while nothing is known of what the template declares. Then the window begins without any.
    private func opened(_ sheets: ShownSheets?, draftKey: String) {
        loadDrafts(key: draftKey)
        coordinator.bookOpened()
        showFirst(sheets)
        coordinator.hasSheets = sidebar.state?.ids.isEmpty == false
        showEmptyBook()
        guard coordinator.hasSheets else { return report("This book has no spreads yet.") }
        // A book opens on its first spread, as Electron's does, the cover being one click above it.
        if coordinator.requested == 0, sidebar.state?.ids.first == ".cover", (sidebar.state?.ids.count ?? 0) > 1 {
            coordinator.setRequested(1)
        }
        drawFirstPreviews()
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
                    self.capturedSheet = index
                    let token = self.beginPreviewWrite(for: file)
                    let item = try await self.previewWriter.write(live.png, places: places, to: file)
                    try Task.checkCancellation()
                    guard !self.coordinator.isClosing else { cancelled = true; return }
                    if self.isLatestPreviewWrite(token, for: file) {
                        await self.prepareReplacement(item, at: index)
                        try Task.checkCancellation()
                        guard !self.coordinator.isClosing else { cancelled = true; return }
                        if self.isLatestPreviewWrite(token, for: file) {
                            self.canvas.document.sheets[index] = item
                            self.note(live.pictures, of: index)
                            if live.pictures != .drawing { self.sidebar.previewReady(index) } else { self.sidebar.sync() }
                            self.canvas.document.displayIfNeeded()
                        }
                    }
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
            self.perform(self.coordinator.completeCapture())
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
        hideEditor()
        if !sidebar.hasFocus { bookWindow.makeFirstResponder(canvas) }
    }

    private func finishEnded(_ command: DocumentCoordinator.Command) {
        finishEndedUI()
        perform(coordinator.finishSucceeded(command))
    }

    // MARK: - Asset strip

    /// Hides the strip, or brings a hidden one back in its last visible mode.
    @objc func toggleAssetStrip() {
        setAssetsMode(assetsMode == .hidden ? assetsLastVisibleMode : .hidden, animated: true)
    }

    @objc func chooseAssetsMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PanelMode(rawValue: raw) else { return }
        setAssetsMode(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Nothing that changes the book runs in one that is open for reading only, or not open yet.
        if !acceptsEdits, let action = menuItem.action, [
            #selector(runImportPanel), #selector(importFromPhotos), #selector(importSelectedFromLightroom),
            #selector(retrySources), #selector(locateMissingAssets), #selector(locateChosenAsset), #selector(toggleCopiesImports),
            #selector(copyChosenIntoBook), #selector(copyAllIntoBook),
        ].contains(action) { return false }
        if let offered = offersPresentation(menuItem) { return offered }
        switch menuItem.action {
        case #selector(toggleSidebarAction(_:)), #selector(chooseSidebarModeAction(_:)), #selector(focusSidebarAction(_:)):
            return sidebar.validateMenuItem(menuItem)
        case #selector(toggleInspectorAction(_:)), #selector(chooseInspectorModeAction(_:)):
            return inspector.validateMenuItem(menuItem)
        case #selector(chooseCanvasVertical(_:)), #selector(chooseCanvasGrid(_:)), #selector(chooseCanvasColumns(_:)),
             #selector(toggleCanvasGuides(_:)), #selector(toggleCanvasCover(_:)):
            return canvasShows.validateMenuItem(menuItem)
        case #selector(zoomInAction(_:)), #selector(zoomOutAction(_:)), #selector(zoomActualSizeAction(_:)):
            return windowToolbar.validateMenuItem(menuItem)
        default: break
        }
        if menuItem.action == #selector(toggleCopiesImports) {
            menuItem.state = assets?.importPolicy == "link" ? .off : .on
            return assets != nil
        }
        if menuItem.action == #selector(copyChosenIntoBook) { return canCopyChosen && editing.copying == nil }
        if menuItem.action == #selector(copyAllIntoBook) { return !question(of: nil).keys.isEmpty && editing.copying == nil }
        if menuItem.action == #selector(exportContentPDF) { return jobs.canExport(cover: false) }
        if menuItem.action == #selector(exportCoverPDF) { return jobs.canExport(cover: true) }
        if menuItem.action == #selector(exportProofPDF) { return jobs.canExport(cover: false) }
        if menuItem.action == #selector(runSpreadCommand(_:)) {
            let op = menuItem.representedObject as? String ?? ""
            if let verb = ["duplicate": "Duplicate", "delete": "Delete"][op] { menuItem.title = sidebar.list.spreadTitle(verb) }
            return canRun(op)
        }
        if menuItem.action == #selector(checkBook) { return coordinator.ready && !coordinator.isClosing }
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
    /// Only the canvas gives up the room for it. `animated` slides it as the side panels do (`PanelMotion`).
    func setAssetsMode(_ mode: PanelMode, animated: Bool = false) {
        let shown = assetStrip.isHidden ? 0 : max(0, assetStrip.frame.height - assetStripBottom.constant)
        let isSliding = animated && mode != assetsMode && PanelMotion.isOn(in: bookWindow)
        if mode != .hidden { assetsLastVisibleMode = mode }
        assetsMode = mode
        assetStripMoves += 1
        if mode != .hidden || !isSliding { assetStrip.isHidden = mode == .hidden }
        // One that slides out keeps its look until it is gone.
        if mode != .hidden || !isSliding { assetStrip.compact = mode == .compact }
        // The strip's tiles may hold keyboard focus; collapsing hands it back to the canvas.
        if mode == .hidden, let responder = bookWindow.firstResponder as? NSView, responder.isDescendant(of: assetStrip) {
            bookWindow.makeFirstResponder(canvas)
        }
        PanelPreferences.save("assets", mode: mode)
        if isSliding { slideAssetStrip(from: shown) } else { settleAssetStrip() }
        refreshChrome()
    }

    private func settleAssetStrip() {
        // A slide on its way would go on over what is set here.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            assetStripHeight.animator().constant = assetStripHeight.constant
            assetStripBottom.animator().constant = 0
        }
        canvasColumn.clipsToBounds = false
        placeAssetStrip()
        panelsResized()
    }

    /// Slides the strip from `shown` points above the column's bottom to its place in the new mode. It has its new height at once and
    /// moves as a whole, so that its tiles are not laid out with every step; only one that gets lower shrinks. The canvas follows
    /// each step as it follows a resize of the window.
    private func slideAssetStrip(from shown: CGFloat) {
        let move = assetStripMoves
        let height = assetsMode == .hidden ? max(shown, assetStrip.frame.height) : min(assetStrip.preferredHeight, (canvasColumn.bounds.height / 2).rounded(.down))
        canvasColumn.clipsToBounds = true
        assetStripWanted.isActive = false
        assetStripHeight.constant = max(height, shown)
        assetStripBottom.constant = max(height, shown) - shown
        assetStripHeight.isActive = true
        bookWindow.contentView?.layoutSubtreeIfNeeded()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PanelMotion.duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            assetStripHeight.animator().constant = height
            assetStripBottom.animator().constant = assetsMode == .hidden ? height : 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.assetStripMoves == move else { return }
                self.assetStrip.isHidden = self.assetsMode == .hidden
                self.assetStrip.compact = self.assetsMode == .compact
                self.settleAssetStrip()
            }
        }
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


    // MARK: - Layout picker

    /// Reads the selected sheet's layout state without disturbing the editor or the command in flight.
    func refreshLayouts() {
        if sidebar.state?.ids.isEmpty == true { return inspector.showNoSheet() }
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return }
        showLayouts(of: ids[requested])
    }

    /// Reads the selected sheet's parameter state.
    func refreshInspector() {
        guard let ids = sidebar.state?.ids, ids.indices.contains(requested) else { return }
        showInspector(of: ids[requested])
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

    /// Draws one batch and shows it. A batch the picker has already moved past (the user switched sheets) is ignored there.
    private func drawLayoutPreviews(_ state: LayoutsState, waitForPictures: Bool) async throws {
        let batch = try await renderLayoutBatch(state.batchRenderURL, waitForPictures: waitForPictures)
        try Task.checkCancellation()
        tileClock?.mark("pictured")
        let images = LayoutPreviewCache.shared.storeImages(batch.images, for: state.previewKey, isOwed: batch.isOwed && !waitForPictures)
        inspector.layoutPicker.applyImages(images, for: state.previewKey)
        tileClock?.finish(cached: false, page: batch.times)
    }

    /// Returns when the book has settled on this sheet and nothing is being opened, saved or typed for a moment, so that drawing
    /// maps for the tiles never competes with a handoff or a key press (the same hold Electron's book view gives its previews).
    private func waitUntilQuiet(on sheet: Int, afterPreviews: Bool) async throws {
        var quietSince: TimeInterval?
        let settle: TimeInterval = !afterPreviews && layoutPreviewRenderer == nil ? 0.15 : 0.5
        while true {
            try Task.checkCancellation()
            if coordinator.isClosing || requested != sheet { throw CancellationError() }
            let now = ProcessInfo.processInfo.systemUptime
            let idle = pending == nil && !(afterPreviews && previewTask != nil) && active == requested
                && editBarState.kind == .none
            if idle {
                if quietSince == nil { quietSince = now }
                if now - (quietSince ?? now) >= settle { return }
            } else {
                quietSince = nil
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// One batch page through the picker's own preview renderer, created on demand and shared by every batch.
    /// A shutdown between creation and use closes the fresh renderer instead of leaking it.
    private func renderLayoutBatch(_ url: String, waitForPictures: Bool) async throws -> PreviewBatchResult {
        try Task.checkCancellation()
        guard !coordinator.isClosing else { throw CancellationError() }
        if let renderer = layoutPreviewRenderer {
            return try await renderer.pngBatch(url: url, tilePixelWidth: Self.layoutTilePixelWidth, waitForPictures: waitForPictures)
        }
        let renderer = try await engine.makePreviewRenderer(window: bookWindow, source: editing.pages)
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

    /// Why the book could not be drawn the first time.
    var startFailure: String?

    /// UI checks get no alert.
    private func startFailed(_ message: String) {
        startFailure = message
        report(message)
        guard !BookJobs.automated else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The book could not be opened."
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: bookWindow)
    }

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true
        statusBar.end(of: self)
        bookPresentation?.end()
        trustQuestion.dismiss()
        previewTask?.cancel()
        captureTask?.cancel()
        closeLayoutPreviewRenderer()
        removeEventMonitors()
    }

    /// The document of the window is closed, and the app goes on with others: ends what belongs to this window. The document has saved
    /// the book before.
    func closeWithDocument() {
        coordinator.beginClosing()
        opening?.cancel()
        bookPresentation?.end()
        textEditors.end()
        assetManager?.close()
        jobs.end()
        check.close()
        canvasShows.end()
        editing.end()
        previewsDue?.cancel()
        assetsDue?.cancel()
        closePageChannel()
        tearDown()
        if let browser { engine.closeEditorView(browser) }
        browser = nil
        let sheetIDs = Set(canvas.document.sheets.map(\.id))
        canvas.document.sheets = []
        SheetImageCache.shared.evict(itemIDs: sheetIDs, owner: ObjectIdentifier(canvas.document))
        SidebarThumbnailStore.shared.evict(itemIDs: sheetIDs)
        let openBooks = (NSDocumentController.shared as? BookDocumentController)?.books.filter { $0.book !== self }.count ?? 0
        if openBooks == 0 {
            SheetImageCache.shared.clear()
            SidebarThumbnailStore.shared.clear()
            AssetThumbnailCache.shared.clear()
            AssetThumbnailCache.large.clear()
            LayoutPreviewCache.shared.clear()
        }
        Task { [directory] in try? FileManager.default.removeItem(at: directory) }
    }

    /// Takes down the wheel and pinch monitors.
    private func removeEventMonitors() {
        for monitor in [wheelMonitor, pinchMonitor, carryMonitor] {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
        wheelMonitor = nil
        carryMonitor = nil
        pinchMonitor = nil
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
