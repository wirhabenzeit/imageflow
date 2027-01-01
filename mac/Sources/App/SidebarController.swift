import AppKit
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowUI

/// The sidebar beside the canvas, and the book edits that are asked for there.
@MainActor
final class SidebarController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let list = ThumbnailSidebar(frame: .zero)
    var model: SidebarModel { list.model }
    var sheets: SheetListModel { list.model.list }
    /// Its place in the window.
    private var pane: SidePane!

    init(_ book: BookWindowController) {
        self.book = book
        super.init()
        model.onSelect = { [weak self] sheet in
            guard let self else { return }
            // The list may still show one that is gone.
            // `self.book`: the bare name is the initializer's, which the list would hold, and the window with it after it closes.
            guard let index = self.book.workspace.index(of: sheet) else { return sync() }
            // Before the one of them that is shown, so that they stay together.
            self.book.workspace.select(sheets.selection)
            navigate(index, animated: true)
        }
        model.onCommand = { [weak self] command, sheets in self?.perform(command, on: sheets) }
        model.onCheck = { [weak self] sheet in self?.book.jobs.checkByHand(scope: sheet) }
        // A setting of the book is one of no sheet, and needs no Inspector.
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
        guard book.acceptsEdits else {
            model.settings.revert()
            QuietChecks.beep()
            return
        }
        let edits = book.bookSettings, settings = model.settings, label = settings.state?.formats?.options.first { $0.id == format }?.label ?? format
        let shown = settings.basis?.book
        book.begin { [weak book] in
            if await edits.select(format: format, label: "Format changed to " + label, shown: shown) { return }
            settings.revert()
            book?.refreshBookSettings()
        }
    }

    /// A setting of the whole book, as one step of Undo. It is about no sheet: whether the Inspector shows one yet does not matter. `basis`: what its control showed. If the setting has another
    /// value since, whoever set it, the edit is refused (`BookSettingEdits`), and the control shows that value.
    func commitBookSetting(_ target: ParameterAddress, _ value: Value, _ basis: ControlBasis?) {
        guard book.acceptsEdits else {
            // A commit that could not run must not keep showing the value nothing took.
            model.settings.revert()
            book.refuse(InspectorController.notTaken)
            return
        }
        let edits = book.bookSettings, settings = model.settings
        let label = (settings.state?.field(target.editPath)?.label ?? target.key.text) + " updated"
        book.begin { [weak book] in
            if await edits.set(target, to: value, label: label, shown: basis?.book) { return }
            settings.revert(target.editPath)
            book?.refreshBookSettings()
        }
    }

    /// The settings of the whole book, as the window has read them (`BookWindowController.refreshBookSettings`). They are about no sheet.
    func applyBookSettings(_ state: InspectorForm, revision: String? = nil) {
        // As in the Inspector: controls that go enter what they hold back first.
        if !model.settings.keepsControls(for: state) { model.settings.commitPending() }
        model.settings.apply(state, revision: revision)
    }

    // MARK: - Modes

    func join(_ pane: SidePane) {
        self.pane = pane
        pane.willChange = { [weak self] next in
            guard let self, next == .hidden, self.hasFocus else { return }
            _ = self.book.bookWindow.makeFirstResponder(self.book.canvas)
        }
        pane.onMode = { [weak self] next in
            self?.model.isCompact = next == .compact
            self?.book.panelModeChanged()
        }
        pane.onSettled = { [weak self] in self?.book.panelsResized() }
    }

    var mode: PanelMode { pane.mode }
    var isRail: Bool { pane.isRail }
    var savedWidth: CGFloat { pane.savedWidth }
    /// The width the sidebar takes of the window: none while hidden.
    var occupiedWidth: CGFloat { pane.occupiedWidth }
    func setMode(_ next: PanelMode) { pane.set(next) }
    func show(_ mode: PanelMode, width: Double?) { pane.show(mode, width: width) }
    func toggle() { pane.toggle() }

    // The commands of the menu bar and the toolbar.
    @objc func toggleSidebarAction(_ sender: Any?) { toggle() }
    @objc func chooseSidebarModeAction(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? PanelMode else { return }
        pane.set(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(chooseSidebarModeAction(_:)): menuItem.state = menuItem.representedObject as? PanelMode == mode ? .on : .off
        case #selector(toggleSidebarAction(_:)): menuItem.title = mode == .hidden ? "Show Sidebar" : "Hide Sidebar"
        default: break
        }
        return true
    }

    var hasFocus: Bool {
        (book.bookWindow.firstResponder as? NSView)?.isDescendant(of: list) == true
    }

    func showSelectedTile() { if let index = sheets.currentIndex { sheets.reveal(index) } }

    @objc func focusSidebarAction(_ sender: Any?) { focus() }
    func focus() {
        if mode == .hidden { toggle() }
        list.focusList()
    }

    /// Shows the sheets as the window has them, with the pictures that the canvas shows of them.
    func sync() {
        guard let state = book.workspace.sheets, state.ids.count == book.canvas.document.sheets.count else { return }
        model.groupActions = { [weak self] ids in self?.book.workspace.shownSheets?.state.selections.actions(for: ids) ?? .init() }
        model.update(items: book.canvas.document.sheets, state: state, selection: book.editorBridge.requested)
        // The list may have selected new copies together.
        book.workspace.select(sheets.selection)
    }

    func navigate(_ index: Int, animated: Bool = false) {
        guard book.canvas.document.sheetFrames.indices.contains(index) else { sync(); return }
        book.inspector?.asset.hide()
        book.editorBridge.select(index)
        book.canvas.focusSheetForEditing(index, animated: animated)
        list.focusList()
    }

    /// Every menu, key, drag and button about spreads ends here, with the sheets it was offered for, and is asked again whether the book still takes it. If not, the list goes back to
    /// what the book has.
    func perform(_ command: SpreadCommand, on sheets: [String]) {
        guard SpreadCommandRules.allows(command, on: sheets, in: book.spreadContext) else {
            sync()
            return QuietChecks.beep()
        }
        if case .chooseLayout(let definition) = command, let sheet = sheets.first { return book.inspector.perform(definition: definition, sheet: sheet) }
        book.edit(command, sheets)
    }
}
