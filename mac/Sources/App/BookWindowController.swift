import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowOpenBook
import ImageFlowBookPages
import ImageFlowLocations
import ImageFlowMacViews
import ImageFlowPictures
import ImageFlowUI

/// What macOS keeps of a book's window, to open it again with the app: which book it shows (with a bookmark so renaming while closed still resolves it, excluding the Trash), the sheet that is selected, and how the window is arranged. Its frame is AppKit's.
struct BookWindowState: Equatable {
    static let window = NSUserInterfaceItemIdentifier("ImageFlow.BookWindow")
    private static let bookKey = "ImageFlow.book", bookmarkKey = "ImageFlow.bookBookmark", sheetKey = "ImageFlow.sheet", layoutKey = "ImageFlow.layout"

    let book: URL
    let bookmark: Data?
    /// The spread's ID, or ".cover".
    let sheet: String?
    /// nil in what was kept before the app kept it, and for one that cannot be read.
    let layout: BookWindowLayout?

    init(book: URL, sheet: String?, layout: BookWindowLayout? = nil, bookmark: Data? = nil) {
        self.book = book
        self.sheet = sheet
        self.layout = layout
        self.bookmark = bookmark ?? FileBookmark(book, readOnly: false).data
    }
    /// nil for what is no state of a book. The coder is a secure one: it gives only what is of the class that is asked for.
    init?(_ coder: NSCoder) {
        guard let book = coder.decodeObject(of: NSURL.self, forKey: Self.bookKey) as URL?, book.isFileURL else { return nil }
        let bookmark = coder.decodeObject(of: NSData.self, forKey: Self.bookmarkKey) as Data?
        self.book = book
        self.bookmark = bookmark
        self.sheet = coder.decodeObject(of: NSString.self, forKey: Self.sheetKey) as String?
        self.layout = (coder.decodeObject(of: NSData.self, forKey: Self.layoutKey) as Data?).flatMap { try? JSONDecoder().decode(BookWindowLayout.self, from: $0) }
    }
    func encode(with coder: NSCoder) {
        coder.encode(book as NSURL, forKey: Self.bookKey)
        if let bookmark { coder.encode(bookmark as NSData, forKey: Self.bookmarkKey) }
        if let sheet { coder.encode(sheet as NSString, forKey: Self.sheetKey) }
        if let layout, let data = try? JSONEncoder().encode(layout) { coder.encode(data as NSData, forKey: Self.layoutKey) }
    }

    static func == (lhs: BookWindowState, rhs: BookWindowState) -> Bool {
        lhs.book.standardizedFileURL == rhs.book.standardizedFileURL && lhs.sheet == rhs.sheet && lhs.layout == rhs.layout
    }

    /// Resolves the saved book at its path or via its bookmark if renamed/moved while closed, refusing anything in the Trash.
    func resolvedBook() -> URL? {
        if let direct = Self.existingFolder(book) { return direct }
        return FileBookmark(data: bookmark, path: book.path).resolve().flatMap { Self.existingFolder($0.url) }
    }

    static func existingFolder(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue, !isInTrash(url) else { return nil }
        return url
    }

    static func isInTrash(_ url: URL) -> Bool {
        var relationship: FileManager.URLRelationship = .other
        if (try? FileManager.default.getRelationship(&relationship, of: .trashDirectory, in: .allDomainsMask, toItemAt: url)) != nil,
           relationship == .contains || relationship == .same { return true }
        return url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}

/// One book window: the native canvas and sidebar, with the embedded editor placed over the selected sheet.
///
/// It arranges the panes and goes between what works in them: `EditorBridge` has the editor, its page and which sheet is live, `PreviewPipeline` draws
/// the other sheets, and `AssetOperationsController` imports, repairs and changes the book's photos, texts and files.
@MainActor
final class BookWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let engine: EditorEngine
    /// Where the canvas reads its previews from. Removed with the app's temporary folder.
    let directory: URL

