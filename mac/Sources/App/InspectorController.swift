import AppKit
import ImageFlowAppSupport
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPanels
import ImageFlowUI

/// The inspector pane at the window's right edge, and the edits it makes: page-layout switches and parameter
/// changes.
@MainActor
final class InspectorController: NSObject, NSMenuItemValidation {
    private unowned let book: BookWindowController
    let sections: InspectorSections
    var layoutPicker: LayoutPickerModel { sections.layoutPicker }
    /// What the split view holds.
    let pane: InspectorPane
    let kept: InspectorKept
    let asset: InspectorAsset
    /// Its place in the window.
    private var side: SidePane!
    /// The sheet whose layouts the picker state describes — the sheet a clicked choice switches.
    private(set) var stateSheet: String?
    /// The page of it, if its pages have a layout each.
    private var statePage: PageSide?
    /// The files of the book, for a setting that names one.
    private(set) var files: [InspectorForm.File] = []
    /// Of which book the picker's state is.
    private var layoutsRevision: BookRevision?
    /// The sheet the parameter inspector's state describes — the sheet a family choice or a parameter changes.
    private(set) var inspectorSheet: String?
    /// The parameter state last applied.
    private var inspectorState: InspectorForm?
    /// The photo whose crop editor is open, as the editor publishes it on the edit bar. The workspace has it.
    private var photoSelection: BookWorkspace.Photo? { book.workspace.selectedPhoto }
    private func select(photo: BookWorkspace.Photo?) {
        book.workspace.select(photo: photo)
        // With a photo the Inspector is read for it all the same (`updateEditBarState`).
        if photo == nil { book.readUnsettledPanels() }
    }
    private var selectedPhotoState: InspectorForm?
    /// Whether the selected-photo section is active (a crop editor is open on the canvas).
    var selectionActive: Bool { photoSelection != nil }
    /// The box of the photo that is selected on the sheet.
    var selectedBox: BoxPlace? { photoSelection.map { BoxPlace(ExactString($0.box), of: ExactString($0.spread), page: $0.page) } }

    private enum Change {
        case layout(definition: String)
        case parameter(ParameterAddress, value: Value)
        case selectedParameter(ParameterAddress, value: Value, selection: BookWorkspace.Photo)
        case replacePhoto(photo: String, selection: BookWorkspace.Photo)
    }

