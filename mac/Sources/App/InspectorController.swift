import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowUI

/// The inspector pane at the window's right edge, and the edits it makes: page-layout switches and parameter
/// changes.
@MainActor
final class InspectorController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let sections = InspectorSections()
    let layoutPicker = LayoutPickerView(frame: .zero)
    /// What the split view holds.
    let pane: InspectorPane
    let kept: InspectorKept
    let asset: InspectorAsset
    /// Its place in the window.
    private var side: SidePane!
    /// The sheet whose layouts the picker state describes — the sheet a clicked choice switches.
    private(set) var stateSheet: Int?
    /// The files of the book, for a setting that names one.
    private(set) var files: [InspectorForm.File] = []
    /// Of which book the picker's state is.
    private var layoutsRevision: BookRevision?
    /// The sheet the parameter inspector's state describes — the sheet a family choice or a parameter changes.
    private(set) var inspectorSheet: Int?
    /// The parameter state last applied.
    private var inspectorState: InspectorForm?
    /// Answers about the panels may overtake each other: an older one never takes the place of a newer one.
    var layoutsTurn = PanelTurn(), inspectorTurn = PanelTurn()
    /// The box identity the crop editor publishes on the edit bar, while its photo is selected.
    private struct PhotoSelection: Equatable {
        let spread: String
        let page: String?
        let box: String
        let attached: [String]
    }
    private var photoSelection: PhotoSelection?
    private var selectedPhotoState: InspectorForm?
    /// Whether the selected-photo section is active (a crop editor is open on the canvas).
    var selectionActive: Bool { photoSelection != nil }

    private enum Change {
        case layout(definition: String)
        case parameter(ParameterAddress, value: Value)
        case selectedParameter(ParameterAddress, value: Value, selection: PhotoSelection)
        case replacePhoto(photo: String, selection: PhotoSelection)
    }

    init(_ book: BookWindowController) {
        self.book = book
        kept = InspectorKept(book, sections)
        asset = InspectorAsset(book, sections)
        pane = InspectorPane(sections, picker: layoutPicker)
        super.init()
        for fold in [sections.layouts, sections.contents.fold] { fold.onChange = { [weak self] in self?.tilesMayBeDue() } }
        layoutPicker.onChooseLayout = { [weak self] definition in self?.perform(definition) }
        // A content row selects its element on the canvas: the live editor opens the editor a click on the
        // box itself would (editor-bridge.js replays a click at a point the frame picks inside it).
        sections.contents.onSelect = { [weak self] item in self?.selectContent(item) }
        sections.contents.thumbnailPath = { [weak book] photo in
            book?.assets?.photos.first { $0.id == photo }?.thumbnailPath
        }
        // A family axis switches the layout through the very path a picker tile does.
        sections.parameters.onChooseLayout = { [weak self] definition in self?.performFamilyChoice(definition) }
        sections.parameters.onChangeParameter = { [weak self] target, value, basis in self?.perform(target, value: value, basis: basis) }
        sections.parameters.onChooseFile = { [weak book] types in await book?.chooseFile(of: types) }
        sections.photo.onChooseFile = { [weak book] types in await book?.chooseFile(of: types) }
        // The selected-photo section: its photo picker sees the strip's photos; Replace, caption and field commits
        // run through the same edit paths as the rest of the inspector.
        sections.photo.photoChoices = { [weak book] in
            guard let book, let photos = book.assets?.photos else { return [] }
            return photos.map { photo in
                PhotoChoice(id: photo.id, title: photo.title, isEnabled: (photo.sourceState ?? "available") == "available")
            }
        }
        sections.photo.thumbnailPath = { [weak book] photo in
            book?.assets?.photos.first { $0.id == photo }?.thumbnailPath
        }
        sections.photo.onReplacePhoto = { [weak self] photo in self?.replacePhoto(photo) }
        book.editBar.settings.photo = sections.photo
        sections.contents.onRemove = { [weak self] photo, set in self?.remove(photo, from: set) }
        sections.parameters.onReset = { [weak self] in self?.reset($0) }
        sections.photo.onOpenCaption = { [weak book] in book?.performEditBarAction("caption", nil) }
        sections.photo.onChangeParameter = { [weak self] target, value, basis in self?.changeSelectedParameter(target, value, basis) }
    }

    /// The View menu items the caller hands over: the ⌥⌘I item and the Inspector submenu of modes. The
    /// pane's own toggle lives in the window's toolbar (`WindowToolbar`), which calls the same actions.
    func installControls(menu viewMenu: NSMenu) {
        let item = viewMenu.addItem(withTitle: "Hide Inspector", action: #selector(toggle), keyEquivalent: "i")
        item.keyEquivalentModifierMask = [.option, .command]
        item.target = self
        viewMenu.addItem(withTitle: "Inspector", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Inspector", target: self, action: #selector(chooseMode(_:)), compactKey: "i")
    }

    // MARK: - Modes

    var mode: PanelMode { side.mode }
    var savedWidth: CGFloat { side.savedWidth }
    var isShown: Bool { side.isShown }
    /// The width the pane takes of the window: none while hidden.
    var occupiedWidth: CGFloat { side.occupiedWidth }
    func setMode(_ next: PanelMode) { side.set(next) }
    func restoreMode() { side.restore() }
    @objc func toggle() { side.toggle() }

    @objc func chooseMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = PanelMode(rawValue: raw) else { return }
        side.set(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(chooseMode(_:)) {
            menuItem.state = menuItem.representedObject as? String == mode.rawValue ? .on : .off
        }
        if menuItem.action == #selector(toggle) { menuItem.title = mode == .hidden ? "Show Inspector" : "Hide Inspector" }
        return true
    }

    func join(_ side: SidePane) {
        self.side = side
        book.editBar.settings.showsPhotoSettings = side.mode != .expanded
        side.willChange = { [weak self] next in
            guard let self, next == .hidden, self.hasFocus else { return }
            self.book.window.makeFirstResponder(self.book.canvas)
        }
        side.onMode = { [weak self] next in
            guard let self else { return }
            self.layoutPicker.compact = next == .compact
            self.sections.isCompact = next == .compact
            self.book.editBar.settings.showsPhotoSettings = next != .expanded
            self.book.refreshChrome()
            self.tilesMayBeDue()
        }
        side.onSettled = { [weak self] in self?.book.panelsResized() }
    }

    var hasFocus: Bool {
        (book.window.firstResponder as? NSView)?.isDescendant(of: pane) == true
    }

    // MARK: - Layout state

    /// Applies a state reply for `sheet`: cached previews paint at once, and a spread the cache cannot answer
    /// asks the book for a fresh batch — unless that very batch is already rendering.
    func applyLayouts(_ state: LayoutsState, for sheet: Int, revision: BookRevision? = nil) {
        stateSheet = sheet
        layoutsRevision = revision
        let hasBatch = !state.previewKey.isEmpty && !state.batchRenderURL.isEmpty && !state.choices.isEmpty
        layoutsPreviewKey = hasBatch ? state.previewKey : nil
        let cached = LayoutPreviewCache.shared.cached(for: state.previewKey)
        layoutPicker.apply(state, images: cached)
        if cached != nil { book.tileClock?.finish(cached: true) }
        refreshContents()
        tilesAreDue = false
        if hasBatch, cached == nil || LayoutPreviewCache.shared.isOwed(state.previewKey), state.previewKey != book.renderingLayoutKey {
            if needsTiles { book.renderLayoutPreviews(state, sheet: sheet) } else { tilesAreDue = true }
        }
    }
    /// Whether anything in view comes from the batch: the tiles. Drawing it takes some tenths of a second of work, after every edit.
    private var needsTiles: Bool { mode == .compact || mode == .expanded && sections.layouts.isOpen }
    /// The preview key of the currently shown layouts state, when it has a renderable batch.
    private var layoutsPreviewKey: String?
    /// Whether the currently shown layouts key is missing from cache or still owed its second pass (e.g. maps).
    private var isCurrentLayoutDue: Bool {
        guard let key = layoutsPreviewKey else { return false }
        return LayoutPreviewCache.shared.cached(for: key) == nil || LayoutPreviewCache.shared.isOwed(key)
    }
    /// The sheet's tiles were not drawn because nobody would have seen them.
    private var tilesAreDue = false
    private func tilesMayBeDue() {
        if !needsTiles {
            // Remember to redraw on reopen if a batch (initial tiles or the second map pass) was in flight
            // or the current key is uncached/owed before cancelling and closing the renderer.
            if book.renderingLayoutKey != nil || isCurrentLayoutDue {
                tilesAreDue = true
            }
            // Release the hidden layout renderer process while layouts are hidden or collapsed.
            book.closeLayoutPreviewRenderer()
            return
        }
        guard tilesAreDue || isCurrentLayoutDue else { return }
        tilesAreDue = false
        // Asked again: the address of the batch is of the book as it was then.
        book.refreshLayouts()
    }

    /// Applies a parameter state reply for `sheet`: values and visibility refresh in place, and the controls
    /// rebuild only when the schema changed. The same reply carries the spread's contents, which fill the
    /// On-this-spread section.
    func applyInspector(_ state: InspectorForm, for sheet: Int, revision: String? = nil) {
        files = state.files ?? files
        // Controls that go enter what they hold back first, as a change of what they showed.
        if !sections.parameters.keepsControls(for: state) { sections.parameters.commitPending() }
        inspectorSheet = sheet
        inspectorState = state
        sections.parameters.apply(state, revision: revision)
        refreshContents()
        if let selected = state.selectedPhoto, let selection = photoSelection,
           state.spreadId == selection.spread, selected.box == selection.box, state.page == selection.page {
            if !sections.photo.keepsControls(for: state) { sections.photo.commitPending() }
            selectedPhotoState = state
            sections.photo.apply(state, revision: revision)
        }
    }

    /// Tracks the crop editor's published state: an open crop editor names its box (and attached edit paths), which
    /// shows the selected-photo section and asks for its schema and values; closing it hides the section
    /// and restores the spread inspector.
    func updateEditBarState(_ state: EditBarState) {
        let next: PhotoSelection?
        if state.kind == .crop, let spread = state.spread, !spread.isEmpty,
           let box = state.box, !box.isEmpty {
            next = PhotoSelection(spread: spread, page: state.page, box: box, attached: state.attached)
        } else {
            next = nil
        }
        // An editor on the sheet is open.
        if state.kind != .none { asset.hide() }
        guard next != photoSelection else { return }
        sections.photo.commitPending()
        photoSelection = next
        sections.isPhotoSelected = next != nil
        selectedPhotoState = nil
        sections.photo.apply(nil)
        guard let next else { return }
        pane.scroll(to: 0)
        book.showInspector(of: next.spread)
    }

    /// The photo that is selected, if it is on this sheet.
    func selectedPlace(on sheet: String) -> PhotoPlace? {
        photoSelection.flatMap { $0.spread == sheet ? PhotoPlace(page: $0.page, box: $0.box, attached: $0.attached) : nil }
    }

    /// The book has no sheet left: nothing of the last one stays to be changed.
    func showNoSheet() {
        (stateSheet, inspectorSheet, inspectorState, layoutsRevision, layoutsPreviewKey) = (nil, nil, nil, nil, nil)
        tilesAreDue = false
        photoSelection = nil
        sections.isPhotoSelected = false
        selectedPhotoState = nil
        layoutPicker.apply(.empty, images: nil)
        sections.parameters.apply(.empty)
        sections.contents.apply(.empty)
        sections.photo.apply(nil)
        kept.clear()
    }

    /// Shows what the book has, after a choice that it did not take.
    func showBook() {
        sections.parameters.apply(sections.parameters.state, revision: sections.parameters.basis?.revision)
        book.refreshLayouts()
        book.refreshInspector()
    }

    /// Rebuilds the photo picker when the asset strip's photos change.
    func refreshPhotoChoices() {
        sections.photo.reloadPhotoChoices()
        asset.refresh()
        sections.contents.reloadPhotos()
        kept.refresh()
    }

    /// Applies the current inspector state to On this spread.
    private func refreshContents() {
        guard let state = inspectorState else { return }
        sections.contents.apply(state)
    }

    // MARK: - Selecting on the canvas

    /// A click on an On-this-spread row: the live editor selects that element, opening the same editor a
    /// click on the box itself would. The page (editor-bridge.js `__imageflowSelect`) asks the live frame
    /// where the element is drawn, replays a real click at a point nothing above it covers, and the React
    /// editor's own stage handling opens the crop, text or element editor for it.
    func selectContent(_ item: InspectorContentItem) {
        guard let page = book.pageToCommand() else { return }
        let text = item.isText ? item.edits : nil
        let owner = PageAsksSelectOwner(type: text == nil ? item.kind : "field", id: item.id, edits: text,
                                        occurrence: text == nil ? nil : item.occurrence ?? 0, page: item.page)
        page.send(owner, timeout: Self.editorPatience) { _ in }
    }

    /// The page opens an editor in its turn, behind the sheet it may still be opening or saving.
    private static let editorPatience = Duration.seconds(60)

    /// A document editor's row in Book settings: the page opens that editor's dialog itself, on the sheet it shows,
    /// so no marked node has to be drawn (editor-bridge.js `__imageflowOpenEditor`).
    func openDocumentEditor(_ editor: DocumentEditorChoice) {
        guard let page = book.pageToCommand() else {
            NSSound.beep()
            return
        }
        // On the sheet the page shows, which may be newer than this inspector's state.
        page.send(PageAsksOpenEditor(editor: editor.id), timeout: Self.editorPatience) { [weak self] result in
            if case .success(let reply) = result, reply.opened { return }
            self?.book.report("\(editor.label) could not be opened on this sheet.")
            NSSound.beep()
        }
    }

    // MARK: - Edits

    /// A choice clicked in the picker: the sheet's layout switches.
    func perform(_ definition: String) {
        let state = layoutPicker.state
        // Another sheet is chosen, whose layouts are not on show yet.
        guard stateSheet == book.requested else { return }
        change(.layout(definition: definition), sheet: stateSheet, spread: state.spreadId, page: state.page)
    }

    /// A layout chosen in a sidebar row's Change Layout menu: the switch a picker tile click makes, for that row's
    /// sheet rather than the one the picker shows. A split sheet's menu names its left page.
    func perform(definition: String, sheet: Int) {
        guard let state = book.sidebar.state, state.ids.indices.contains(sheet) else { return }
        change(.layout(definition: definition), sheet: sheet, spread: state.ids[sheet], page: nil)
    }

    /// A family axis changed in the parameter inspector: the same layout switch, named by the inspector's own
    /// state, so it works before the picker's state has arrived.
    private func performFamilyChoice(_ definition: String) {
        let state = sections.parameters.state
        change(.layout(definition: definition), sheet: inspectorSheet, spread: state.spreadId, page: state.page, basis: sections.parameters.basis)
    }

    /// A parameter committed in the parameter inspector: one setting of the sheet or of the book changes as one
    /// undoable step.
    func perform(_ target: ParameterAddress, value: Value, basis: ControlBasis?) {
        let state = sections.parameters.state
        change(.parameter(target, value: value), sheet: inspectorSheet, spread: state.spreadId, page: state.page, basis: basis)
    }

    /// A box or attached field committed in the selected-photo section changes as one undoable step, like the page's own field update.
    private func changeSelectedParameter(_ target: ParameterAddress, _ value: Value, _ basis: ControlBasis?) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        change(.selectedParameter(target, value: value, selection: selection), sheet: book.requested,
              spread: selection.spread, page: selection.page, basis: basis)
    }

    /// Replace Photo… in the selected-photo section: the same book change as Electron's photo picker.
    private func replacePhoto(_ photo: String) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        change(.replacePhoto(photo: photo, selection: selection), sheet: book.requested,
              spread: selection.spread, page: selection.page, basis: sections.photo.basis)
    }

    /// Takes a photo out of a set that does not show it.
    private func remove(_ photo: InspectorContentItem, from set: InspectorContentItem) {
        let state = sections.parameters.state
        change([.clearBox(ExactString(photo.id), of: ExactString(state.spreadId), page: (photo.page ?? state.page).flatMap(PageSide.init))], label: photo.value + " removed from " + set.label)
    }
    private func reset(_ fields: [InspectorModel.Field]) {
        let state = sections.parameters.state
        guard !fields.isEmpty else { return }
        change(fields.map { .resetParameter($0.target) }, label: (state.page != nil ? "Page" : state.spreadId == coverID.text ? "Cover" : "Spread") + " settings reset")
    }
    /// What the user chose in the form is of the sheet it shows.
    private func change(_ operations: [EditOperation], label: String) {
        let editing = book.editing
        guard book.acceptsEdits, let revision = sections.parameters.basis?.book else { return book.editing.refuse(Self.notTaken) }
        sections.parameters.commitPending()
        editing.begin { [self] in if await !editing.edit(operations, label: label, basedOn: revision, ifStale: .applyBeside) { book.refreshInspector() } }
    }

    /// Why a value is not in the book when the window takes none.
    static let notTaken = "This change was not made: the book is being opened again. Try again in a moment."

    /// `basis`: what the control showed, for a change that is meant for that alone.
    private func change(_ change: Change, sheet: Int?, spread: String, page: String?, basis: ControlBasis? = nil) {
        guard book.acceptsEdits, sheet != nil, !spread.isEmpty else {
            // The control must not keep showing a value nothing took.
            switch change {
            case .parameter: sections.parameters.apply(sections.parameters.state)
            case .selectedParameter, .replacePhoto: sections.photo.apply(selectedPhotoState)
            default: break
            }
            return book.editing.refuse(Self.notTaken)
        }
        send(change, spread: spread, page: page, basis: basis, to: book.editing)
    }

    /// The edit as the app's own command.
    private func send(_ change: Change, spread: String, page: String?, basis: ControlBasis?, to editing: BookEditing) {
        switch change {
        case .layout(let definition):
            // A tile means that layout, whatever the sheet has. A family's control means "this one, but with", so it needs the layout it showed.
            let shown = layoutsRevision.map { PanelAnswer(state: layoutPicker.state, revision: $0) }
            book.switchLayout(of: spread, page: page, to: definition, shown: shown?.state.spreadId == spread ? shown : nil,
                              ifStale: basis.map { Self.rule(for: $0) } ?? .apply)
        case .parameter(let target, let value):
            // The control was of that sheet: the form may show another one by now.
            let label = (sections.parameters.state.field(target.editPath)?.label ?? target.key.text) + " updated"
            editing.begin { [self] in
                if await editing.edit([.setParameter(target, to: value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis, scope: target.scope)) { return }
                if target.sheet == nil { book.sidebar.list.bookSettings.revert(target.editPath) } else { sections.parameters.revert(target.editPath) }
                book.refreshInspector()
            }
        case .selectedParameter(let target, let value, _):
            let label = (selectedPhotoState?.field(target.editPath)?.label ?? target.key.text) + " updated"
            editing.begin { [self] in
                if await editing.edit([.setParameter(target, to: value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: target, in: basis)) { return }
                sections.photo.revert(target.editPath)
                book.refreshInspector()
            }
        case .replacePhoto(let photo, let selection):
            let operation = EditOperation.placePhoto(ExactString(photo), in: ExactString(selection.box), of: ExactString(spread), page: page.flatMap(PageSide.init))
            let label = (book.assets?.photos.first { $0.id == photo }?.title ?? photo) + " placed in " + (selectedPhotoState?.selectedPhoto?.label ?? selection.box)
            editing.begin { [self] in
                // In the place of the photo the section showed, not of one that has come since.
                if await editing.edit([operation], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis)) { return }
                book.refreshInspector()
            }
        }
    }
    static func address(scope: String, key: String, spread: String, page: String?) -> ParameterAddress {
        scope == "document" ? ParameterAddress(sheet: nil, key: ExactString(key)) : ParameterAddress(sheet: ExactString(spread), page: page.flatMap(PageSide.init), key: ExactString(key))
    }
    /// A setting of the whole book is the same one in any book.
    static func rule(for basis: ControlBasis?, scope: String) -> EditRequest.StaleRule { scope == "document" ? .apply : rule(for: basis) }
    /// A setting beside a photo: of that photo in its box, or one the template marked there, which may be of the whole book, of the layout or an element of it,
    /// or of another box. Which photo that one held is not known here, so nothing of the sheet may be another than was shown.
    private static func rule(for address: ParameterAddress, in basis: ControlBasis?) -> EditRequest.StaleRule {
        guard address.sheet != nil else { return .apply }
        if case .box(let id) = address.owner { return id.text == basis?.box ? rule(for: basis) : .applyBeside }
        var layout = basis
        layout?.box = nil
        return rule(for: layout)
    }
    /// A setting of a layout or a box is of what the control showed: that layout, and that photo in the box.
    private static func rule(for basis: ControlBasis?) -> EditRequest.StaleRule {
        guard let basis, let layout = basis.layout else { return .applyBeside }
        return .applyIf(.init(sheet: ExactString(basis.spread), page: basis.page.flatMap(PageSide.init), layout: ExactString(layout),
                              box: basis.box.map { .init(ExactString($0), photo: basis.photo.map { ExactString($0) }) }))
    }

    /// Enters at once what the fields of the Inspector, the book's settings and the selected photo hold back: a colour waits for a pause, a text for its end.
    /// Returns when the book has it. Otherwise says why not, which the user has been told.
    func enterPending() async -> String? {
        let editing = book.editing, refused = editing.refusals.count
        // Again if the user went on meanwhile.
        while uncommittedNotice != nil {
            commitPending()
            if uncommittedNotice != nil, editing.refusals.count == refused { editing.refuse("A value in the Inspector could not be entered.") }
            await editing.whenDone()
            guard editing.refusals.count == refused else { return editing.refusals.words }
        }
        return nil
    }

    /// Without waiting for the book.
    func commitPending() {
        sections.parameters.commitPending()
        book.sidebar.list.bookSettings.commitPending()
        sections.photo.commitPending()
        sections.asset.commitPending()
    }

    /// Why what was entered into a field of the Inspector, the sidebar's book settings or the selected photo's section and
    /// not committed yet (a text still being typed, a number, a colour waiting for its pause) is not in the book; nil without any.
    /// Looked at before focus moves, which would commit it.
    var uncommittedNotice: String? {
        if let typed = uncommittedParameter ?? sections.photo.uncommittedEdit { return Self.notTaken(typed.value.text?.text, label: typed.field.label) }
        if let typed = sections.asset.uncommitted { return Self.notTaken(typed.value, label: typed.field.label) }
        return nil
    }
    /// Such a setting of the sheet or the book.
    var uncommittedParameter: (field: InspectorModel.Field, value: Value)? {
        sections.parameters.state.spreadId.isEmpty ? nil : sections.parameters.uncommittedEdit ?? book.sidebar.list.bookSettings.uncommittedEdit
    }
    private static func notTaken(_ text: String?, label: String) -> String {
        "Your change to “\(label)”" + (text.map { " (" + InlineDraft.shown($0) + ")" } ?? "") + " was not applied, because the book cannot be changed now."
    }

}

/// Which answer about a panel is the newest.
struct PanelTurn {
    private var asked = 0, taken = 0
    mutating func ask() -> Int { asked += 1; return asked }
    /// False for an answer to a question before one that is answered already.
    mutating func takes(_ turn: Int) -> Bool {
        guard turn > taken else { return false }
        taken = turn
        return true
    }
}

extension ControlBasis {
    var book: BookRevision? { revision.map(BookRevision.init(id:)) }
}
