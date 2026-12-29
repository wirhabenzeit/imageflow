import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowUI

/// The sidebar beside the canvas, and the book edits it makes: move, swap, undo and redo.
@MainActor
final class SidebarController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let list = ThumbnailSidebar(frame: .zero)
    var model: SidebarModel { list.model }
    var sheets: SheetListModel { list.model.list }
    /// The panes of the window: this one, the canvas and the inspector's.
    let split: WorkspaceShell
    private var pane: SidePane { split.sidebar }
    private(set) var state: SidebarState? { didSet { book.chromeChanged() } }

    /// The sheets that the list has rows for.
    private var listed: [String] = []

    /// Spreads whose preview is out of date after an edit (page numbers and template output can depend on position).
    private(set) var dirtyIDs = Set<String>()

    init(_ book: BookWindowController) {
        self.book = book
        split = WorkspaceShell(book: book, sidebar: list, content: book.canvasColumn, statusBar: book.statusBar, inspector: book.inspector.pane)
        super.init()
        pane.willChange = { [weak self] next in
            guard let self, next == .hidden, self.hasFocus else { return }
            self.book.bookWindow.makeFirstResponder(self.book.canvas)
        }
        pane.onMode = { [weak self] next in
            self?.model.isCompact = next == .compact
            self?.book.refreshChrome()
        }
        pane.onSettled = { [weak self] in self?.book.panelsResized() }
        split.onDrag = { [weak self] in self?.book.panelsResized() }
        book.inspector.join(split.inspector)

        model.onSelect = { [weak self] index in self?.navigate(index, animated: true) }
        model.onMove = { [weak self] from, to in self?.perform("move", listed: from, target: to) }
        model.onSwap = { [weak self] index in self?.perform("swap", listed: index) }
        model.onAction = { [weak self] op, sheet in self?.perform(op, listed: sheet) }
        model.onCheck = { [weak self] sheet in self?.book.jobs.checkByHand(scope: sheet) }
        model.onGroupAction = { [weak self] op, ids in
            guard let self, let command = SpreadCommand(op), self.takes(command, on: ids) else { return }
            self.book.editGroup(op, ids)
        }
        model.onChangeLayout = { [weak self] sheet, definition in
            guard let self, let id = self.listedID(sheet), self.takes(.chooseLayout(definition), on: [id]), let index = self.state?.ids.firstIndex(of: id) else { return }
            self.book.inspector.perform(definition: definition, sheet: index)
        }
        model.onHistory = { [weak self] op in
            guard let self else { return }
            self.perform(op, sheet: self.book.requested)
        }
        // The Book settings section commits through the inspector's own edit path: one undoable step.
        model.settings.onChangeParameter = { [weak self] target, value, basis in
            self?.commitBookSetting(target, value, basis)
        }
        model.settings.onChooseFile = { [weak self] types in await self?.book.chooseFile(of: types) }
        // A document editor's row opens that editor in the live editor, whatever the sheet draws.
        model.settings.onOpenEditor = { [weak self] editor in
            self?.book.inspector.openDocumentEditor(editor)
        }
        // The Format selector changes the book's format as one undoable step.
        model.settings.onChangeFormat = { [weak self] format in
            self?.commitFormat(format)
        }
    }

    /// The book's format from the Book settings' Format selector (Electron's changeFormat); a choice that could not run shows the format the book still has.
    private func commitFormat(_ format: String) {
        guard book.acceptsEdits, let state,
              state.ids.indices.contains(book.requested) else {
            model.settings.revert()
            QuietChecks.beep()
            return
        }
        let editing = book.editing, settings = model.settings, label = settings.state?.formats?.options.first { $0.id == format }?.label ?? format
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
            model.settings.revert()
            book.editing.refuse(InspectorController.notTaken)
            return
        }
        book.inspector.perform(target, value: value, basis: basis)
    }

    /// The document sections of an inspector state the window received: the Book settings section shows the
    /// same document parameters the inspector does, whichever sheet the state describes.
    func applyBookSettings(_ state: InspectorForm, revision: String? = nil) {
        // As in the Inspector: controls that go enter what they hold back first.
        if !model.settings.keepsControls(for: state) { model.settings.commitPending() }
        model.settings.apply(state, revision: revision)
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
        if menuItem.action == #selector(chooseMode(_:)) || menuItem.action == #selector(BookWindowController.chooseSidebarModeAction(_:)) {
            menuItem.state = menuItem.representedObject as? String == mode.rawValue ? .on : .off
        }
        if menuItem.action == #selector(toggle) || menuItem.action == #selector(BookWindowController.toggleSidebarAction(_:)) {
            menuItem.title = mode == .hidden ? "Show Sidebar" : "Hide Sidebar"
        }
        return true
    }

    /// The modes of the last window, once this one has its size.
    func restoreModes() {
        pane.restore()
        book.inspector.restoreMode()
        book.restoreAssetsMode()
    }

    var hasFocus: Bool {
        (book.bookWindow.firstResponder as? NSView)?.isDescendant(of: list) == true
    }

    func showSelectedTile() { if let index = sheets.currentIndex { sheets.reveal(index) } }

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
        model.canStartBook = state.isWithoutSpreads
        model.groupActions = { [weak self] ids in
            guard let actions = self?.book.shownSheets?.selections.actions(for: ids) else { return .none }
            return SidebarSheetActions(add: false, duplicate: actions.duplicate, delete: actions.delete, up: actions.up, down: actions.down, start: actions.start, end: actions.end)
        }
        listed = state.ids
        model.update(items: book.canvas.document.sheets, state: state, selection: book.requested)
    }

    func navigate(_ index: Int, animated: Bool = false) {
        guard book.canvas.document.sheetFrames.indices.contains(index) else { sync(); return }
        book.inspector?.asset.hide()
        book.select(index)
        book.canvas.focusSheetForEditing(index, animated: animated)
        list.focusList()
    }

    /// What is asked for a sheet of the book as it is now.
    func perform(_ op: String, sheet: Int, target: Int? = nil) { perform(op, on: state.flatMap { $0.ids.indices.contains(sheet) ? $0.ids[sheet] : nil }, target: target) }

    /// The same for a row of the list, which may lag behind the book: until its pictures are placed it shows the sheets there were.
    private func perform(_ op: String, listed row: Int, target: Int? = nil) { perform(op, on: listedID(row), target: target, listed: listed) }
    private func listedID(_ row: Int) -> String? { listed.indices.contains(row) ? listed[row] : nil }

    /// Every menu, key, drag and button about one spread ends here, and is asked again whether the book still takes it.
    private func perform(_ op: String, on id: String?, target: Int?, listed: [String]? = nil) {
        guard book.acceptsEdits, let state else { return }
        // Undo, Redo and what this version has not are about no sheet.
        guard let command = SpreadCommand(op, target: target) else { return book.edit(op, sheet: book.requested, target: book.requested) }
        guard takes(command, on: id.map { [$0] } ?? [], listed: listed) else { return }
        // The first spread of a book is behind none.
        let sheet = id.flatMap { state.ids.firstIndex(of: $0) } ?? 0
        book.edit(op, sheet: sheet, target: target ?? sheet)
    }
    /// Otherwise the list goes back to what the book has.
    private func takes(_ command: SpreadCommand, on ids: [String], listed: [String]? = nil) -> Bool {
        if SpreadCommandRules.allows(command, on: ids, listed: listed, in: book.spreadContext) { return true }
        sync()
        QuietChecks.beep()
        return false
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