    init(_ book: BookWindowController) {
        self.book = book
        sections = InspectorSections(workspace: book.workspace, preferences: book.services.preferences)
        kept = InspectorKept(book, sections)
        asset = InspectorAsset(book, sections)
        pane = InspectorPane(sections)
        super.init()
        for fold in [sections.layouts, sections.contents.fold] { fold.onChange = { [weak self] in self?.tilesMayBeDue() } }
        layoutPicker.onChoose = { [weak self] definition in self?.perform(definition) }
        // A content row selects its element on the canvas: the live editor opens the editor a click on the
        // box itself would (`selectOwner` of src/page-protocol.ts).
        sections.contents.onSelect = { [weak self] item in self?.selectContent(item) }
        sections.contents.thumbnailPath = { [weak book] photo in
            book?.assets?[AssetKey(.photo, photo)]?.thumbnailPath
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
                PhotoChoice(id: photo.source, title: photo.name, isEnabled: photo.isAvailable)
            }
        }
        sections.photo.thumbnailPath = { [weak book] photo in
            book?.assets?[AssetKey(.photo, photo)]?.thumbnailPath
        }
        sections.photo.onReplacePhoto = { [weak self] photo in self?.replacePhoto(photo) }
        book.editBar.settings.photo = sections.photo
        sections.contents.onRemove = { [weak self] photo, set in self?.remove(photo, from: set) }
        sections.parameters.onReset = { [weak self] in self?.reset($0) }
        sections.parameters.onApplyToBothPages = { [weak self] in self?.applyToBothPages($0, $1, $2, isEntered: $3) }
        sections.photo.onOpenCaption = { [weak book] in book?.editCaption() }
        sections.photo.onChangeParameter = { [weak self] target, value, basis in self?.changeSelectedParameter(target, value, basis) }
    }

    // MARK: - Modes

    var mode: PanelMode { side.mode }
    var savedWidth: CGFloat { side.savedWidth }
    var isShown: Bool { side.isShown }
    /// The width the pane takes of the window: none while hidden.
    var occupiedWidth: CGFloat { side.occupiedWidth }
    func setMode(_ next: PanelMode) { side.set(next) }
    func show(_ mode: PanelMode, width: Double?) { side.show(mode, width: width) }
    func toggle() { side.toggle() }

    // The commands of the menu bar and the toolbar.
    @objc func toggleInspectorAction(_ sender: Any?) { toggle() }
    @objc func chooseInspectorModeAction(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? PanelMode else { return }
        side.set(mode, animated: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(chooseInspectorModeAction(_:)): menuItem.state = menuItem.representedObject as? PanelMode == mode ? .on : .off
        case #selector(toggleInspectorAction(_:)): menuItem.title = mode == .hidden ? "Show Inspector" : "Hide Inspector"
        default: break
        }
        return true
    }

    func join(_ side: SidePane) {
        self.side = side
        side.willChange = { [weak self] next in
            guard let self, next == .hidden, self.hasFocus else { return }
            _ = self.book.bookWindow.makeFirstResponder(self.book.canvas)
        }
        side.onMode = { [weak self] _ in
            guard let self else { return }
            self.book.panelModeChanged()
            self.tilesMayBeDue()
        }
        side.onSettled = { [weak self] in self?.book.panelsResized() }
    }

    var hasFocus: Bool {
        (book.bookWindow.firstResponder as? NSView)?.isDescendant(of: pane) == true
    }

    // MARK: - Layout state

    /// Applies a state reply for the requested sheet: cached previews paint at once, and a spread the cache cannot answer
    /// asks the book for a fresh batch — unless that very batch is already rendering.
    func applyLayouts(_ state: LayoutsState, revision: BookRevision? = nil) {
        (stateSheet, statePage) = (state.spreadId, state.page)
        layoutsRevision = revision
        let hasBatch = !state.previewKey.isEmpty && !state.batchRenderURL.isEmpty && !state.choices.isEmpty
        layoutsPreviewKey = hasBatch ? state.previewKey : nil
        let cached = LayoutPreviewCache.shared.cached(for: state.previewKey)
        layoutPicker.apply(state, images: cached)
        if cached != nil { book.previews.tileClock?.finish(cached: true) }
        refreshContents()
        tilesAreDue = false
        if hasBatch, cached == nil || LayoutPreviewCache.shared.isOwed(state.previewKey), state.previewKey != book.previews.renderingLayoutKey, book.workspace.index(of: state.spreadId) != nil {
            if needsTiles { book.previews.renderLayoutPreviews(state) } else { tilesAreDue = true }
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
    /// The tiles of a book can be drawn: whether these layouts were read when they could not, or have no tiles yet that somebody would see. After an edit of another sheet they have theirs.
    var needsLayoutsForTiles: Bool { !book.workspace.isSettled(.layouts) || layoutsPreviewKey == nil || needsTiles && isCurrentLayoutDue }
    /// The sheet's tiles were not drawn because nobody would have seen them.
    private var tilesAreDue = false
    private func tilesMayBeDue() {
        if !needsTiles {
            // Remember to redraw on reopen if a batch (initial tiles or the second map pass) was in flight
            // or the current key is uncached/owed before cancelling and closing the renderer.
            if book.previews.renderingLayoutKey != nil || isCurrentLayoutDue {
                tilesAreDue = true
            }
            // Release the hidden layout renderer process while layouts are hidden or collapsed.
            book.previews.closeLayoutPreviewRenderer()
            return
        }
        guard tilesAreDue || isCurrentLayoutDue else { return }
        tilesAreDue = false
        // Asked again: the address of the batch is of the book as it was then.
        book.refreshLayouts()
    }

    /// Applies a parameter state reply for the requested sheet: values and visibility refresh in place, and the controls
    /// rebuild only when the schema changed. The same reply carries the spread's contents, which fill the
    /// On-this-spread section.
    func applyInspector(_ state: InspectorForm, revision: String? = nil) {
        files = state.files ?? files
        // Controls that go enter what they hold back first, as a change of what they showed.
        if !sections.parameters.keepsControls(for: state) { sections.parameters.commitPending() }
        inspectorSheet = state.spreadId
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

    /// The book is another one, in which all that the panels show is the same: they were not read again. What is chosen there from now on is meant for this book.
    /// An edit is refused once the book it was chosen against is too long ago to be compared with the one there is (`EditQueue.known`).
    func bookMoved(to revision: BookRevision) {
        let workspace = book.workspace, settings = book.sidebar.model.settings
        if workspace.isSettled(.bookSettings), let state = settings.state, settings.basis?.book != revision { settings.apply(state, revision: revision.id) }
        if stateSheet != nil, workspace.isAbout(stateSheet, page: statePage), workspace.isSettled(.layouts) { layoutsRevision = revision }
        guard inspectorSheet == workspace.requestedSheetID, inspectorSheet != nil, workspace.isSettled(.inspector), sections.parameters.basis?.book != revision else { return }
        sections.parameters.apply(sections.parameters.state, revision: revision.id)
        if let selectedPhotoState { sections.photo.apply(selectedPhotoState, revision: revision.id) }
    }

    /// Tracks the crop editor's published state: an open crop editor names its box (and attached edit paths), which
    /// shows the selected-photo section and asks for its schema and values; closing it hides the section
    /// and restores the spread inspector.
    func updateEditBarState(_ state: EditBarState) {
        let next: BookWorkspace.Photo?
        if state.kind == .crop, let spread = state.spread, !spread.isEmpty,
           let box = state.box, !box.isEmpty {
            next = BookWorkspace.Photo(spread: spread, page: state.page, box: box, attached: state.attached)
        } else {
            next = nil
        }
        // An editor on the sheet is open.
        if state.kind != .none { asset.hide() }
        // The workspace lets go of a photo by itself when its sheet is gone.
        guard next != photoSelection || next == nil && selectedPhotoState != nil else { return }
        sections.photo.commitPending()
        select(photo: next)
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
        (stateSheet, statePage, inspectorSheet, inspectorState, layoutsRevision, layoutsPreviewKey) = (nil, nil, nil, nil, nil, nil)
        tilesAreDue = false
        select(photo: nil)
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
        book.refreshSheetPanels()
        book.refreshBookSettings()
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
    /// click on the box itself would. The page (`selectOwner` of mac/web/sheet/lifecycle.ts) finds it among what
    /// the live frame has drawn, and opens the crop, text or element editor for it.
    func selectContent(_ item: InspectorContentItem) {
        guard let page = book.editorBridge.pageToCommand() else { return }
        let owner = switch item.kind {
        case .content(let kind): PageAsksSelectOwner(type: kind.rawValue, id: item.id, page: item.page?.rawValue)
        case .marked(let edits, let occurrence): PageAsksSelectOwner(type: "field", id: item.id, edits: edits, occurrence: occurrence, page: item.page?.rawValue)
        }
        page.send(owner, timeout: Self.editorPatience) { _ in }
    }

    /// The page opens an editor in its turn, behind the sheet it may still be opening or saving.
    private static let editorPatience = Duration.seconds(60)

    /// A document editor's row in Book settings: the page opens that editor's dialog itself, on the sheet it shows,
    /// so no marked node has to be drawn (`openEditor` of mac/web/sheet/lifecycle.ts).
    func openDocumentEditor(_ editor: DocumentEditorChoice) {
        guard let page = book.editorBridge.pageToCommand() else {
            book.ports.beep()
            return
        }
        // On the sheet the page shows, which may be newer than this inspector's state.
        page.send(PageAsksOpenEditor(editor: editor.id), timeout: Self.editorPatience) { [weak self] result in
            if case .success(let reply) = result, reply.opened { return }
            self?.book.report("\(editor.label) could not be opened on this sheet.")
            self?.book.ports.beep()
        }
    }

    // MARK: - Edits

    /// A choice clicked in the picker: the sheet's layout switches.
    func perform(_ definition: String) {
        let state = layoutPicker.state
        // Another sheet or page is chosen, whose layouts are not on show yet.
        guard book.workspace.isAbout(stateSheet, page: statePage) else { return }
        change(.layout(definition: definition), spread: state.spreadId, page: state.page)
    }

    /// A layout chosen in a sidebar row's Change Layout menu: the switch a picker tile click makes, for that row's
    /// sheet rather than the one the picker shows. A split sheet's menu names its left page.
    func perform(definition: String, sheet: String) { change(.layout(definition: definition), spread: sheet, page: nil) }

    /// A family axis changed in the parameter inspector: the same layout switch, named by the inspector's own
    /// state, so it works before the picker's state has arrived.
    private func performFamilyChoice(_ definition: String) {
        let state = sections.parameters.state
        change(.layout(definition: definition), spread: state.spreadId, page: state.page, basis: sections.parameters.basis)
    }

    /// A parameter committed in the parameter inspector: one setting of the sheet changes as one undoable step. One of the
    /// book is the sidebar's.
    func perform(_ target: ParameterAddress, value: Value, basis: ControlBasis?) {
        guard target.sheet != nil else { return book.sidebar.commitBookSetting(target, value, basis) }
        let state = sections.parameters.state
        change(.parameter(target, value: value), spread: state.spreadId, page: state.page, basis: basis)
    }

    /// A box or attached field committed in the selected-photo section changes as one undoable step, like the page's own field update.
    private func changeSelectedParameter(_ target: ParameterAddress, _ value: Value, _ basis: ControlBasis?) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        change(.selectedParameter(target, value: value, selection: selection),
              spread: selection.spread, page: selection.page, basis: basis)
    }

    /// Replace Photo… in the selected-photo section: the same book change as Electron's photo picker.
    private func replacePhoto(_ photo: String) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        change(.replacePhoto(photo: photo, selection: selection),
              spread: selection.spread, page: selection.page, basis: sections.photo.basis)
    }

    /// Takes a photo out of a set that does not show it.
    private func remove(_ photo: InspectorContentItem, from set: InspectorContentItem) {
        let state = sections.parameters.state
        change([.clearBox(BoxPlace(ExactString(photo.id), of: ExactString(state.spreadId), page: photo.page ?? state.page))], label: photo.value + " removed from " + set.label)
    }
    private func reset(_ fields: [InspectorModel.Field]) {
        let state = sections.parameters.state
        guard !fields.isEmpty else { return }
        change(fields.map { .resetParameter($0.target) }, label: (state.page != nil ? "Page" : state.spreadId == coverID.text ? "Cover" : "Spread") + " settings reset")
    }
    /// One step: a value that was only entered goes to the page of the control with it.
    private func applyToBothPages(_ field: InspectorModel.Field, _ facing: ParameterAddress, _ value: Value, isEntered: Bool) {
        // Before the entry is taken out of its field: it stays there if the book takes none.
        guard book.acceptsEdits, sections.parameters.basis?.book != nil else { return book.refuse(Self.notTaken) }
        if isEntered { sections.parameters.revert(field.target.editPath) }
        change((isEntered ? [field.target, facing] : [facing]).map { .setParameter($0, to: value) }, label: field.label + " updated on both pages")
    }
    /// What the user chose in the form is of the sheet it shows.
    private func change(_ operations: [EditOperation], label: String) {
        let editing = book.editing
        guard book.acceptsEdits, let revision = sections.parameters.basis?.book else { return book.refuse(Self.notTaken) }
        sections.parameters.commitPending()
        book.begin { [self] in if await !editing.edit(operations, label: label, basedOn: revision, ifStale: .applyBeside) { book.refreshInspector() } }
    }

    /// Why a value is not in the book when the window takes none.
    static let notTaken = "This change was not made: the book is being opened again. Try again in a moment."

    /// `basis`: what the control showed, for a change that is meant for that alone.
    /// `spread`: empty while the Inspector shows no sheet.
    private func change(_ change: Change, spread: String, page: PageSide?, basis: ControlBasis? = nil) {
        guard book.acceptsEdits, !spread.isEmpty else {
            // The control must not keep showing a value nothing took.
            switch change {
            case .parameter: sections.parameters.apply(sections.parameters.state)
            case .selectedParameter, .replacePhoto: sections.photo.apply(selectedPhotoState)
            default: break
            }
            return book.refuse(Self.notTaken)
        }
        send(change, spread: spread, page: page, basis: basis, to: book.editing)
    }

    /// The edit as the app's own command.
    private func send(_ change: Change, spread: String, page: PageSide?, basis: ControlBasis?, to editing: BookEditing) {
        switch change {
        case .layout(let definition):
            // A tile means that layout, whatever the sheet has. A family's control means "this one, but with", so it needs the layout it showed.
            let shown = layoutsRevision.map { PanelAnswer(state: layoutPicker.state, revision: $0) }
            book.switchLayout(of: spread, page: page, to: definition, shown: shown?.state.spreadId == spread ? shown : nil,
                              ifStale: basis.map { Self.rule(for: $0) } ?? .apply)
        case .parameter(let target, let value):
            // One of the whole book is not made here (`perform`). The control was of that sheet: the form may show another one by now.
            let label = (sections.parameters.state.field(target.editPath)?.label ?? target.key.text) + " updated"
            book.begin { [self] in
                if await editing.edit([.setParameter(target, to: value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis)) { return }
                sections.parameters.revert(target.editPath)
                book.refreshInspector()
            }
        case .selectedParameter(let target, let value, _):
            let label = (selectedPhotoState?.field(target.editPath)?.label ?? target.key.text) + " updated"
            book.begin { [self] in
                // One that the template marked there may be of the whole book, and is made as in the sidebar.
                let isMade = target.sheet == nil ? await book.bookSettings.set(target, to: value, label: label, shown: basis?.book)
                    : await editing.edit([.setParameter(target, to: value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: target, in: basis))
                if isMade { return }
                sections.photo.revert(target.editPath)
                book.refreshInspector()
            }
        case .replacePhoto(let photo, let selection):
            let operation = EditOperation.placePhoto(photo, in: selection.box, of: spread, page: page)
            let label = (book.assets?[AssetKey(.photo, photo)]?.name ?? photo) + " placed in " + (selectedPhotoState?.selectedPhoto?.label ?? selection.box)
            book.begin { [self] in
                // In the place of the photo the section showed, not of one that has come since.
                if await editing.edit([operation], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis)) { return }
                book.refreshInspector()
            }
        }
    }
    /// A setting beside a photo: of that photo in its box, or one the template marked there, which may be of the layout or an element of it, or of another box. Which photo that one held is not known here, so nothing of the sheet may be another than was shown.
    private static func rule(for address: ParameterAddress, in basis: ControlBasis?) -> EditRequest.StaleRule {
        if case .box(let id) = address.owner { return id.text == basis?.box ? rule(for: basis) : .applyBeside }
        var layout = basis
        layout?.box = nil
        return rule(for: layout)
    }
    /// A setting of a layout or a box is of what the control showed: that layout, and that photo in the box.
    private static func rule(for basis: ControlBasis?) -> EditRequest.StaleRule {
        guard let basis, let layout = basis.layout else { return .applyBeside }
        return .applyIf(.init(sheet: ExactString(basis.spread), page: basis.page, layout: ExactString(layout),
                              box: basis.box.map { .init(ExactString($0), photo: basis.photo.map { ExactString($0) }) }))
    }

    /// Enters at once what the fields of the Inspector, the book's settings and the selected photo hold back: a colour waits for a pause, a text for its end.
    /// Returns when the book has it. Otherwise says why not, which the user has been told.
    func enterPending(before step: () throws -> Void) async rethrows -> String? {
        let editing = book.editing, refused = editing.refusals.count
        // Again if the user went on meanwhile.
        while uncommittedNotice != nil {
            try step()
            commitPending()
            if uncommittedNotice != nil, editing.refusals.count == refused { book.refuse("A value in the Inspector could not be entered.") }
            await editing.whenDone()
            guard editing.refusals.count == refused else { return editing.refusals.words }
        }
        return nil
    }

    /// Without waiting for the book.
    func commitPending() {
        sections.parameters.commitPending()
        book.sidebar.model.settings.commitPending()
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
        (sections.parameters.state.spreadId.isEmpty ? nil : sections.parameters.uncommittedEdit) ?? book.sidebar.model.settings.uncommittedEdit
    }
    private static func notTaken(_ text: String?, label: String) -> String {
        "Your change to “\(label)”" + (text.map { " (" + InlineDraft.shown($0) + ")" } ?? "") + " was not applied, because the book cannot be changed now."
    }

}

extension ControlBasis {
    var book: BookRevision? { revision.map(BookRevision.init(id:)) }
}
