import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing

/// A section of the inspector pane that sizes itself at the pane's width. Every section is laid out at its
/// natural height inside the pane's one scrolling document, so the whole inspector scrolls like Electron's.
@MainActor
protocol InspectorSectionSizing: AnyObject {
    func inspectorHeight(width: CGFloat) -> CGFloat
}

extension LayoutPickerView: InspectorSectionSizing {
    /// The whole grid, never capped to a share of the pane: the inspector itself scrolls.
    func inspectorHeight(width: CGFloat) -> CGFloat { contentHeight(width: width) }
}

extension SpreadContentsView: InspectorSectionSizing {
    func inspectorHeight(width: CGFloat) -> CGFloat { contentHeight(width: width) }
}

extension KeptContentView: InspectorSectionSizing {
    func inspectorHeight(width: CGFloat) -> CGFloat { contentHeight(width: width) }
}

extension ParameterInspectorView: InspectorSectionSizing {
    func inspectorHeight(width: CGFloat) -> CGFloat { naturalHeight(width: width) }
}

extension SelectedPhotoView: InspectorSectionSizing {
    func inspectorHeight(width: CGFloat) -> CGFloat { naturalHeight(width: width) }
}

/// The inspector's right-hand pane: one scrolling document whose sections stack from the top, edge to edge at the
/// pane's width, each at the height its content needs. Unlike the round-2 pane, the layout grid is never capped to
/// a share of the window: the whole inspector scrolls like Electron's, and folding a section simply shortens the
/// document.
@MainActor
final class InspectorPane: NSView {
    private let scrollView = NSScrollView(frame: .zero)
    private let documentView = InspectorDocumentView(frame: .zero)
    /// The height the visible sections need together, before the document is padded to the viewport height.
    private(set) var contentHeight: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = documentView
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Adds a section to the bottom of the stack; the pane frames its sections itself.
    func addSection(_ section: NSView) {
        documentView.addSubview(section)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width)
        scrollView.frame = bounds
        var y: CGFloat = 0
        let contentWidth = max(width, scrollView.contentSize.width)
        for section in documentView.subviews where !section.isHidden {
            let height = max(0, ((section as? InspectorSectionSizing)?.inspectorHeight(width: contentWidth) ?? section.frame.height).rounded(.up))
            let frame = NSRect(x: 0, y: y, width: contentWidth, height: height)
            if section.frame != frame { section.frame = frame }
            y += height
        }
        contentHeight = y
        let documentHeight = max(y, scrollView.contentSize.height)
        if abs(documentView.frame.width - contentWidth) > 0.5 || abs(documentView.frame.height - documentHeight) > 0.5 {
            documentView.setFrameSize(NSSize(width: contentWidth, height: documentHeight))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }

