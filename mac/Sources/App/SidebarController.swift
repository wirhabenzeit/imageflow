import AppKit
import ImageFlowBookCore
import ImageFlowEditing

/// The sidebar beside the canvas in a split view, and the book edits it makes: move, swap, undo and redo.
/// One edit runs at a time. It waits for the live editor to finish, then goes to the document service; while it
/// runs the sidebar shows as busy and ignores further edits.
@MainActor
final class SidebarController: NSObject, NSSplitViewDelegate, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let list = ThumbnailSidebar(frame: .zero)
    let split = PanelSplitView()
    /// The expanded width, kept while the sidebar is compact or hidden and restored when it expands again.
    private(set) var savedWidth: CGFloat = 210
    /// How the sidebar shows: expanded (thumbnails with labels and the header), the compact rail or hidden.
    private(set) var mode: PanelMode = .expanded { didSet { book.chromeChanged() } }
    /// The mode the toolbar toggle and ⌃⌘S bring a hidden sidebar back to.
    private var lastVisibleMode: PanelMode = .expanded
    /// Set while a menu, toolbar or restore moves the dividers, so the resize it causes is not read as a drag.
    private var settingMode = false
    private(set) var state: SidebarState? { didSet { book.chromeChanged() } }

    private struct Edit {
        let op: String
        let sheet: Int
        let target: Int
        let spread: String
        /// The format a "format" edit chooses.
        var format: String? = nil
    }
    private var edit: Edit? { didSet { book.chromeChanged() } }
    var busy: Bool { edit != nil }
    /// Spreads whose preview is out of date after an edit (page numbers and template output can depend on position).
    private(set) var dirtyIDs = Set<String>()

    static let minimumWidth: CGFloat = 150
    static let maximumWidth: CGFloat = 340
    static let minimumCanvasWidth: CGFloat = 340

    init(_ book: BookWindowController) {
        self.book = book
        super.init()
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.onDragEnded = { [weak self] in self?.dragEnded() }
        if let width = PanelPreferences.size("sidebar") {
            savedWidth = min(max(width, Self.minimumWidth), Self.maximumWidth)
        }
        split.frame = book.window.contentView!.bounds
        list.frame = NSRect(x: 0, y: 0, width: savedWidth, height: split.bounds.height)
        split.addArrangedSubview(list)
        // The canvas pane is the whole column: the canvas with the asset strip below it, so the thumbnail
        // sidebar spans the window's full height while the strip belongs to the canvas alone. The inspector's
        // pane joins at the right edge, so the window reads [sidebar | canvas | inspector].
        split.addArrangedSubview(book.canvasColumn)
        split.addArrangedSubview(book.inspector.pane)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 2)
        book.canvas.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumCanvasWidth).isActive = true
        split.setPosition(savedWidth, ofDividerAt: 0)
        split.setPosition(split.bounds.width - split.dividerThickness - InspectorController.defaultWidth,
                          ofDividerAt: 1)

        list.onSelect = { [weak self] index in self?.navigate(index, animated: true) }
        list.onMove = { [weak self] from, to in self?.perform("move", sheet: from, target: to) }
        list.onSwap = { [weak self] index in self?.perform("swap", sheet: index) }
        list.onAction = { [weak self] op, sheet in self?.perform(op, sheet: sheet) }
        list.onChangeLayout = { [weak self] sheet, definition in
            self?.book.inspector.perform(definition: definition, sheet: sheet)
        }
        list.onHistory = { [weak self] op in
            guard let self else { return }
            self.perform(op, sheet: self.book.requested)
        }
        // The Book settings section commits through the inspector's own edit path: one undoable step, queued
        // exactly like any other edit (the live editor finishes first).
        list.bookSettings.onChangeParameter = { [weak self] target, value, basis in
            self?.commitBookSetting(target, value, basis)
        }
        list.bookSettings.onChooseFile = { [weak self] types in await self?.book.chooseFile(of: types) }
        // A document editor's row opens that editor in the live editor, whatever the sheet draws.
        list.bookSettings.onOpenEditor = { [weak self] editor in
            self?.book.inspector.openDocumentEditor(editor)
        }
        // The Format selector changes the book's format as one undoable step, a sidebar edit like any other.
        list.bookSettings.onChangeFormat = { [weak self] format in
            self?.commitFormat(format)
        }
    }

    /// The book's format from the Book settings' Format selector (Electron's changeFormat): queued like any other
    /// edit, so the live editor finishes first; a choice that could not run shows the format the book still has.
    private func commitFormat(_ format: String) {
        guard book.acceptsEdits, !busy, !book.inspector.busy, let state,
              state.ids.indices.contains(book.requested) else {
            list.bookSettings.revert()
            NSSound.beep()
            return
        }
        if let editing = book.editing {
            let settings = list.bookSettings, label = settings.state?.formats?.options.first { $0.id == format }?.label ?? format
            let shown = settings.basis?.book
            return editing.begin {
                // As any setting of the whole book, it is the same one in any book.
                if await editing.edit([.selectFormat(ExactString(format))], label: "Format changed to " + label, basedOn: shown, ifStale: .apply) { return }
                settings.revert()
            }
        }
        edit = Edit(op: "format", sheet: book.requested, target: book.requested, spread: state.ids[book.requested],
                    format: format)
        book.cancelSettling()
        sync()
        book.advance()
    }

    /// A book setting from the sidebar's Book settings section: the inspector's own parameter edit, whose scope
    /// is the document, so it saves as one undoable step exactly as the inspector's does.
    private func commitBookSetting(_ target: ParameterAddress, _ value: Value, _ basis: ControlBasis?) {
        guard book.acceptsEdits, !busy, !book.inspector.busy, book.inspector.inspectorSheet != nil else {
            // A commit that could not run must not keep showing the value nothing took.
            list.bookSettings.revert()
            if let editing = book.editing { editing.refuse(InspectorController.notTaken) } else { NSSound.beep() }
            return
        }
        book.inspector.perform(target, value: value, basis: basis)
    }

    /// The document sections of an inspector state the window received: the Book settings section shows the
    /// same document parameters the inspector does, whichever sheet the state describes.
    func applyBookSettings(_ state: InspectorForm, revision: String? = nil) {
        // As in the Inspector: controls that go enter what they hold back first.
        if book.editing != nil, !list.bookSettings.keepsControls(for: state) { list.bookSettings.commitPending() }
        list.bookSettings.apply(state, revision: revision)
    }

    /// Builds the View menu: each panel's ⌃⌘ toggle and a submenu of its three modes, Compact on ⌃⌥⌘ and
    /// the same letter, the focus item and the zoom steps. The panels' own toggles live in the window's
    /// toolbar (`WindowToolbar`), which calls the same actions.
    func installControls(menu: NSMenu) {
        let view = NSMenu(title: "View")
        let toggleItem = view.addItem(withTitle: "Toggle Sidebar", action: #selector(toggle), keyEquivalent: "s")
        toggleItem.keyEquivalentModifierMask = [.control, .command]
        toggleItem.target = self
        view.addItem(withTitle: "Sidebar", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Sidebar", target: self, action: #selector(chooseMode(_:)), compactKey: "s")
        book.inspector.installControls(menu: view)
        let assetsItem = view.addItem(withTitle: "Toggle Assets", action: #selector(BookWindowController.toggleAssetStrip),
                                      keyEquivalent: "a")
        assetsItem.keyEquivalentModifierMask = [.control, .command]
        assetsItem.target = book
        view.addItem(withTitle: "Assets", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Assets", target: book, action: #selector(BookWindowController.chooseAssetsMode(_:)),
                                      compactKey: "a")
        view.addItem(.separator())
        let focusItem = view.addItem(withTitle: "Focus Sidebar", action: #selector(focus), keyEquivalent: "1")
        focusItem.target = self
        view.addItem(.separator())
        let zoomOutItem = view.addItem(withTitle: "Zoom Out", action: #selector(WindowToolbar.zoomOut),
                                       keyEquivalent: "-")
        zoomOutItem.keyEquivalentModifierMask = [.command]
        zoomOutItem.target = book.windowToolbar
        let zoomInItem = view.addItem(withTitle: "Zoom In", action: #selector(WindowToolbar.zoomIn),
                                      keyEquivalent: "=")
        zoomInItem.keyEquivalentModifierMask = [.command]
        zoomInItem.target = book.windowToolbar
        // 100% is the book's printed size on this display (⌘0); Zoom to Fit is ⌘9, as in the Electron app.
        let actualItem = view.addItem(withTitle: "Actual Size", action: #selector(WindowToolbar.zoomActualSize),
                                      keyEquivalent: "0")
        actualItem.keyEquivalentModifierMask = [.command]
        actualItem.target = book.windowToolbar
        let fitItem = view.addItem(withTitle: "Zoom to Fit", action: #selector(BookWindowController.resetZoomToFit),
                                   keyEquivalent: "9")
        fitItem.keyEquivalentModifierMask = [.command]
        fitItem.target = book
        view.addItem(.separator())
        let focusModeItem = view.addItem(withTitle: "Focus Mode", action: #selector(BookWindowController.toggleFocusMode),
                                         keyEquivalent: "0")
        focusModeItem.keyEquivalentModifierMask = [.option, .command]
        focusModeItem.target = book
        book.installPresentation(menu: view)
        menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = view
    }

    /// Divider 0 separates the sidebar from the canvas; divider 1 the canvas from the inspector's pane.
    /// Each keeps its expanded pane within its range (the sidebar 150–340, the inspector 210–360) and the
    /// canvas at its own minimum, but either side pane may be dragged on towards the window edge:
    /// `constrainSplitPosition` snaps such a drag to the compact rail or to nothing (`PanelMode.dragged`).
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if dividerIndex == 1 {
            // The canvas keeps its minimum width, and the pane never grows past its maximum.
            return max(occupiedWidth + splitView.dividerThickness + Self.minimumCanvasWidth,
                       splitView.bounds.width - splitView.dividerThickness - InspectorController.maximumWidth,
                       proposed)
        }
        return max(0, proposed)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if dividerIndex == 1 {
            return min(proposed, splitView.bounds.width - splitView.dividerThickness)
        }
        // The sidebar's divider leaves the canvas its minimum, and a visible inspector pane what it occupies.
        let inspector = book.inspector.occupiedWidth > 0 ? book.inspector.occupiedWidth + splitView.dividerThickness : 0
        return min(Self.maximumWidth, splitView.bounds.width - Self.minimumCanvasWidth - inspector - splitView.dividerThickness, proposed)
    }

    func splitView(_ splitView: NSSplitView, constrainSplitPosition proposed: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if dividerIndex == 1 {
            let edge = splitView.bounds.width - splitView.dividerThickness
            return edge - PanelMode.dragged(extent: edge - proposed, minimum: InspectorController.minimumWidth).extent
        }
        return PanelMode.dragged(extent: proposed, minimum: Self.minimumWidth).extent
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view === book.canvasColumn
    }


    /// A divider drag that snapped into another mode switches the panel's presentation as it goes, so the
    /// rail shows its thumbnails-only tiles the moment the divider lands on it.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !settingMode, split.isDragging else { return }
        let sidebarMode = list.isHidden ? PanelMode.hidden : PanelMode.measured(list.frame.width)
        if sidebarMode != mode { apply(sidebarMode) }
        let pane = book.inspector.pane
        let inspectorMode = pane.isHidden ? PanelMode.hidden : PanelMode.measured(pane.frame.width)
        if inspectorMode != book.inspector.mode { book.inspector.apply(inspectorMode) }
        book.panelsResized()
    }

    /// A drag that ended on nothing hides the pane for real, as the menu does, so it leaves the key view loop;
    /// one that ended expanded remembers its width.
    private func dragEnded() {
        if mode == .hidden, !list.isHidden {
            if hasFocus { book.window.makeFirstResponder(book.canvas) }
            list.isHidden = true
        }
        if mode == .expanded { noteExpandedWidth(list.frame.width) }
        let inspector: InspectorController = book.inspector
        if inspector.mode == .hidden, !inspector.pane.isHidden {
            if inspector.hasFocus { book.window.makeFirstResponder(book.canvas) }
            inspector.pane.isHidden = true
        }
        if inspector.mode == .expanded { inspector.noteExpandedWidth(inspector.pane.frame.width) }
        split.adjustSubviews()
        book.panelsResized()
    }

    // MARK: - Modes

    /// Hidden goes back to the last visible mode; any visible mode hides.
    @objc func toggle() {
        setMode(mode == .hidden ? lastVisibleMode : .hidden)
    }

    @objc func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PanelMode(rawValue: raw) else { return }
        setMode(mode)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(chooseMode(_:)) {
            menuItem.state = menuItem.representedObject as? String == mode.rawValue ? .on : .off
        }
        return true
    }

    /// The modes saved by an earlier launch — the sidebar's, the inspector's and the asset strip's — once the
    /// window has its size.
    func restoreModes() {
        if let saved = PanelPreferences.mode("sidebar"), saved != mode { setMode(saved) }
        book.inspector.restoreMode()
        book.restoreAssetsMode()
    }

    /// Shows the sidebar in `next`: the rail is `PanelMode.compactExtent` wide; expanding restores the
    /// remembered width, leaving the canvas its minimum.
    func setMode(_ next: PanelMode) {
        settingMode = true
        defer { settingMode = false }
        if mode == .expanded, !list.isHidden, list.frame.width >= Self.minimumWidth { savedWidth = list.frame.width }
        if next == .hidden, hasFocus { book.window.makeFirstResponder(book.canvas) }
        apply(next)
        if next != .hidden {
            list.isHidden = false
            let width = next == .compact ? PanelMode.compactExtent : savedWidth
            split.setPosition(min(width, split.bounds.width - Self.minimumCanvasWidth - 1), ofDividerAt: 0)
        } else {
            list.isHidden = true
        }
        split.adjustSubviews()
        book.panelsResized()
    }

    /// Takes on `next` without moving the divider: the list's presentation, the remembered modes and the
    /// preferences. The chrome follows: the toolbar's tooltip names the mode it is in now.
    private func apply(_ next: PanelMode) {
        if next != .hidden { lastVisibleMode = next }
        mode = next
        list.compact = next == .compact
        PanelPreferences.save("sidebar", mode: next, size: savedWidth)
        book.refreshChrome()
    }

    private func noteExpandedWidth(_ width: CGFloat) {
        guard width >= Self.minimumWidth - 0.5 else { return }
        savedWidth = width
        PanelPreferences.save("sidebar", mode: mode, size: width)
    }

    /// The width the sidebar takes in the split: none while hidden.
    var occupiedWidth: CGFloat { mode == .hidden || list.isHidden ? 0 : list.frame.width }

    var hasFocus: Bool {
        (book.window.firstResponder as? NSView)?.isDescendant(of: list) == true
    }

    @objc func focus() {
        if mode == .hidden { toggle() }
        list.focusList()
    }

    func accept(_ next: SidebarState?) {
        if let next { state = next }
        sync()
    }

    /// The sheets are others: every sheet's preview is out of date. `dirty`: only those, besides the ones that were.
    func bookChanged(_ next: SidebarState, dirty: Set<String>? = nil) {
        dirtyIDs = dirty.map { dirtyIDs.union($0).intersection(next.ids) } ?? Set(next.ids)
        accept(next)
    }
    func markDirty(_ ids: Set<String>) { dirtyIDs.formUnion(ids) }

    func sync() {
        guard let state, state.ids.count == book.canvas.document.sheets.count else { return }
        list.canStartBook = book.editing != nil && state.isWithoutSpreads
        list.update(items: book.canvas.document.sheets, state: state, selection: book.requested, busy: busy)
    }

    func navigate(_ index: Int, animated: Bool = false) {
        guard !busy, book.canvas.document.sheetFrames.indices.contains(index) else { sync(); return }
        book.select(index)
        book.canvas.focusSheetForEditing(index, animated: animated)
        list.focusList()
    }

    func perform(_ op: String, sheet: Int, target: Int? = nil) {
        guard book.acceptsEdits, !busy, let state else { return }
        if let editing = book.editing { return book.edit(op, sheet: sheet, target: target ?? sheet, in: editing) }
        guard state.ids.indices.contains(sheet), state.ids.indices.contains(target ?? sheet) else { return }
        edit = Edit(op: op, sheet: sheet, target: target ?? sheet, spread: state.ids[sheet])
        book.cancelSettling()
        sync()
        book.advance()
    }

    /// An edit of the sidebar that has not been sent, as the window tells of it when the service ends; one the service
    /// holds (`sending` is a sidebar command) is told with that request instead.
    func waitingLoss(sending operation: DocumentCoordinator.Operation?) -> LostRequest<ParameterValue>? {
        guard let edit, DocumentCoordinator.Operation.heldBack(by: [.sidebar], whileSending: operation) else { return nil }
        let names = ["move": "Move Spread", "swap": "Swap Pages", "undo": "Undo", "redo": "Redo", "add": "Add Spread",
                     "duplicate": "Duplicate Spread", "delete": "Delete Spread", "start": "Move Spread to Start",
                     "end": "Move Spread to End", "format": "The format change"]
        return .notSent((names[edit.op] ?? "Your last change to the spreads") + " was not applied")
    }

    func sendEdit() {
        guard let edit else { return }
        let (sheet, spread, revision) = (edit.sheet, edit.spread, book.currentRevision)
        switch edit.op {
        case "move":
            book.sendSidebarEdit(sheet, MoveSpreadRequest(sheet: sheet, spread: spread, revision: revision, target: edit.target))
        case "swap": book.sendSidebarEdit(sheet, SwapSpreadPagesRequest(sheet: sheet, spread: spread, revision: revision))
        case "undo": book.sendSidebarEdit(sheet, UndoRequest(sheet: sheet, spread: spread, revision: revision))
        case "redo": book.sendSidebarEdit(sheet, RedoRequest(sheet: sheet, spread: spread, revision: revision))
        case "add": book.sendSidebarEdit(sheet, AddSpreadRequest(sheet: sheet, spread: spread, revision: revision))
        case "duplicate": book.sendSidebarEdit(sheet, DuplicateSpreadRequest(sheet: sheet, spread: spread, revision: revision))
        case "delete": book.sendSidebarEdit(sheet, DeleteSpreadRequest(sheet: sheet, spread: spread, revision: revision))
        case "start": book.sendSidebarEdit(sheet, MoveSpreadToStartRequest(sheet: sheet, spread: spread, revision: revision))
        case "end": book.sendSidebarEdit(sheet, MoveSpreadToEndRequest(sheet: sheet, spread: spread, revision: revision))
        case "format":
            book.sendSidebarEdit(sheet, ChangeFormatRequest(sheet: sheet, spread: spread, revision: revision,
                                                            format: edit.format ?? ""))
        default: fail("Unknown sidebar edit: \(edit.op)")
        }
    }

    func fail(_ message: String) {
        edit = nil
        sync()
        book.report(message)
        NSSound.beep()
    }

    /// The coordinator already reported the failure; drop the pending edit and alert, without reporting twice.
    func abandon(_ message: String) {
        edit = nil
        sync()
        NSSound.beep()
    }

    func receive(_ result: Result<BookEdit, ServiceFailure>) {
        guard edit != nil else { return }
        let reply: BookEdit
        switch result {
        case .success(let value): reply = value
        case .failure(let failure):
            fail(failure.message)
            return
        }
        // A quick action changes the set of sheets (an added or deleted spread), so the reply is consistent when
        // it agrees with the previews and names a sheet, not when it is a permutation of the previous order.
        let (next, urls, selected) = (reply.sidebar, reply.previews, reply.sheet)
        guard let previous = state, next.ids.count == urls.count,
              next.ids.indices.contains(selected) || (next.ids.isEmpty && selected == 0),
              Set(previous.ids).count == previous.ids.count,
              previous.ids.count == book.canvas.document.sheets.count else {
            fail("The document service sent an inconsistent sidebar state.")
            return
        }
        // Previews stay with their spread. The service names the spreads whose output changed; history conservatively
        // names every spread, so undoing a swap after navigating elsewhere refreshes the spread it changed too.
        let old = Dictionary(uniqueKeysWithValues: zip(previous.ids, book.canvas.document.sheets))
        let nextIDs = Set(next.ids)
        for id in reply.affectedSpreadIDs where nextIDs.contains(id) { dirtyIDs.insert(id) }
        for id in next.ids where old[id]?.isReadable != true {
            dirtyIDs.insert(id)
        }
        if next.ids.indices.contains(selected) { dirtyIDs.insert(next.ids[selected]) }
        state = next
        self.edit = nil
        // A saved edit whose template cannot be read says so.
        if let message = reply.message { book.report(message) }
        book.previewURLs = urls
        book.currentRevision = reply.revision
        book.requested = selected
        if book.canvas.document.sheets.count != next.ids.count {
            book.canvas.document.selection = -1
        } else {
            book.canvas.document.selection = selected
        }
        let before = book.canvas.document.sheets.map(\.id)
        // A sheet that keeps its identity keeps its item; a sheet that did not exist before (an added or
        // duplicated spread) starts as a placeholder at its preview file, which the preview pass renders.
        let reference = book.canvas.document.sheets.first?.pixelSize ?? CGSize(width: 2400, height: 1600)
        book.showItems(next.ids.enumerated().map { index, id in
            old[id] ?? SheetItem(url: book.previewFile(index), placeholderSize: reference)
        })
        // While the window is closing this reply only drains the queued edit: no reorder animation, no
        // navigation and no preview pass on the way out.
        guard !book.coordinator.isClosing else { return }
        // Slide the sheets to their new places and scroll there, instead of jumping.
        book.canvas.document.animateReorder(from: before)
        if next.ids.indices.contains(selected) {
            navigate(selected, animated: true)
        } else {
            sync()
        }
        refresh(urls, ids: next.ids, first: min(selected, max(0, next.ids.count - 1)))
    }

    func previewReady(_ index: Int) {
        if let state, state.ids.indices.contains(index) { dirtyIDs.remove(state.ids[index]) }
        sync()
    }

    /// The sheet's preview lacks pictures its template draws: it is owed another, by a pass that replaces this one too.
    func previewOwed(_ index: Int) {
        if let state, state.ids.indices.contains(index) { dirtyIDs.insert(state.ids[index]) }
        sync()
    }

    func isPreviewOwed(_ index: Int) -> Bool {
        guard let state, state.ids.indices.contains(index) else { return false }
        return dirtyIDs.contains(state.ids[index])
    }

    private func refresh(_ urls: [String], ids: [String], first: Int) {
        let dirty = Set(ids.indices.filter { dirtyIDs.contains(ids[$0]) })
        guard !dirty.isEmpty else { return }
        book.beginPreviewPass(urls, first: first, refreshing: dirty)
    }
}

/// The window's split view, telling its controller when a divider drag ends: `NSSplitView` tracks the drag
/// inside `mouseDown`, which returns on mouse up.
final class PanelSplitView: NSSplitView {
    var onDragEnded: (() -> Void)?
    private(set) var isDragging = false

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        super.mouseDown(with: event)
        isDragging = false
        onDragEnded?()
    }
}
