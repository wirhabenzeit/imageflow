import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowUI

/// The sidebar beside the canvas, and the book edits it makes: move, swap, undo and redo.
@MainActor
final class SidebarController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let list = ThumbnailSidebar(frame: .zero)
    /// The panes of the window: this one, the canvas and the inspector's.
    let split: WorkspaceShell
    private var pane: SidePane { split.sidebar }
    private(set) var state: SidebarState? { didSet { book.chromeChanged() } }

    /// Spreads whose preview is out of date after an edit (page numbers and template output can depend on position).
    private(set) var dirtyIDs = Set<String>()

    init(_ book: BookWindowController) {
        self.book = book
        split = WorkspaceShell(book: book, sidebar: list, content: book.canvasColumn, statusBar: book.statusBar, inspector: book.inspector.pane)
        super.init()
        pane.willChange = { [weak self] next in
            guard let self, next == .hidden, self.hasFocus else { return }
            self.book.window.makeFirstResponder(self.book.canvas)
        }
        pane.onMode = { [weak self] next in
            self?.list.compact = next == .compact
            self?.book.refreshChrome()
        }
        pane.onSettled = { [weak self] in self?.book.panelsResized() }
        split.onDrag = { [weak self] in self?.book.panelsResized() }
        book.inspector.join(split.inspector)

        list.onSelect = { [weak self] index in self?.navigate(index, animated: true) }
        list.onMove = { [weak self] from, to in self?.perform("move", sheet: from, target: to) }
        list.onSwap = { [weak self] index in self?.perform("swap", sheet: index) }
        list.onAction = { [weak self] op, sheet in self?.perform(op, sheet: sheet) }
        list.onCheck = { [weak self] sheet in self?.book.jobs.checkByHand(scope: sheet) }
        list.onGroupAction = { [weak self] op, ids in self?.book.editGroup(op, ids) }
        list.onChangeLayout = { [weak self] sheet, definition in
            self?.book.inspector.perform(definition: definition, sheet: sheet)
        }
        list.onHistory = { [weak self] op in
            guard let self else { return }
            self.perform(op, sheet: self.book.requested)
        }
        // The Book settings section commits through the inspector's own edit path: one undoable step.
        list.bookSettings.onChangeParameter = { [weak self] target, value, basis in
            self?.commitBookSetting(target, value, basis)
        }
        list.bookSettings.onChooseFile = { [weak self] types in await self?.book.chooseFile(of: types) }
        // A document editor's row opens that editor in the live editor, whatever the sheet draws.
        list.bookSettings.onOpenEditor = { [weak self] editor in
            self?.book.inspector.openDocumentEditor(editor)
        }
        // The Format selector changes the book's format as one undoable step.
        list.bookSettings.onChangeFormat = { [weak self] format in
            self?.commitFormat(format)
        }
    }

    /// The book's format from the Book settings' Format selector (Electron's changeFormat); a choice that could not run shows the format the book still has.
    private func commitFormat(_ format: String) {
        guard book.acceptsEdits, let state,
              state.ids.indices.contains(book.requested) else {
            list.bookSettings.revert()
            NSSound.beep()
            return
        }
        let editing = book.editing, settings = list.bookSettings, label = settings.state?.formats?.options.first { $0.id == format }?.label ?? format
        let shown = settings.basis?.book
        editing.begin {
            // As any setting of the whole book, it is the same one in any book.
            if await editing.edit([.selectFormat(ExactString(format))], label: "Format changed to " + label, basedOn: shown, ifStale: .apply) { return }
            settings.revert()
        }
    }

    /// A book setting from the sidebar's Book settings section: the inspector's own parameter edit, whose scope
    /// is the document, so it saves as one undoable step exactly as the inspector's does.
    private func commitBookSetting(_ target: ParameterAddress, _ value: Value, _ basis: ControlBasis?) {
        guard book.acceptsEdits, book.inspector.inspectorSheet != nil else {
            // A commit that could not run must not keep showing the value nothing took.
            list.bookSettings.revert()
            book.editing.refuse(InspectorController.notTaken)
            return
        }
        book.inspector.perform(target, value: value, basis: basis)
    }

    /// The document sections of an inspector state the window received: the Book settings section shows the
    /// same document parameters the inspector does, whichever sheet the state describes.
    func applyBookSettings(_ state: InspectorForm, revision: String? = nil) {
        // As in the Inspector: controls that go enter what they hold back first.
        if !list.bookSettings.keepsControls(for: state) { list.bookSettings.commitPending() }
        list.bookSettings.apply(state, revision: revision)
    }

    /// Builds the View menu: each panel's Show/Hide item and a submenu of its three modes, Compact on ⌃⌥⌘ and
    /// the same letter, the focus item and the zoom steps. The side panes' own toggles live in the window's
    /// toolbar (`WindowToolbar`) and the assets' in the status bar; they call the same actions.
    func installControls(menu: NSMenu) {
        let view = NSMenu(title: "View")
        let toggleItem = view.addItem(withTitle: "Hide Sidebar", action: #selector(toggle), keyEquivalent: "s")
        toggleItem.keyEquivalentModifierMask = [.control, .command]
        toggleItem.target = self
        view.addItem(withTitle: "Sidebar", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Sidebar", target: self, action: #selector(chooseMode(_:)), compactKey: "s")
        book.inspector.installControls(menu: view)
        let assetsItem = view.addItem(withTitle: "Hide Assets", action: #selector(BookWindowController.toggleAssetStrip),
                                      keyEquivalent: "3")
        assetsItem.keyEquivalentModifierMask = [.option, .command]
        assetsItem.target = book
        view.addItem(withTitle: "Assets", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Assets", target: book, action: #selector(BookWindowController.chooseAssetsMode(_:)),
                                      compactKey: "a")
        view.addItem(.separator())
        let focusItem = view.addItem(withTitle: "Focus Sidebar", action: #selector(focus), keyEquivalent: "1")
        focusItem.target = self
        view.addItem(.separator())
        book.canvasShows.installItems(in: view)
        let zoomOutItem = view.addItem(withTitle: "Zoom Out", action: #selector(WorkspaceShell.zoomOut),
                                       keyEquivalent: "-")
        zoomOutItem.keyEquivalentModifierMask = [.command]
        zoomOutItem.target = book.windowToolbar
        let zoomInItem = view.addItem(withTitle: "Zoom In", action: #selector(WorkspaceShell.zoomIn),
                                      keyEquivalent: "+")
        zoomInItem.keyEquivalentModifierMask = [.command]
        zoomInItem.target = book.windowToolbar
        // The same key without Shift, where + needs it.
        let zoomInKey = view.addItem(withTitle: "Zoom In", action: #selector(WorkspaceShell.zoomIn), keyEquivalent: "=")
        zoomInKey.keyEquivalentModifierMask = [.command]
        zoomInKey.target = book.windowToolbar
        // The characters themselves: AppKit would move them to other keys of keyboards where they need Shift (⌘! on a Swiss one).
        for item in [zoomInItem, zoomInKey] { item.allowsAutomaticKeyEquivalentLocalization = false }
        (zoomInKey.isHidden, zoomInKey.allowsKeyEquivalentWhenHidden) = (true, true)
        // 100% is the book's printed size on this display (⌘0); Zoom to Fit is ⌘9, as in the Electron app.
        let actualItem = view.addItem(withTitle: "Actual Size", action: #selector(WorkspaceShell.zoomActualSize),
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
        DocumentMenu.addFullScreen(to: view)
        menu.addItem(withTitle: "View", action: nil, keyEquivalent: "").submenu = view
    }

    // MARK: - Modes

    var mode: PanelMode { pane.mode }
    var isRail: Bool { pane.isRail }
    var savedWidth: CGFloat { pane.savedWidth }
    /// The width the sidebar takes of the window: none while hidden.
    var occupiedWidth: CGFloat { pane.occupiedWidth }
    func setMode(_ next: PanelMode) { pane.set(next) }
    @objc func toggle() { pane.toggle() }

    @objc func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PanelMode(rawValue: raw) else { return }
        pane.set(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(chooseMode(_:)) {
            menuItem.state = menuItem.representedObject as? String == mode.rawValue ? .on : .off
        }
        if menuItem.action == #selector(toggle) { menuItem.title = mode == .hidden ? "Show Sidebar" : "Hide Sidebar" }
        return true
    }

    /// The modes of the last window, once this one has its size.
    func restoreModes() {
        pane.restore()
        book.inspector.restoreMode()
        book.restoreAssetsMode()
    }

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
        list.canStartBook = state.isWithoutSpreads
        list.groupActions = { [weak self] ids in
            guard let actions = self?.book.shownSheets?.selections.actions(for: ids) else { return .none }
            return SidebarSheetActions(add: false, duplicate: actions.duplicate, delete: actions.delete, up: actions.up, down: actions.down, start: actions.start, end: actions.end)
        }
        list.update(items: book.canvas.document.sheets, state: state, selection: book.requested)
    }

    func navigate(_ index: Int, animated: Bool = false) {
        guard book.canvas.document.sheetFrames.indices.contains(index) else { sync(); return }
        book.inspector?.asset.hide()
        book.select(index)
        book.canvas.focusSheetForEditing(index, animated: animated)
        list.focusList()
    }

    func perform(_ op: String, sheet: Int, target: Int? = nil) {
        guard book.acceptsEdits, state != nil else { return }
        book.edit(op, sheet: sheet, target: target ?? sheet)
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
}