    /// The document's total height and the visible viewport's, for tests and checks.
    var documentHeight: CGFloat { documentView.frame.height }
    var viewportHeight: CGFloat { scrollView.contentSize.height }
    var scrollOffset: CGFloat { scrollView.contentView.bounds.origin.y }
    func scroll(to y: CGFloat) {
        let maxY = max(0, documentView.frame.height - scrollView.contentSize.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

/// The inspector's scrolling document: flipped, so sections stack downwards from the top.
@MainActor
private final class InspectorDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// The inspector pane at the window's right edge, and the edits it makes: page-layout switches and parameter
/// changes. One edit runs at a time: like a sidebar edit it waits for the live editor to finish, then goes to
/// the document service, and while it runs further choices are ignored.
@MainActor
final class InspectorController: NSObject, NSMenuItemValidation {
    static let minimumWidth: CGFloat = 210
    static let maximumWidth: CGFloat = 360
    /// The width a fresh window opens the pane at.
    static let defaultWidth: CGFloat = 260

    private unowned let book: BookWindowController
    /// The pane the split view holds; the layout picker is its first section, the spread's contents below it
    /// and the parameter inspector last.
    let pane = InspectorPane()
    let layoutPicker = LayoutPickerView(frame: .zero)
    let contentsView = SpreadContentsView(frame: .zero)
    let parameterInspector = ParameterInspectorView(frame: .zero)
    let selectedPhotoView = SelectedPhotoView(frame: .zero)
    let kept: InspectorKept
    /// The expanded width, kept while the pane is compact or hidden and restored when it expands again.
    private(set) var savedWidth: CGFloat = InspectorController.defaultWidth
    /// How the pane shows: expanded (picker, contents and parameters), the compact rail (the picker's previews
    /// in one column with the contents' icons below) or hidden.
    private(set) var mode: PanelMode = .expanded { didSet { book.chromeChanged() } }
    /// The mode the toolbar toggle and ⌃⌘I bring a hidden pane back to.
    private var lastVisibleMode: PanelMode = .expanded
    private static let templateCollapsedKey = "inspector.pageTemplateCollapsed"
    private static let contentsCollapsedKey = "inspector.spreadContentsCollapsed"
    private static let parametersCollapsedKey = "inspector.parametersCollapsed"
    /// The sheet whose layouts the picker state describes — the sheet a clicked choice switches.
    private(set) var stateSheet: Int?
    /// Of which book the picker's state is, where the app edits it.
    private var layoutsRevision: BookRevision?
    /// The sheet the parameter inspector's state describes — the sheet a family choice or a parameter changes.
    private(set) var inspectorSheet: Int?
    /// The parameter state last applied, kept so the inline text rows the layout preview geometry reports can be
    /// merged into On this spread whenever either reply arrives.
    private var inspectorState: InspectorState?
    /// Standalone marked text targets per layout preview key, reported by the layout preview batch capture.
    private var layoutTargets: [String: [LayoutPreviewTarget]] = [:]
    private var layoutTargetOrder: [String] = []
    /// The box identity the crop editor publishes on the edit bar, while its photo is selected.
    private struct PhotoSelection: Equatable {
        let spread: String
        let page: String?
        let box: String
        let attached: [String]
    }
    private var photoSelection: PhotoSelection?
    private var selectedPhotoState: SelectedPhotoState?
    /// Whether the selected-photo section is active (a crop editor is open on the canvas).
    var selectionActive: Bool { photoSelection != nil }

    private enum Change {
        case layout(definition: String)
        case parameter(key: String, value: ParameterValue, scope: String)
        case selectedParameter(path: String, value: ParameterValue, selection: PhotoSelection)
        case replacePhoto(photo: String, selection: PhotoSelection)
    }

    private struct Edit {
        let change: Change
        let sheet: Int
        let spread: String
        let page: String?
    }
    private var edit: Edit? { didSet { book.chromeChanged() } }
    var busy: Bool { edit != nil }

    init(_ book: BookWindowController) {
        self.book = book
        kept = InspectorKept(book)
        super.init()
        pane.addSection(layoutPicker)
        pane.addSection(contentsView)
        pane.addSection(kept.aside)
        pane.addSection(kept.replaced)
        pane.addSection(parameterInspector)
        pane.addSection(selectedPhotoView)
        selectedPhotoView.isHidden = true
        if let width = PanelPreferences.size("inspector") {
            savedWidth = min(max(width, Self.minimumWidth), Self.maximumWidth)
        }
        // Every section folds alike, and each fold is remembered across launches.
        layoutPicker.collapsed = PanelPreferences.flag(Self.templateCollapsedKey)
        layoutPicker.onCollapsedChange = { [weak self] in
            PanelPreferences.setFlag(Self.templateCollapsedKey, $0)
            self?.tilesMayBeDue()
        }
        contentsView.collapsed = PanelPreferences.flag(Self.contentsCollapsedKey)
        contentsView.onCollapsedChange = { [weak self] in
            PanelPreferences.setFlag(Self.contentsCollapsedKey, $0)
            self?.tilesMayBeDue()
        }
        parameterInspector.collapsed = PanelPreferences.flag(Self.parametersCollapsedKey)
        parameterInspector.onCollapsedChange = { PanelPreferences.setFlag(Self.parametersCollapsedKey, $0) }
        layoutPicker.onChooseLayout = { [weak self] definition in self?.perform(definition) }
        // A content row selects its element on the canvas: the live editor opens the editor a click on the
        // box itself would (editor-bridge.js replays a click at a point the frame picks inside it).
        contentsView.onSelect = { [weak self] item in self?.selectContent(item) }
        contentsView.thumbnailPath = { [weak book] photo in
            book?.assets?.photos.first { $0.id == photo }?.thumbnailPath
        }
        // A family axis switches the layout through the very path a picker tile does.
        parameterInspector.onChooseLayout = { [weak self] definition in self?.performFamilyChoice(definition) }
        parameterInspector.onChangeParameter = { [weak self] key, value, scope, basis in
            self?.perform(parameter: key, value: value, scope: scope, basis: basis)
        }
        // The selected-photo section: its photo picker sees the strip's photos; Replace, caption and field commits
        // run through the same edit paths as the rest of the inspector.
        selectedPhotoView.photoChoices = { [weak book] in
            guard let book, let photos = book.assets?.photos else { return [] }
            return photos.map { photo in
                (id: photo.id, title: photo.title, enabled: (photo.sourceState ?? "available") == "available")
            }
        }
        selectedPhotoView.thumbnailPath = { [weak book] photo in
            book?.assets?.photos.first { $0.id == photo }?.thumbnailPath
        }
        selectedPhotoView.onReplacePhoto = { [weak self] photo in self?.replacePhoto(photo) }
        selectedPhotoView.onOpenCaption = { [weak book] in book?.performEditBarAction("caption", nil) }
        selectedPhotoView.onChangeParameter = { [weak self] path, value, basis in self?.changeSelectedParameter(path, value, basis) }
    }

    /// The View menu items the caller hands over: the ⌃⌘I toggle and the Inspector submenu of modes. The
    /// pane's own toggle lives in the window's toolbar (`WindowToolbar`), which calls the same actions.
    func installControls(menu viewMenu: NSMenu) {
        let item = viewMenu.addItem(withTitle: "Toggle Inspector", action: #selector(toggle), keyEquivalent: "i")
        item.keyEquivalentModifierMask = [.control, .command]
        item.target = self
        viewMenu.addItem(withTitle: "Inspector", action: nil, keyEquivalent: "").submenu =
            PanelPreferences.modeMenu("Inspector", target: self, action: #selector(chooseMode(_:)), compactKey: "i")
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

    /// The mode saved by an earlier launch, once the window has its size.
    func restoreMode() {
        if let saved = PanelPreferences.mode("inspector"), saved != mode { setMode(saved) }
    }

    /// Shows the pane in `mode`: the compact rail is `PanelMode.compactExtent` wide; expanding restores the
    /// remembered width, clamped to the pane's own range and to what the sidebar and the canvas leave.
    func setMode(_ next: PanelMode) {
        let split = book.sidebar.split
        if mode == .expanded, !pane.isHidden, pane.frame.width >= Self.minimumWidth { savedWidth = pane.frame.width }
        if next == .hidden, hasFocus { book.window.makeFirstResponder(book.canvas) }
        apply(next)
        if next != .hidden {
            pane.isHidden = false
            let available = split.bounds.width - book.sidebar.occupiedWidth
                - split.dividerThickness * 2 - SidebarController.minimumCanvasWidth
            let width = next == .compact ? PanelMode.compactExtent
                : min(min(max(savedWidth, Self.minimumWidth), Self.maximumWidth), max(Self.minimumWidth, available))
            split.setPosition(split.bounds.width - split.dividerThickness - width, ofDividerAt: 1)
        } else {
            pane.isHidden = true
        }
        split.adjustSubviews()
        book.panelsResized()
    }

    /// Takes on `next` without moving the divider: the sections' presentation, the remembered modes and the
    /// preferences. A divider drag that snapped into a mode lands here too (`SidebarController`), so the
    /// chrome follows: the toolbar's tooltip names the mode it is in now.
    func apply(_ next: PanelMode) {
        if next != .hidden { lastVisibleMode = next }
        mode = next
        layoutPicker.compact = next == .compact
        contentsView.compact = next == .compact
        updateSectionVisibility()
        pane.needsLayout = true
        PanelPreferences.save("inspector", mode: next, size: savedWidth)
        book.refreshChrome()
        tilesMayBeDue()
    }

    /// A divider drag resized the expanded pane: remember the width it ended at.
    func noteExpandedWidth(_ width: CGFloat) {
        guard mode == .expanded, width >= Self.minimumWidth - 0.5 else { return }
        savedWidth = width
        PanelPreferences.save("inspector", mode: mode, size: width)
    }

    /// The width the pane takes in the split: none while hidden.
    var occupiedWidth: CGFloat { mode == .hidden || pane.isHidden ? 0 : pane.frame.width }

    var hasFocus: Bool {
        (book.window.firstResponder as? NSView)?.isDescendant(of: pane) == true
    }

    // MARK: - Layout state

    /// Applies a state reply for `sheet`: cached previews paint at once, and a spread the cache cannot answer
    /// asks the book for a fresh batch — unless that very batch is already rendering.
    func applyLayouts(_ state: LayoutsState, for sheet: Int, revision: BookRevision? = nil) {
        stateSheet = sheet
        layoutsRevision = revision
        let cached = LayoutPreviewCache.shared.cached(for: state.previewKey)
        layoutPicker.apply(state, images: cached)
        refreshContents()
        tilesAreDue = false
        if cached == nil, state.previewKey != book.renderingLayoutKey,
           !state.previewKey.isEmpty, !state.batchRenderURL.isEmpty, !state.choices.isEmpty {
            if needsTiles { book.renderLayoutPreviews(state, sheet: sheet) } else { tilesAreDue = true }
        }
    }
    /// Whether anything in view comes from the batch: the tiles, or the texts it finds for On this spread. Drawing it takes a second or two of work,
    /// after every edit.
    private var needsTiles: Bool { mode == .compact || mode == .expanded && !(layoutPicker.collapsed && contentsView.collapsed) }
    /// The sheet's tiles were not drawn because nobody would have seen them.
    private var tilesAreDue = false
    private func tilesMayBeDue() {
        guard tilesAreDue, needsTiles else { return }
        tilesAreDue = false
        // Asked again: the address of the batch is of the book as it was then.
        book.refreshLayouts()
    }

    /// Installs the standalone marked text targets the layout preview batch reported for `previewKey`. The list
    /// stays cached by key so revisiting a sheet whose previews are already decoded still lists its inline texts.
    func receiveLayoutTargets(_ targets: [LayoutPreviewTarget], for previewKey: String) {
        guard !previewKey.isEmpty else { return }
        layoutTargets[previewKey] = targets
        touchLayoutTargets(previewKey)
        if layoutPicker.state.previewKey == previewKey { refreshContents() }
    }

    /// Applies a parameter state reply for `sheet`: values and visibility refresh in place, and the controls
    /// rebuild only when the schema changed. The same reply carries the spread's contents, which fill the
    /// On-this-spread section.
    func applyInspector(_ state: InspectorState, for sheet: Int, revision: String? = nil) {
        // Controls that go enter what they hold back first, as a change of what they showed.
        if book.editing != nil, !parameterInspector.keepsControls(for: state) { parameterInspector.commitPending() }
        inspectorSheet = sheet
        inspectorState = state
        parameterInspector.apply(state, revision: revision)
        refreshContents()
        if let selected = state.selectedPhoto, let selection = photoSelection,
           selected.spreadId == selection.spread, selected.box == selection.box,
           (selected.page ?? nil) == (selection.page ?? nil) {
            if book.editing != nil, !selectedPhotoView.keepsControls(for: selected) { selectedPhotoView.commitPending() }
            selectedPhotoState = selected
            selectedPhotoView.apply(selected, revision: revision)
            updateSectionVisibility()
        }
    }

    /// Tracks the crop editor's published state: an open crop editor names its box (and attached edit paths), which
    /// shows the selected-photo section and asks the service for its schema and values; closing it hides the section
    /// and restores the spread inspector.
    func updateEditBarState(_ state: EditBarState) {
        let next: PhotoSelection?
        if state.kind == .crop, let spread = state.spread, !spread.isEmpty,
           let box = state.box, !box.isEmpty {
            next = PhotoSelection(spread: spread, page: state.page, box: box, attached: state.attached)
        } else {
            next = nil
        }
        guard next != photoSelection else { return }
        if book.editing != nil { selectedPhotoView.commitPending() }
        photoSelection = next
        selectedPhotoState = nil
        selectedPhotoView.apply(nil)
        updateSectionVisibility()
        guard let next else { return }
        pane.scroll(to: 0)
        book.refreshSelectedPhoto(spread: next.spread, page: next.page, box: next.box, attached: next.attached)
    }

    /// The photo that is selected, if it is on this sheet.
    func selectedPlace(on sheet: String) -> PhotoPlace? {
        photoSelection.flatMap { $0.spread == sheet ? PhotoPlace(page: $0.page, box: $0.box, attached: $0.attached) : nil }
    }

    /// The book has no sheet left: nothing of the last one stays to be changed.
    func showNoSheet() {
        (stateSheet, inspectorSheet, inspectorState, layoutsRevision) = (nil, nil, nil, nil)
        photoSelection = nil
        selectedPhotoState = nil
        layoutPicker.apply(.empty, images: nil)
        parameterInspector.apply(.empty)
        contentsView.apply(.empty, inlineTexts: [])
        selectedPhotoView.apply(nil)
        kept.clear()
        updateSectionVisibility()
    }

    /// Shows what the book has, after a choice that it did not take.
    func showBook() {
        parameterInspector.apply(parameterInspector.state, revision: parameterInspector.basis?.revision)
        book.refreshLayouts()
        book.refreshInspector()
    }

    /// Rebuilds the photo picker when the asset strip's photos change.
    func refreshPhotoChoices() {
        selectedPhotoView.reloadPhotoChoices()
        kept.refresh()
    }

    /// Shows the selected-photo section in place of the layout, contents and spread settings while the crop editor
    /// is open in the expanded inspector; all other modes keep their usual sections.
    private func updateSectionVisibility() {
        let showing = mode == .expanded && photoSelection != nil
        layoutPicker.isHidden = showing
        contentsView.suppressed = showing
        kept.suppressed = mode == .compact || showing
        parameterInspector.isHidden = mode == .compact || showing
        selectedPhotoView.isHidden = !showing
        pane.needsLayout = true
    }

    private func touchLayoutTargets(_ previewKey: String) {
        layoutTargetOrder.removeAll { $0 == previewKey }
        layoutTargetOrder.append(previewKey)
        while layoutTargetOrder.count > 8 {
            layoutTargets.removeValue(forKey: layoutTargetOrder.removeFirst())
        }
    }

    /// Applies the current inspector state to On this spread, prepending the layout's inline text rows before the
    /// boxes and elements the document service lists.
    private func refreshContents() {
        guard let state = inspectorState else { return }
        contentsView.apply(state, inlineTexts: inlineTextItems(for: state))
    }

    /// The layout's standalone marked texts, like Electron's `marked` targets: deduplicated by their edit paths,
    /// in reading order, labelled by the parameters they edit, with the first parameter's value or "Empty".
    private func inlineTextItems(for state: InspectorState) -> [SpreadContentItem] {
        let layout = layoutPicker.state
        guard layout.spreadId == state.spreadId, layout.page == state.page,
              let current = layout.current, let targets = layoutTargets[layout.previewKey] else { return [] }
        touchLayoutTargets(layout.previewKey)
        let fields = state.sections.flatMap(\.fields)
        func field(for path: String) -> ParameterField? {
            if let dot = path.firstIndex(of: ".") {
                let scope = String(path[..<dot]), key = String(path[path.index(after: dot)...])
                if scope == "document" { return fields.first { $0.scope == "document" && $0.key == key } }
                return nil
            }
            return fields.first { $0.scope == "spread" && $0.key == path }
        }
        func display(_ value: ParameterValue) -> String {
            switch value {
            case .string(let text): return text
            case .number(let number): return number == number.rounded() ? String(Int(number)) : String(number)
            case .bool(let flag): return flag ? "true" : "false"
            case .null: return ""
            }
        }
        let candidates = targets.enumerated().filter { _, target in
            target.spread == current && !target.edits.isEmpty
        }.sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if abs(a.y - b.y) > 4 { return a.y < b.y }
            if abs(a.x - b.x) > 0.5 { return a.x < b.x }
            return lhs.offset < rhs.offset
        }
        var seen = Set<String>()
        var items: [SpreadContentItem] = []
        for (_, target) in candidates {
            let key = target.edits.joined(separator: " ")
            guard seen.insert(key).inserted else { continue }
            let resolved = target.edits.compactMap { path -> (label: String, value: String)? in
                guard let field = field(for: path) else { return nil }
                return (field.label, display(field.value))
            }
            guard let first = resolved.first else { continue }
            let label = resolved.map(\.label).joined(separator: ", ")
            let page = state.page ?? target.page
            let itemID = "field:" + key + (page.map { "@\($0)" } ?? "")
            items.append(SpreadContentItem(id: itemID, kind: "text", label: label,
                                           value: first.value.isEmpty ? "Empty" : first.value,
                                           page: page, source: nil, items: nil, overLimit: nil,
                                           edits: target.edits, occurrence: target.occurrence))
        }
        return items
    }

    // MARK: - Selecting on the canvas

    /// A click on an On-this-spread row: the live editor selects that element, opening the same editor a
    /// click on the box itself would. The page (editor-bridge.js `__imageflowSelect`) asks the live frame
    /// where the element is drawn, replays a real click at a point nothing above it covers, and the React
    /// editor's own stage handling opens the crop, text or element editor for it.
    func selectContent(_ item: SpreadContentItem) {
        guard !busy, !book.coordinator.isClosing, let page = book.page, let browser = book.browser, browser.alphaValue >= 0.5,
              book.pending == nil else { return }
        let text = item.isText ? item.edits : nil
        let owner = PageAsksSelectOwner(type: text == nil ? item.kind : "field", id: item.id, edits: text,
                                        occurrence: text == nil ? nil : item.occurrence ?? 0, page: item.page)
        page.send(owner, timeout: Self.editorPatience) { _ in }
    }

    /// The page opens an editor in its turn, behind the sheet it may still be opening or saving.
    private static let editorPatience = Duration.seconds(60)

    /// A document editor's row in Book settings: the page opens that editor's dialog itself, on the sheet it shows,
    /// so no marked node has to be drawn (editor-bridge.js `__imageflowOpenEditor`).
    func openDocumentEditor(_ editor: DocumentEditorEntry) {
        guard !busy, !book.coordinator.isClosing, let page = book.page, let browser = book.browser, browser.alphaValue >= 0.5,
              book.pending == nil else {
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

    /// A choice clicked in the picker: the sheet's layout switches like a sidebar edit — the live editor
    /// finishes first, then the document service commits the switch.
    func perform(_ definition: String) {
        let state = layoutPicker.state
        queue(.layout(definition: definition), sheet: stateSheet, spread: state.spreadId, page: state.page)
    }

    /// A layout chosen in a sidebar row's Change Layout menu: the switch a picker tile click makes, for that row's
    /// sheet rather than the one the picker shows. A split sheet's menu names its left page, as the service lists it.
    func perform(definition: String, sheet: Int) {
        guard let state = book.sidebar.state, state.ids.indices.contains(sheet) else { return }
        queue(.layout(definition: definition), sheet: sheet, spread: state.ids[sheet], page: nil)
    }

    /// A family axis changed in the parameter inspector: the same layout switch, named by the inspector's own
    /// state, so it works before the picker's state has arrived.
    private func performFamilyChoice(_ definition: String) {
        let state = parameterInspector.state
        queue(.layout(definition: definition), sheet: inspectorSheet, spread: state.spreadId, page: state.page, basis: parameterInspector.basis)
    }

    /// A parameter committed in the parameter inspector: one setting of the sheet (or, with scope "document",
    /// of the book) changes as one undoable step, queued like any other edit.
    func perform(parameter key: String, value: ParameterValue, scope: String, basis: ControlBasis?) {
        let state = parameterInspector.state
        queue(.parameter(key: key, value: value, scope: scope), sheet: inspectorSheet,
              spread: state.spreadId, page: state.page, basis: basis)
    }

    /// A box or attached field committed in the selected-photo section: its shared edit path changes as one
    /// undoable step through the service, like the page's own field update.
    private func changeSelectedParameter(_ path: String, _ value: ParameterValue, _ basis: ControlBasis?) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        queue(.selectedParameter(path: path, value: value, selection: selection), sheet: book.requested,
              spread: selection.spread, page: selection.page, basis: basis)
    }

    /// Replace Photo… in the selected-photo section: the same book change as Electron's photo picker.
    private func replacePhoto(_ photo: String) {
        guard let selection = photoSelection, let state = selectedPhotoState, !state.readOnly else { return }
        queue(.replacePhoto(photo: photo, selection: selection), sheet: book.requested,
              spread: selection.spread, page: selection.page, basis: selectedPhotoView.basis)
    }

    /// Why a value is not in the book when the window takes none.
    static let notTaken = "This change was not made: the book is being opened again. Try again in a moment."

    /// `basis`: what the control showed, for a change that is meant for that alone.
    private func queue(_ change: Change, sheet: Int?, spread: String, page: String?, basis: ControlBasis? = nil) {
        // No edit while the window has no service to take it (it is starting over, or gave up): a change queued then
        // would wait for ever, with the Inspector busy under it.
        guard book.acceptsEdits, !busy, let sheet, !spread.isEmpty else {
            // A control that committed while another edit ran must not keep showing a value nothing took.
            switch change {
            case .parameter: parameterInspector.apply(parameterInspector.state)
            case .selectedParameter, .replacePhoto: selectedPhotoView.apply(selectedPhotoState)
            default: break
            }
            if let editing = book.editing { editing.refuse(Self.notTaken) } else if !book.acceptsEdits { NSSound.beep() }
            return
        }
        if let editing = book.editing { return send(change, spread: spread, page: page, basis: basis, to: editing) }
        edit = Edit(change: change, sheet: sheet, spread: spread, page: page)
        book.cancelSettling()
        book.advance()
    }

    /// The edit as the app's own command, where there is one yet.
    private func send(_ change: Change, spread: String, page: String?, basis: ControlBasis?, to editing: BookEditing) {
        switch change {
        case .layout(let definition):
            // A tile means that layout, whatever the sheet has. A family's control means "this one, but with", so it needs the layout it showed.
            let shown = layoutsRevision.map { PanelAnswer(state: layoutPicker.state, revision: $0) }
            book.switchLayout(of: spread, page: page, to: definition, shown: shown?.state.spreadId == spread ? shown : nil,
                              ifStale: basis.map { Self.rule(for: $0) } ?? .apply, in: editing)
        case .parameter(let key, let value, let scope):
            // From where the control was: the form may show another sheet by now.
            let address = Self.address(scope: scope, key: key, spread: basis?.spread ?? spread, page: basis == nil ? page : basis?.page)
            let label = fieldLabel(scope: scope, key: key) + " updated", id = scope + ":" + key
            editing.begin { [self] in
                if await editing.edit([.setParameter(address, to: value.value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis, scope: scope)) { return }
                if scope == "document" { book.sidebar.list.bookSettings.revert(id) } else { parameterInspector.revert(id) }
                book.refreshInspector()
            }
        case .selectedParameter(let path, let value, _):
            guard let address = ParameterAddress(path: path, sheet: ExactString(basis?.spread ?? spread), page: (basis?.page ?? page).flatMap(PageSide.init)) else { return refuseSelected() }
            let sections = selectedPhotoState.map { $0.boxSections + $0.attachedSections } ?? []
            let label = (sections.lazy.flatMap(\.fields).first { $0.path == path }?.label ?? address.key.text) + " updated"
            editing.begin { [self] in
                if await editing.edit([.setParameter(address, to: value.value)], label: label, basedOn: basis?.book, ifStale: Self.rule(for: address, in: basis)) { return }
                selectedPhotoView.revert(path)
                book.refreshInspector()
            }
        case .replacePhoto(let photo, let selection):
            let operation = EditOperation.placePhoto(ExactString(photo), in: ExactString(selection.box), of: ExactString(spread), page: page.flatMap(PageSide.init))
            let label = (book.assets?.photos.first { $0.id == photo }?.title ?? photo) + " placed in " + (selectedPhotoState?.label ?? selection.box)
            editing.begin { [self] in
                // In the place of the photo the section showed, not of one that has come since.
                if await editing.edit([operation], label: label, basedOn: basis?.book, ifStale: Self.rule(for: basis)) { return }
                book.refreshInspector()
            }
        }
    }
    private func refuseSelected() {
        selectedPhotoView.apply(selectedPhotoState, revision: selectedPhotoView.basis?.revision)
        book.refuseUnsupported()
    }

    static func address(scope: String, key: String, spread: String, page: String?) -> ParameterAddress {
        scope == "document" ? ParameterAddress(sheet: nil, key: ExactString(key)) : ParameterAddress(sheet: ExactString(spread), page: page.flatMap(PageSide.init), key: ExactString(key))
    }
    /// A setting of the whole book is the same one in any book.
    static func rule(for basis: ControlBasis?, scope: String) -> EditRequest.StaleRule { scope == "document" ? .apply : rule(for: basis) }
    /// A setting beside a photo: of that photo in its box, or one the template marked there, which may be of the whole book, of the layout or an element of it,
    /// or of another box. Which photo that one held is not known here, so only the very book that was shown will do.
    private static func rule(for address: ParameterAddress, in basis: ControlBasis?) -> EditRequest.StaleRule {
        guard address.sheet != nil else { return .apply }
        if case .box(let id) = address.owner { return id.text == basis?.box ? rule(for: basis) : .refuse }
        var layout = basis
        layout?.box = nil
        return rule(for: layout)
    }
    /// A setting of a layout or a box is of what the control showed: that layout, and that photo in the box.
    private static func rule(for basis: ControlBasis?) -> EditRequest.StaleRule {
        guard let basis, let layout = basis.layout else { return .refuse }
        return .applyIf(.init(sheet: ExactString(basis.spread), page: basis.page.flatMap(PageSide.init), layout: ExactString(layout),
                              box: basis.box.map { .init(ExactString($0), photo: basis.photo.map { ExactString($0) }) }))
    }

    /// Enters at once what the fields of the Inspector, the book's settings and the selected photo hold back: a colour waits for a pause, a text for its end.
    /// Returns when the book has it. Otherwise says why not, which the user has been told.
    func enterPending() async -> String? {
        guard let editing = book.editing else { return nil }
        let refused = editing.refusals.count
        // Again if the user went on meanwhile.
        while uncommittedLoss(in: book.window.firstResponder) != nil {
            commitPending()
            if uncommittedLoss(in: book.window.firstResponder) != nil, editing.refusals.count == refused { editing.refuse("A value in the Inspector could not be entered.") }
            await editing.whenDone()
            guard editing.refusals.count == refused else { return editing.refusals.words }
        }
        return nil
    }

    /// Without waiting for the book.
    func commitPending() {
        parameterInspector.commitPending()
        book.sidebar.list.bookSettings.commitPending()
        selectedPhotoView.commitPending()
    }

    /// The parameter the Inspector shows for the key, as the service last reported it.
    func currentValue(scope: String, key: String) -> ParameterValue? {
        guard let state = inspectorState else { return nil }
        return scope == "document" ? state.documentValues?[key] : state.values[key]
    }

    /// The label the form shows for a field, for what a notice says; the key when the form does not show it.
    func fieldLabel(scope: String, key: String) -> String {
        parameterInspector.state.sections.lazy.flatMap(\.fields).first { $0.scope == scope && $0.key == key }?.label ?? key
    }

    /// An edit this controller holds and has not sent, as the window tells of it when the service ends. `sending` is the
    /// kind of command that was out when it did: an edit of this controller is in flight (told with the request) only
    /// when that was the Inspector's own; anything else (the live editor's save, say) held it back, unseen by the service.
    func waitingLoss(sending operation: DocumentCoordinator.Operation?) -> LostRequest<ParameterValue>? {
        guard let edit, DocumentCoordinator.Operation.heldBack(by: [.inspector, .layouts], whileSending: operation) else { return nil }
        switch edit.change {
        case .parameter(let key, let value, let scope):
            return .parameter(spread: edit.spread, page: edit.page, key: key, scope: scope,
                              old: currentValue(scope: scope, key: key), new: value, text: Self.text(of: value), sent: false,
                              label: fieldLabel(scope: scope, key: key))
        case .layout: return .notSent("The layout change was not applied")
        case .selectedParameter, .replacePhoto: return .notSent("Your last change in the Inspector was not applied")
        }
    }

    /// What was entered into a field of the Inspector, the sidebar's book settings or the selected photo's section and
    /// not committed yet (a text still being typed, a number, a colour waiting for its pause), as a change the window
    /// tells of or applies after the reopen. Looked at before focus moves, which would commit it.
    func uncommittedLoss(in responder: NSResponder?) -> LostRequest<ParameterValue>? {
        let state = parameterInspector.state
        if !state.spreadId.isEmpty {
            if let typed = parameterInspector.uncommittedEdit(in: responder) ?? book.sidebar.list.bookSettings.uncommittedEdit(in: responder) {
                return .parameter(spread: state.spreadId, page: state.page, key: typed.field.key, scope: typed.field.scope,
                                  old: typed.field.value, new: typed.value, text: Self.text(of: typed.value), sent: false,
                                  label: typed.field.label)
            }
        }
        // A box or attached field of the selected photo is not a parameter of the spread: it is named, not applied.
        if let typed = selectedPhotoView.uncommittedEdit(in: responder) {
            return .notSent("Your change to “\(typed.field.label)”" + (Self.text(of: typed.value).map { " (" + InlineDraft.shown($0) + ")" } ?? "") + " was not applied")
        }
        return nil
    }

    private static func text(of value: ParameterValue) -> String? {
        if case .string(let text) = value { return text }
        return nil
    }

    func sendEdit() {
        guard let edit else { return }
        let (sheet, page, revision) = (edit.sheet, edit.page, book.currentRevision)
        switch edit.change {
        case .layout(let definition):
            book.sendInspectorEdit(.layouts, sheet, SwitchLayoutRequest(sheet: sheet, page: page, revision: revision,
                                                                        definition: definition))
        case .parameter(let key, let value, let scope):
            book.sendInspectorEdit(.inspector, sheet, SetParameterRequest(sheet: sheet, page: page, revision: revision,
                                                                          key: key, value: value, scope: scope))
        case .selectedParameter(let path, let value, let selection):
            book.sendInspectorEdit(.inspector, sheet, SetSelectedParameterRequest(
                sheet: sheet, page: page, revision: revision, spread: selection.spread, box: selection.box,
                attached: selection.attached, path: path, value: value))
        case .replacePhoto(let photo, let selection):
            book.sendInspectorEdit(.inspector, sheet, ReplacePhotoRequest(
                sheet: sheet, page: page, revision: revision, spread: selection.spread, box: selection.box,
                attached: selection.attached, photo: photo))
        }
    }

    func fail(_ message: String) {
        edit = nil
        book.report(message)
        NSSound.beep()
        selectedPhotoView.apply(selectedPhotoState)
    }

    /// The coordinator already reported the failure; drop the pending switch and alert, without reporting twice.
    func abandon(_ message: String) {
        edit = nil
        NSSound.beep()
        selectedPhotoView.apply(selectedPhotoState)
    }

    /// The service committed the edit: the book moved to a new revision, the switched spread's sheet preview
    /// is stale, and the coordinator reopens the live editor (the worker reloads it at the new revision).
    func receive(_ result: Result<BookEdit, ServiceFailure>) {
        guard let edit else { return }
        let reply: BookEdit
        switch result {
        case .success(let value): reply = value
        case .failure(let failure):
            fail(failure.message)
            return
        }
        let (next, urls, selected) = (reply.sidebar, reply.previews, reply.sheet)
        guard let previous = book.sidebar.state, next.ids == previous.ids,
              next.ids.count == urls.count, next.ids.count == book.canvas.document.sheets.count,
              next.ids.indices.contains(selected) else {
            fail("The document service sent an inconsistent inspector edit.")
            return
        }
        self.edit = nil
        book.sidebar.accept(next)
        book.previewURLs = urls
        book.currentRevision = reply.revision
        book.requested = selected
        if book.canvas.document.selection != selected { book.canvas.document.selection = selected }
        // While the window is closing this reply only drains the queued edit: no preview pass on the way out.
        guard !book.coordinator.isClosing else { return }
        // The edited spread's preview shows the old output until it renders again (a book setting changes
        // every spread's, and the service lists them all); anything still without artwork needs one too.
        // Refresh only those, so no other sheet's preview is touched.
        var dirty = Set(next.ids.indices.filter { !book.canvas.document.sheets[$0].isReadable })
        // A pass this one replaces may still owe sheets their preview (an outside change dirties them all).
        for id in reply.affectedSpreadIDs + [edit.spread] + book.sidebar.dirtyIDs {
            if let index = next.ids.firstIndex(of: id) { dirty.insert(index) }
        }
        if !dirty.isEmpty { book.beginPreviewPass(urls, first: selected, refreshing: dirty) }
    }
}

extension ControlBasis {
    var book: BookRevision? { revision.map(BookRevision.init(id:)) }
}