    /// The typed document window owned by this window controller (also exposed via `NSWindowController.window`).
    let bookWindow: BookDocumentWindow
    private var isTornDown = false, isClosed = false
    /// Edits the book. The `NSDocument` that owns the window saves it.
    let editing: BookEditing
    /// This window among those that show the book: what it asks for is done in its name (`BookEditing.origin`).
    var observation: ObservationToken!
    /// Of the book's drawings, pictures and sites.
    var otherObservations: [ObservationToken] = []
    /// The edits that this window makes to the settings of the whole book.
    private(set) lazy var bookSettings = BookSettingEdits(editing)
    /// The strip's assets are of a book whose photos, texts and files were others or elsewhere.
    var assetsOutdated = false
    /// `StripAssets` is being asked.
    var isReadingAssets = false
    /// A spread that was moved is selected at its new place.
    var sheetToSelect: String?
    /// The user has selected a sheet since the last edit was begun, and stays there whatever that edit is about.
    var hasSelectedSinceEdit = false
    /// The number of the last change of the book that was heard of.
    var lastChange = 0
    /// The book opens on this sheet, if it still has it: nil once it is open.
    private var sheetToRestore: String?
    /// The canvas is to begin at the selected sheet, which may be far down.
    private var beginsAtSelection = false
    var assetsDue: DispatchWorkItem?
    let canvas = CanvasScrollView(frame: .zero)
    /// The canvas and the asset strip below it: the pane between the sidebar and the Inspector.
    let canvasColumn = NSView()
    let assetStrip = AssetStripView(frame: .zero)
    let editBar = EditBarView(frame: .zero)
    /// A sheet of the sidebar or a tile of the strip is being dragged.
    var isDraggingInList = false { didSet { sync?.lookAtWork() } }
    /// The sync of the book.
    weak var sync: DocumentSync?
    /// The book on the whole screen, while it is shown there.
    var bookPresentation: BookPresentation?
    func syncChanged() { chromeChanged() }
    /// The compact or hidden strip's height, and the one an expanded strip is dragged to: less than a window's own size, so that a
    /// small window shortens the strip and not the strip the window.
    private var assetStripHeight: NSLayoutConstraint!
    private var assetStripWanted: NSLayoutConstraint!
    /// Zero, or how far the strip is below the column's bottom while it slides in or out.
    private var assetStripBottom: NSLayoutConstraint!
    /// Counts the strip's changes of mode, so that the end of a slide which another one has replaced does nothing.
    private var assetStripMoves = 0
    /// The strip's top edge, dragged to pass the strip through its modes like a split view divider.
    let assetStripEdge = PanelEdgeView()
    /// While the strip's edge is dragged: its height before.
    private var assetStripBeforeDrag: CGFloat?
    /// What this window shows of the book: sheets, the Inspector's subject and the panels.
    let workspace: BookWorkspace
    /// Panel data (sheets, layouts, inspector) owned by this window rather than by portable `BookEditing`.
    let panels: SwiftPanels
    /// Asset strip data owned by this window rather than by portable `BookEditing`.
    let assetSource: StripAssets
    /// How the strip shows: expanded (the control bar and the tiles), compact (one row of small tiles) or
    /// hidden. Expanded by default, so the book's assets are visible at once.
    private(set) var assetsMode: PanelMode {
        get { workspace.assetsMode }
        set { if workspace.assetsMode != newValue { workspace.assetsMode = newValue } }
    }
    /// The mode the status bar's toggle and ⌥⌘3 bring a hidden strip back to.
    private var assetsLastVisibleMode: PanelMode = .expanded
    var assetsVisible: Bool { assetsMode != .hidden }
    /// The latest asset state, as the strip shows it.
    private(set) var assets: AssetState?
    var dropSession: DropSession?
    /// What was just dropped and imported, until the strip shows it.
    var importedSources: [String] = [] { didSet { showImported() } }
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
    let chrome: BookChromeState
    /// The window's bottom bar: the reported status with a spinner while work runs, the selected spread's
    /// position, and the disposable-copy notice.
    lazy var statusBar = StatusBarView(chrome: chrome)
    /// The status text the window currently displays.
    var statusText: String { chrome.displayedStatus }
    /// The panes of the window, the status bar below them and the toolbar.
    private(set) var shell: WorkspaceShell!
    /// The print export and the book check, which run beside the editor.
    private(set) lazy var jobs = BookJobs(host: self, workspace: workspace, editing: editing, bookWindow: bookWindow)
    private(set) lazy var check = makeCheck()
    private(set) lazy var canvasShows = CanvasController(host: self, canvas: canvas, workspace: workspace, jobs: jobs, sidebar: sidebar.list, bookWindow: bookWindow)
    /// The window is being arranged as a layout has it (`show(_:)`).
    var isShowingLayout = false
    /// Focus Mode is hiding or restoring the panels one after another.
    var focusTransition = false
    private(set) var sidebar: SidebarController!
    /// The right-hand inspector pane: the layout picker with the parameter inspector below it.
    private(set) var inspector: InspectorController!
    /// `refreshChrome` is on its way (`chromeChanged`).
    var chromeDue = false

    let emptyBook = EmptyBookView()
    /// The sheet that asks whether to trust the book's template with the sites it declares (BookTrust.swift).
    let trustQuestion = BookTrustQuestion()
    let conversionQuestion = ConversionSheet()
    /// What the user was told is not in the book, as it takes no edit.
    var toldNotTaken: Set<String> = []
    /// The book is being drawn for the first time.
    private var opening: Task<Void, Never>?

    /// The embedded editor and its page (`BookWindowController+Page.swift` conforms to `EditorHost`).
    private(set) var editorBridge: EditorBridge!
    /// Imports, repairs and changes of the book's assets (`BookWindowController+Assets.swift`, `+Photos` and `+LibraryImport` have what others ask of it).
    lazy var assetOperations = AssetOperationsController(book: self)
    /// The previews of the sheets and the tiles of the layout picker.
    private(set) var previews: PreviewPipeline!

    /// `directory` is the window's own, and goes with it.
    init(engine: EditorEngine, directory: URL, editing: BookEditing) {
        self.editing = editing
        let bookWindow = BookDocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 892),
                                            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                            backing: .buffered, defer: false)
        self.bookWindow = bookWindow
        self.engine = engine
        self.directory = directory
        workspace = BookWorkspace()
        panels = SwiftPanels(editing.queue, editing.pictures, editing.declarations, editing.sites, editing.drawings)
        panels.isReadOnly = editing.session.isReadOnly
        assetSource = StripAssets(editing.queue, editing.pictures)
        chrome = BookChromeState(workspace: workspace)
        super.init(window: bookWindow)
        previews = PreviewPipeline(host: self, workspace: workspace, engine: engine, editing: editing, bookWindow: bookWindow, canvas: canvas, directory: directory)
        editorBridge = EditorBridge(
            host: self, workspace: workspace, previews: previews, drafts: PageDrafts(directory: directory, isCopy: editing.isCopy), engine: engine, editing: editing, bookWindow: bookWindow,
            canvas: canvas, editBar: editBar, statusBar: statusBar, canvasColumn: canvasColumn, assetStripEdge: assetStripEdge
        )
        buildCanvasColumn()
        connectAssetStrip()
        connectEditBar()
        inspector = InspectorController(self)
        sidebar = SidebarController(self)
        shell = WorkspaceShell(book: self, sidebar: sidebar.list, content: canvasColumn, statusBar: statusBar, inspector: inspector.pane)
        shell.onDrag = { [weak self] in self?.panelsResized() }
        sidebar.join(shell.sidebar)
        inspector.join(shell.inspector)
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

    private func makeCheck() -> BookCheckController {
        let check = BookCheckController(workspace: workspace, jobs: jobs, sheets: sidebar.sheets, bookWindow: bookWindow, isReadOnly: editorBridge.isReadOnly)
        check.goToSheet = { [weak self] in self?.goToSheet($0) }
        check.page = { [weak self] in self?.editorBridge.page }
        check.thumbnailPath = { [weak self] in self?.thumbnailPath(forPhoto: $0) }
        check.state.onLocateFolder = { [weak self] in self?.locateMissingAssets() }
        return check
    }

    private func connectEditBar() {
        editBar.onAction = { [weak self] in self?.editorBridge.performEditBarAction($0) }
        editBar.settings.onChooseFile = { [weak self] types in await self?.chooseFile(of: types) }
        editBar.settings.files = { [weak self] in self?.inspector.files ?? [] }
    }

    /// The strip owns only its list; the canvas takes the drags it starts. The dialogs of imports and repairs — the Import…
    /// panel, the locate pickers, the Photos picker, the Lightroom questions — are those of `AssetOperationsController`.
    private func connectAssetStrip() {
        canvas.dropTarget = self
        canvas.onContentDragEnded = { [weak self] in self?.isDraggingInList = false }
        assetStrip.onDragging = { [weak self] in self?.isDraggingInList = $0 }
        assetStrip.onPlace = { [weak self] kind, ids in self?.placeAssets(kind: kind, ids: ids) }
        assetStrip.canPlace = { [weak self] in self?.editorBridge.editorShowsSheet ?? false }
        assetStrip.onGoTo = { [weak self] sheet in self?.goToSheet(sheet) }
        assetStrip.onImport = { [weak self] in self?.runImportPanel() }
        assetStrip.onImportFiles = { [weak self] files, mode in self?.importDropped(files, mode: mode) }
        assetStrip.onLocate = { [weak self] kind, id in self?.locateAsset(kind: kind, id: id) }
        assetStrip.onLocateFolder = { [weak self] in self?.locateMissingAssets() }
        assetStrip.onRetry = { [weak self] in self?.retrySources() }
        assetStrip.programOf = { [weak self] in self?.program(of: $0) }
        assetStrip.onChoose = { [weak self] in
            guard let self else { return }
            inspector?.asset.strip(selected: assetStrip.selectedIDs, assetStrip.model.activeTab)
        }
        assetStrip.onManage = { [weak self] in self?.manageAssets() }
        assetStrip.onRefresh = { [weak self] in self?.refreshFromLightroom($0) }
        assetStrip.onCopy = { [weak self] chosen in self?.copyIntoBook(chosen.map(\.text)) }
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

    /// The asset menu's Go to Page: the same navigation as a sidebar click, with the sheet brought into view.
    func goToSheet(_ index: Int) {
        guard canvas.document.sheetFrames.indices.contains(index) else {
            QuietChecks.beep()
            return
        }
        editorBridge.select(index)
        canvas.focusSheetForEditing(index, animated: true)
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
    @objc func zoomInAction(_ sender: Any?) { shell.zoomIn() }
    @objc func zoomOutAction(_ sender: Any?) { shell.zoomOut() }
    @objc func zoomActualSizeAction(_ sender: Any?) { shell.zoomActualSize() }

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

    func show(present: Bool = true) {
        bookWindow.isReleasedWhenClosed = false
        bookWindow.title = "ImageFlow"
        bookWindow.minSize = NSSize(width: shell.minimumWidth, height: 440)
        if present { restoreWindowSize() }
        bookWindow.delegate = self
        statusBar.begin(of: self)
        shell.attach(to: bookWindow)
        // It opens as the last one was arranged, sized against the window's real width. One that macOS opens again gets its own layout next (`restore`).
        bookWindow.contentView?.layoutSubtreeIfNeeded()
        show(PanelPreferences.layout)
        QuietChecks.keepBack(bookWindow)
        if present {
            bookWindow.center()
            bookWindow.makeKeyAndOrderFront(nil)
            QuietChecks.activate()
        }

        canvas.document.fallbackImage = { SidebarThumbnailStore.shared.cachedImage(for: $0) }
        canvas.document.onSelect = { [weak self] index, point in
            self?.inspector?.asset.hide()
            self?.editorBridge.select(index, at: point)
        }
        canvas.document.onArrowKey = { [weak self] in
            self?.inspector?.asset.hide()
            self?.step($0)
        }
        // Only clicks that began on the preview reach this. The editor may be ready by mouse up.
        canvas.document.onSelectedClick = { [weak self] index, point in
            guard let self, index == self.editorBridge.requested else { return }
            self.editorBridge.clickWhenLive(at: point)
        }
        canvas.onViewportChange = { [weak self] in self?.viewportChanged() }
        canvasShows.start()
        editorBridge.startEventMonitors()
        report("Rendering previews…")
        openBook()
    }

    /// The window opens as large as the user made the last one, as far as the screen has room for it.
    private func restoreWindowSize() {
        guard let saved = PanelPreferences.windowSize else { return }
        let least = bookWindow.minSize, room = (bookWindow.screen ?? .main)?.visibleFrame.size ?? saved
        bookWindow.setContentSize(NSSize(width: max(least.width, min(saved.width, room.width)), height: max(least.height, min(saved.height, room.height))))
    }

    /// Only a size that the user dragged the window to is one to remember, not that of a full screen.
    func windowDidEndLiveResize(_ notification: Notification) {
        guard notification.object as? NSWindow === bookWindow, !bookWindow.styleMask.contains(.fullScreen) else { return }
        PanelPreferences.windowSize = bookWindow.contentRect(forFrameRect: bookWindow.frame).size
    }

    func showItems(_ items: [SheetItem]) {
        canvas.document.sheets = items
        sidebar.sync()
        bookWindow.contentView!.layoutSubtreeIfNeeded()
        canvas.updateDocumentLayout(preservingViewport: false)
        if beginsAtSelection, !items.isEmpty {
            beginsAtSelection = false
            canvas.focusSheetForEditing(editorBridge.requested)
        }
    }

    // MARK: - Opened again by macOS

    /// AppKit asks when the state is out of date (`invalidateRestorableState`), and as the app quits, before the books are closed.
    func window(_ window: NSWindow, willEncodeRestorableState state: NSCoder) {
        guard window === bookWindow, let book = (document as? BookDocument)?.fileURL else { return }
        BookWindowState(book: book, sheet: sheetToRestore ?? editorBridge.selectedSpread, layout: workspace.layout).encode(with: state)
    }
    /// The sheet that the book is to open on, and how its window was arranged. In a book that is open already the user's own choices stay.
    func restore(_ state: BookWindowState) {
        guard !editorBridge.coordinator.ready, !editorBridge.coordinator.isClosing else { return }
        if let layout = state.layout { show(layout) }
        if let sheet = state.sheet { sheetToRestore = sheet }
        bookWindow.invalidateRestorableState()
    }

    func report(_ message: String) {
        statusBar.report(message)
        assetManager?.note(message)
        // The report may name a state the chrome shows: work in flight, a new spread, a new revision.
        refreshChrome()
        fputs(message + "\n", stderr)
    }

    @objc func resetZoomToFit() {
        if zoomsPresentation(.zoomFit) { return }
        canvas.resetZoomToFit()
        editorBridge.placeBrowser()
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
        guard frames.indices.contains(editorBridge.requested) else { return false }
        let sheet = frames[editorBridge.requested], shown = view.intersection(sheet)
        return !shown.isNull && shown.width * shown.height * 4 >= min(sheet.width, view.width) * min(sheet.height, view.height)
    }

    /// Nothing changes a sheet that the user cannot see: what acts on the selected one brings it into view first. Every way to it goes through one of
    /// `holdsBack` (keys that are not typed into a text), `PageChannel.onInput` (all that is), `BookEditing.willEdit` (the app's own edits) and
    /// `pageToCommand` (what the panels ask of the page). Returns whether the sheet was out of view, and comes.
    @discardableResult
    func revealSelection(animated: Bool = true) -> Bool {
        let document = canvas.document, frames = document.sheetFrames
        guard frames.indices.contains(editorBridge.requested), !isSelectionVisible else { return false }
        // Begun again with every key that repeats, the scroll would never get anywhere.
        if animated, document.isAnimatingScroll { return true }
        document.stopScroll()
        return document.ensureRectVisible(frames[editorBridge.requested], padding: 10, whole: true, animated: animated)
    }

    /// Whether a key goes no further because it would act on the selected sheet while that is out of view, as Delete does, and every key of an open
    /// photo or element. It only shows the sheet; pressed again, it acts. What is typed into an open text is not held back (`onInput`).
    func holdsBack(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.window === bookWindow else { return false }
        if event.isARepeat, event.keyCode == heldBackKey { return true }
        heldBackKey = nil
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        let isDelete = [.delete, .deleteForward, .backspace].contains(event.specialKey)
        if let browser = editorBridge.browser, (bookWindow.firstResponder as? NSView)?.isDescendant(of: browser) == true {
            guard !editorBridge.pageTyping, editorBridge.pageHasEditor || isDelete, revealSelection() else { return false }
        } else {
            // In the list the tile is enough to see.
            guard isDelete, sidebar.list.hasKeysForUnseenTile, !isSelectionVisible else { return false }
            sidebar.showSelectedTile()
            revealSelection()
        }
        heldBackKey = event.keyCode
        return true
    }

    /// A scroll never selects a sheet: a click, the list and the keys do. The live editor stays on its sheet, also out of view.
    private func viewportChanged() {
        previews.windowChanged()
        editorBridge.placeBrowser()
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

    /// Another sheet may be the selected one.
    func selectionMoved() {
        selectionInView = isSelectionVisible
        editBar.isAway = !selectionInView && !editBar.hasKeys
        bookWindow.invalidateRestorableState()
    }

    /// A panel changed its mode or size: lay the window out, keep the edited sheet in view if it was, and let the live
    /// editor follow. One that was scrolled out of view stays there.
    /// While the strip's edge is dragged the canvas stays where it was scrolled to, also when the edited sheet leaves it: jumping back
    /// to that sheet in the middle of a drag would lose the place.
    func panelsResized() {
        bookWindow.contentView?.layoutSubtreeIfNeeded()
        let frames = canvas.document.sheetFrames
        if assetStripBeforeDrag == nil, selectionInView, frames.indices.contains(editorBridge.requested), !frames[editorBridge.requested].intersects(canvas.documentVisibleRect) {
            _ = canvas.document.ensureRectVisible(frames[editorBridge.requested], padding: 10)
        }
        editorBridge.placeBrowser()
    }

    // MARK: - The book

    func showSheetWidth() {
        if let mm = jobs.info?.sheetWidthMM, canvas.sheetWidthMM != CGFloat(mm) { canvas.sheetWidthMM = CGFloat(mm) }
    }

    func apply(assets next: AssetState) {
        assets = next
        assetStrip.model.apply(next)
        assetManager?.refresh()
        showImported()
        askForPhotosAccessIfNeeded(next)
        inspector?.refreshPhotoChoices()
    }

    /// For checks: the sheets that each drawing of the book draws again.
    var changesHeard: [Any] = []

    /// Shows the book. One that cannot be drawn, because its template does not compile, is tried again after each change.
    private func openBook() {
        opening = Task { [weak self, editing, panels] in
            let changes = editing.session.updates.makeAsyncIterator()
            _ = await changes.next()
            while !Task.isCancelled {
                do {
                    try await editing.drawings.open()
                    let sheets = try? await panels.sheets(), snapshot = await editing.session.current.snapshot
                    guard let self, !Task.isCancelled, !self.editorBridge.coordinator.isClosing, let drawing = panels.drawing else { return }
                    self.startFailure = nil
                    self.sidebar.model.settings.book = snapshot.bookID ?? snapshot.folder.path
                    self.canvasShows.bookOpened(id: snapshot.bookID, folder: snapshot.folder)
                    let info = sheets?.info ?? BookInfo(title: snapshot.folder.deletingPathExtension().lastPathComponent, hasCover: false)
                    self.jobs.note(revision: drawing.id, info: info)
                    self.showSheetWidth()
                    self.showAssets()
                    self.opened(sheets, draftKey: PageBook.viewKey(snapshot))
                    return
                } catch is CancellationError { return } catch {
                    guard let self, !Task.isCancelled, !self.editorBridge.coordinator.isClosing else { return }
                    if self.startFailure != error.localizedDescription { self.startFailed(error.localizedDescription) }
                }
                guard await changes.next() != nil else { return }
            }
        }
    }

    /// `sheets`: nil while nothing is known of what the template declares. Then the window begins without any.
    private func opened(_ sheets: ShownSheets?, draftKey: String) {
        editorBridge.drafts.load(key: draftKey)
        editorBridge.coordinator.bookOpened()
        showFirst(sheets)
        editorBridge.coordinator.hasSheets = workspace.sheets?.ids.isEmpty == false
        showEmptyBook()
        let restored = sheetToRestore
        sheetToRestore = nil
        guard editorBridge.coordinator.hasSheets else {
            // They may still come, once the template's declarations are known.
            sheetToSelect = restored
            return report("This book has no spreads yet.")
        }
        // A book opens on its first spread, as Electron's does, the cover being one click above it. One that macOS opens again is where it was.
        if let restored, let index = workspace.sheets?.ids.firstIndex(of: restored) {
            editorBridge.coordinator.setRequested(index)
            beginsAtSelection = true
        } else if editorBridge.coordinator.requested == 0, workspace.sheets?.ids.first == ".cover", (workspace.sheets?.ids.count ?? 0) > 1 {
            editorBridge.coordinator.setRequested(1)
        }
        drawFirstPreviews()
    }

    /// Shows other sheets in the sidebar and on the canvas. One that stays keeps its preview, wherever it is now, and a live editor its sheet; one that is new gets a placeholder.
    /// `dirty`: the sheets to draw again, nil for all. `placeholder`: how large one is, also in a canvas that is still empty; else as the first sheet there.
    func arrange(_ next: ShownSheets, dirty: Set<String>?, placeholder: CGSize? = nil, animated: Bool = false) {
        let ids = workspace.sheetIDs, nextIDs = next.state.ids, sheets = canvas.document.sheets
        let place = { (index: Int) in ids.indices.contains(index) ? nextIDs.firstIndex(of: ids[index]) : nil }
        let moved = ids != nextIDs
        // Before the window has them: the coordinator still counts by the old ones.
        editorBridge.coordinator.hasSheets = !nextIDs.isEmpty
        if moved { editorBridge.forgetSheets() }
        workspace.show(next)
        if moved {
            // As the page does for a selected sheet that is gone: the sheet now in its place.
            editorBridge.coordinator.sheetsChanged(selected: workspace.requestedIndex ?? max(0, min(editorBridge.requested, nextIDs.count - 1)), place: place)
            bookWindow.invalidateRestorableState()
        }
        let old = Dictionary(zip(ids, sheets), uniquingKeysWith: { first, _ in first })
        workspace.markDirty(dirty)
        sidebar.sync()
        chromeChanged()
        guard moved || placeholder != nil, let size = placeholder ?? sheets.first?.pixelSize else { return }
        if sheets.count != nextIDs.count { canvas.document.selection = -1 }
        showItems(nextIDs.enumerated().map { index, id in old[id] ?? SheetItem(url: previews.previewFile(index), placeholderSize: size) })
        canvas.document.selection = editorBridge.requested
        if animated { canvas.document.animateReorder(from: sheets.map(\.id)) }
        sidebar.sync()
        editorBridge.placeBrowser()
    }

    // MARK: - Asset strip

    /// Hides the strip, or brings a hidden one back in its last visible mode.
    @objc func toggleAssetStrip() {
        setAssetsMode(assetsMode == .hidden ? assetsLastVisibleMode : .hidden, animated: true)
    }

    @objc func chooseAssetsMode(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? PanelMode else { return }
        setAssetsMode(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // Nothing that changes the book runs in one that is open for reading only, or not open yet.
        if !acceptsEdits, let action = menuItem.action, [
            #selector(runImportPanel), #selector(importFromPhotos), #selector(importSelectedFromLightroom),
            #selector(retrySources), #selector(locateMissingAssets), #selector(locateChosenAsset), #selector(toggleCopiesImports),
            #selector(copyChosenIntoBook), #selector(copyAllIntoBook),
        ].contains(action) { return false }
        if let offered = offersPresentation(menuItem) ?? assetOperations.offers(menuItem) { return offered }
        switch menuItem.action {
        case #selector(toggleSidebarAction(_:)), #selector(chooseSidebarModeAction(_:)), #selector(focusSidebarAction(_:)):
            return sidebar.validateMenuItem(menuItem)
        case #selector(toggleInspectorAction(_:)), #selector(chooseInspectorModeAction(_:)):
            return inspector.validateMenuItem(menuItem)
        case #selector(chooseCanvasVertical(_:)), #selector(chooseCanvasGrid(_:)), #selector(chooseCanvasColumns(_:)),
             #selector(toggleCanvasGuides(_:)), #selector(toggleCanvasCover(_:)):
            return canvasShows.validateMenuItem(menuItem)
        case #selector(zoomInAction(_:)), #selector(zoomOutAction(_:)), #selector(zoomActualSizeAction(_:)):
            return shell.validateMenuItem(menuItem)
        default: break
        }
        if menuItem.action == #selector(exportContentPDF) { return jobs.canExport(cover: false) }
        if menuItem.action == #selector(exportCoverPDF) { return jobs.canExport(cover: true) }
        if menuItem.action == #selector(exportProofPDF) { return jobs.canExport(cover: false) }
        if menuItem.action == #selector(runSpreadCommand(_:)) {
            guard let command = menuItem.representedObject as? SpreadCommand else { return false }
            if command == .duplicate || command == .delete { menuItem.title = SpreadCommandRules.title(command == .delete ? "Delete" : "Duplicate", for: workspace.sheets(for: command).count) }
            return allows(command)
        }
        if menuItem.action == #selector(checkBook) { return editorBridge.coordinator.ready && !editorBridge.coordinator.isClosing }
        if menuItem.action == #selector(toggleAssetStrip) { menuItem.title = assetsVisible ? "Hide Assets" : "Show Assets" }
        if menuItem.action == #selector(toggleFocusMode) { menuItem.state = workspace.isFocusMode ? .on : .off }
        if menuItem.action == #selector(chooseAssetsMode(_:)) {
            menuItem.state = menuItem.representedObject as? PanelMode == assetsMode ? .on : .off
        }
        return true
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
            _ = bookWindow.makeFirstResponder(canvas)
        }
        layoutChanged()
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
        let before = assetStripBeforeDrag ?? assetStrip.model.viewOptions.height.map { CGFloat($0) } ?? AssetStripView.stripHeight
        assetStripBeforeDrag = before
        defer { if ended { assetStripBeforeDrag = nil } }
        if mode == .expanded { assetStrip.setPanelHeight(min(height, canvasColumn.bounds.height / 2), isOver: ended) }
        if mode != assetsMode { setAssetsMode(mode) }
        if mode != .expanded, ended { assetStrip.setPanelHeight(before, isOver: true) }
    }


    // MARK: - Layout picker

    /// Reads the selected sheet's layout state without disturbing the editor or the command in flight.
    func refreshLayouts() {
        if workspace.sheets?.ids.isEmpty == true { return inspector.showNoSheet() }
        guard let ids = workspace.sheets?.ids, ids.indices.contains(editorBridge.requested) else { return }
        showLayouts(of: ids[editorBridge.requested])
    }

    /// Reads the selected sheet's parameter state.
    func refreshInspector() {
        guard let ids = workspace.sheets?.ids, ids.indices.contains(editorBridge.requested) else { return }
        showInspector(of: ids[editorBridge.requested])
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
        conversionQuestion.dismiss?()
        previews.end()
        editorBridge.end()
    }

    /// The window is closed, with its document or while the book stays open in another window: ends what belongs to this window, and nothing of the book itself (`BookDocument.close`). What was
    /// entered here is in the book. Safe to call again.
    func closeWithDocument() {
        guard !isClosed else { return }
        isClosed = true
        editorBridge.coordinator.beginClosing()
        disconnectEditing()
        opening?.cancel()
        bookPresentation?.end()
        textEditors.end()
        assetManager?.close()
        jobs.end()
        check.close()
        canvasShows.end()
        assetsDue?.cancel()
        editorBridge.closePageChannel()
        tearDown()
        editorBridge.closeEditor()
        let sheetIDs = Set(canvas.document.sheets.map(\.id))
        canvas.document.sheets = []
        SheetImageCache.shared.evict(itemIDs: sheetIDs, owner: ObjectIdentifier(canvas.document))
        SidebarThumbnailStore.shared.evict(itemIDs: sheetIDs)
        let hasOthers = (NSDocumentController.shared as? BookDocumentController)?.books.contains { $0.books.contains { $0 !== self } } == true
        if !hasOthers {
            SheetImageCache.shared.clear()
            SidebarThumbnailStore.shared.clear()
            AssetThumbnailCache.shared.clear()
            AssetThumbnailCache.large.clear()
            ThumbnailLoader.clearCache()
            LayoutPreviewCache.shared.clear()
        }
        Task { [directory] in try? FileManager.default.removeItem(at: directory) }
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
