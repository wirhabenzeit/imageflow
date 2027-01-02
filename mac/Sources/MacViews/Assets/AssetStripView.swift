import AppKit
import ImageFlowBookCore
import ImageFlowUI
import Observation
import QuickLookUI
import SwiftUI

/// A menu item that runs a closure: the strip's menus are rebuilt from state on every open, so their actions
/// capture what they change instead of routing through tags.
@MainActor
public final class AssetMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, state: Bool = false, enabled: Bool = true, key: String = "", handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
        self.state = state ? .on : .off
        isEnabled = enabled
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc public func fire() { handler() }
}

/// A non-selectable heading inside a menu.
@MainActor
private func assetMenuHeader(_ title: String) -> NSMenuItem {
    NSMenuItem.sectionHeader(title: title)
}

// MARK: - Asset strip

/// The asset strip in the window of a book. Its header and its tiles are SwiftUI (`AssetHeaderContentView`, `AssetTilesView`); what it lists is `AssetStripModel`'s, and what is
/// selected and in sight `AssetTilesModel`'s. This view has what only AppKit does: the files dropped on it, with Option for the other way to import them, the wheel beside the tiles,
/// the context menu and Quick Look; the drag of tiles is `AssetTilesHost`'s.
///
/// `BookWindowController` pushes fresh snapshots through `apply` (which preserves
/// the selection, the scroll position and the on-screen tiles), tells of drags through
/// `onDragging`, runs the commands of the header, the tiles and the context menu through `onCommand`,
/// and hands over dropped files through `onImportFiles`.
@MainActor
public final class AssetStripView: NSView, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    /// A tile is being dragged, or not any more. The canvas takes the drag itself (CanvasDrops.swift).
    public var onDragging: ((Bool) -> Void)? { get { tilesHost.onDragging } set { tilesHost.onDragging = newValue } }
    /// Runs what is asked for here: a command of the context menu, of the header or of a tile, which the rules let through (`AssetCommandRules`). Quick Look is the strip's own.
    public var onCommand: AssetCommand.Handler? { didSet { headerState.onCommand = onCommand } }
    /// Whether the live editor can take a placement now; the menu item is disabled otherwise.
    public var canPlace: () -> Bool = { false }
    /// The program that a text's folder belongs to, as Obsidian for a note in one of its vaults: its name, and what opens the text there.
    public var programOf: ((AssetItem) -> (name: String, open: () -> Void)?)?
    /// The strip wants another height (its edge was dragged, or another book has its own): the host updates its
    /// height constraint and gives the canvas the difference (C-14).
    public var onPreferredHeightChanged: (() -> Void)?
    /// Files dropped on the strip from Finder or Photos, with the mode the drop means (`copy` or `link`): the
    /// Option key inverts the book's own policy for this drop, as the Electron strip's drop does.
    public var onImportFiles: ((DroppedFiles, ImportMode) -> Void)?
    /// The user chose tiles, or none any more, or pressed one that was chosen before.
    public var onChoose: (() -> Void)?
    /// The expanded strip's height until its edge is dragged: top border, control bar, tiles of 120 pt and the scroller inset below them.
    public static let stripHeight: CGFloat = 1 + 36 + 13 + 120
    /// What the edge can be dragged to. At the least a text card still has its title, a line of the text and its word count; the
    /// largest is Electron's (`limits.bottom` of its panels), and never more than half the canvas column (`BookWindowController`).
    public static let minimumHeight: CGFloat = 126
    public static let maximumHeight: CGFloat = 600
    /// The compact strip's height: top border and one row of small tiles, no control bar.
    public static let compactHeight: CGFloat = 72

    /// The strip's height: compact is fixed; otherwise it is the one its edge was dragged to.
    public var preferredHeight: CGFloat {
        compact ? Self.compactHeight : expandedHeight
    }
    private var expandedHeight: CGFloat { Self.bounded(model.viewOptions.height.map { CGFloat($0) } ?? Self.stripHeight) }
    private static func bounded(_ height: CGFloat) -> CGFloat { min(maximumHeight, max(minimumHeight, height.rounded())) }

    /// The edge is dragged: the tiles follow. `isOver` keeps the height for the book.
    public func setPanelHeight(_ height: CGFloat, isOver: Bool) {
        let wanted = Double(Self.bounded(height))
        if model.viewOptions.height != wanted { tiles.holdCentre() }
        model.setHeight(wanted, isOver: isOver)
        tellHeight()
    }

    /// A single row of small thumbnails filling the height, without the tab, filter and toolbar bar. Drag,
    /// selection and Quick Look keep working; the active tab, search and filters still apply.
    public var compact: Bool {
        get { model.isCompact }
        set {
            guard newValue != compact else { return }
            barView.isHidden = newValue
            barHeightConstraint.constant = newValue ? 0 : Metrics.barHeight
            tiles.setCompact(newValue)
        }
    }

    private enum Metrics {
        /// The small controls of the header with as much room above as below them.
        static let barHeight: CGFloat = 36
        static let barInset: CGFloat = 12
    }

    public let model: AssetStripModel
    public private(set) lazy var tiles = AssetTilesModel(model)
    /// The height that the host was told last, of the strip that is not compact.
    private var toldHeight = AssetStripView.stripHeight

    private let backgroundView = NSBox()
    private let topBorder = NSBox()
    private let barView = NSView()
    public private(set) lazy var headerState = AssetHeaderState(model)
    public var isReadOnly: Bool { get { headerState.isReadOnly } set { headerState.isReadOnly = newValue } }
    private lazy var barHost = NSHostingView(rootView: AssetHeaderContentView(state: headerState))
    private lazy var tilesHost = AssetTilesHost(tiles)
    /// What a file drag over the strip will do, as the guide's label at the window's bottom does: "Copy into
    /// the book" or "Link to the originals", changing while Option is held.
    private let dropHint = NSTextField(labelWithString: "")
    private let drops = DropReader<DroppedFiles>()
    private var barHeightConstraint: NSLayoutConstraint!
    /// The Quick Look panel while this strip is its controller.
    private var previewPanel: QLPreviewPanel?

    // MARK: - Lifecycle

    public init(frame frameRect: NSRect, preferences: PanelPreferences = PanelPreferences()) {
        model = AssetStripModel(preferences)
        super.init(frame: frameRect)
        configureView()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureView() {
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        // One surface with the status bar below it.
        (backgroundView.boxType, backgroundView.borderWidth, backgroundView.cornerRadius, backgroundView.fillColor) = (.custom, 0, 0, .windowBackgroundColor)
        addSubview(backgroundView)

        topBorder.translatesAutoresizingMaskIntoConstraints = false
        topBorder.boxType = .separator
        // A separator is not sure which way it goes, and would like to be a point wide.
        topBorder.setContentHuggingPriority(.fittingSizeCompression, for: .horizontal)
        addSubview(topBorder)

        barView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(barView)

        model.onChange = { [weak self] in self?.changed($0, before: $1) }
        headerState.onCustomGap = { [weak self] in self?.promptForGapMinutes() }
        headerState.filter.sourceIcon = { AssetAppIcons.images[$0] }

        // Its place is the bar's: with sizes of its own SwiftUI and Auto Layout change each other without end.
        barHost.sizingOptions = []
        barHost.translatesAutoresizingMaskIntoConstraints = false
        barView.addSubview(barHost)

        tiles.onChoose = { [weak self] in self?.chose() }
        tiles.onOpen = { [weak self] in self?.showQuickLook() }
        tiles.onClick = { [weak self] in self.map { _ = $0.window?.makeFirstResponder($0.tilesHost) } }
        tiles.editor = { [weak self] in self?.editHandler(for: $0) }
        tiles.sourceIcon = { AssetAppIcons.images[$0] }
        tiles.fileIcon = AssetAppIcons.icon
        tilesHost.menuAt = { [weak self] in self?.contextMenu(at: $0) }
        tilesHost.onKey = { [weak self] in self?.handleKeyDown($0) ?? false }
        tilesHost.sizingOptions = []
        tilesHost.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tilesHost)

        offerPlacing()

        dropHint.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        dropHint.textColor = .labelColor
        dropHint.isHidden = true
        dropHint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dropHint)

        barHeightConstraint = barView.heightAnchor.constraint(equalToConstant: Metrics.barHeight)
        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),

            topBorder.topAnchor.constraint(equalTo: topAnchor),
            topBorder.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBorder.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBorder.heightAnchor.constraint(equalToConstant: 1),

            barView.topAnchor.constraint(equalTo: topBorder.bottomAnchor),
            barView.leadingAnchor.constraint(equalTo: leadingAnchor),
            barView.trailingAnchor.constraint(equalTo: trailingAnchor),
            barHeightConstraint,

            barHost.topAnchor.constraint(equalTo: barView.topAnchor),
            barHost.bottomAnchor.constraint(equalTo: barView.bottomAnchor),
            barHost.leadingAnchor.constraint(equalTo: barView.leadingAnchor),
            barHost.trailingAnchor.constraint(equalTo: barView.trailingAnchor),

            tilesHost.topAnchor.constraint(equalTo: barView.bottomAnchor),
            tilesHost.leadingAnchor.constraint(equalTo: leadingAnchor),
            tilesHost.trailingAnchor.constraint(equalTo: trailingAnchor),
            tilesHost.bottomAnchor.constraint(equalTo: bottomAnchor),

            dropHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.barInset),
            dropHint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
        setAccessibilityLabel("Asset strip")
        // Files from Finder or Photos.app land here: the strip is the drop destination. Its own tiles drag out
        // with string tokens, which never match the file type, so an internal drag passes through untouched.
        registerForDraggedTypes(DroppedFiles.types)
        NotificationCenter.default.addObserver(self, selector: #selector(scrollersChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    @objc private func scrollersChanged() { needsLayout = true }

    /// A turn of the wheel that the tiles did not take (up and down, or over the header) ends here: sideways it scrolls the tiles, anything else does nothing. It never goes on to
    /// what is behind the panel.
    public override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), !tilesHost.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        // A wheel that counts lines.
        tiles.scroll(by: -event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 10))
    }

    /// How far the tiles are scrolled, for checks.
    public var scrolledBy: CGFloat { tiles.offset }

    /// The tiles follow the strip's height, with what is in the middle staying there. They are told before they are drawn at the new size, so that both come at once.
    public override func layout() {
        tiles.resize(to: CGSize(width: bounds.width, height: bounds.height - 1 - (compact ? 0 : Metrics.barHeight)),
                     scroller: NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
        super.layout()
    }

    /// The asset in the middle of what is shown, for checks.
    public var centreID: String? { tiles.centreID }

    // MARK: - The bar in a narrow window

    private func stripRect(fromBar rect: CGRect) -> NSRect {
        guard !barView.isHidden, rect != .zero else { return .zero }
        let bar = convert(barView.bounds, from: barView)
        return NSRect(x: bar.minX + rect.minX, y: bar.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// One control of the bar as it stands, for checks.
    public struct BarControl {
        public let name: String
        /// What it says; empty for one that shows its symbol alone.
        public let title: String
        public let toolTip: String?
        /// In the strip's coordinates.
        public let frame: NSRect
        /// Narrower than what it says.
        public let isCut: Bool
    }

    public var barControls: [BarControl] {
        layoutSubtreeIfNeeded()
        return headerState.controls(in: bounds.width).map {
            BarControl(name: $0.name, title: $0.title, toolTip: $0.toolTip, frame: stripRect(fromBar: $0.frame), isCut: $0.isCut)
        }
    }

    // MARK: - Public API

    private func changed(_ change: AssetStripModel.Change, before: [AssetStripModel.Section]) {
        tiles.changed(change)
        if change != .looks { reloadQuickLookIfOpen() }
        tellHeight()
        if change == .tab { onChoose?() }
    }

    /// Another book has its own height, and the edge can be dragged.
    private func tellHeight() {
        guard expandedHeight != toldHeight else { return }
        toldHeight = expandedHeight
        if !compact { onPreferredHeightChanged?() }
    }

    /// The selected asset shown first in the strip.
    public var selectedID: String? { tiles.selected.first?.source }
    public var selectedIDs: [String] { tiles.selected.map(\.source) }
    /// The selected assets with their kind, since photos, texts and files may share an ID.
    public var selectedKeys: [AssetKey] { tiles.selected.map(\.id) }
    /// The shown assets' IDs in strip order, for checks.
    public var displayedIDs: [String] { model.sections.flatMap { $0.assets.map(\.source) } }

    /// The tiles in sight in strip coordinates, in list order, for the one-row and sizing checks (C-14).
    public var tileFrames: [NSRect] {
        layoutSubtreeIfNeeded()
        return tiles.inSight.map { stripRect(ofTile: $0.place) }
    }
    private func stripRect(ofTile place: AssetTileLayout.Tile) -> NSRect {
        let frame = tiles.frame(of: place)
        return NSRect(x: frame.minX, y: tilesHost.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The control bar's frame in strip coordinates (zero while compact), for the bar check (C-5).
    public var barFrame: NSRect { barView.isHidden ? .zero : convert(barView.bounds, from: barView) }

    /// The badge strings of the visible tiles by asset ID ("3×", capture time), for checks (C-1, C-11).
    public var tileBadgeTexts: [String: [String]] {
        var texts: [String: [String]] = [:]
        for tile in tiles.inSight {
            switch tile.content {
            case .photo(let model):
                let badges = model.badges
                texts[tile.id.id] = [badges.count.map { "count:" + $0 }, badges.source.map { _ in "source" }, badges.time.map { "time:" + $0 }, badges.state.map { "state:" + $0 }].compactMap { $0 }
            case .text(let model): texts[tile.id.id] = model.words.source == nil ? [] : ["source"]
            case .file(let model): texts[tile.id.id] = model.words.source == nil ? [] : ["source"]
            }
        }
        return texts
    }

    private func chose() {
        reloadQuickLookIfOpen()
        onChoose?()
    }
    public func shows(_ id: String) -> Bool { tiles.shows(id) }
    /// Selects the shown assets with these IDs. `chooses`: as clicks would.
    public func select(ids: [String], chooses: Bool = false) {
        tiles.select(Set(ids))
        if chooses { chose() }
    }

    /// The pencil's edit handler for one text (C-7).
    private func editHandler(for text: AssetItem) -> (() -> Void)? {
        guard AssetCommandRules.allows(.edit, for: [Self.subject(text)], in: commandContext) else { return nil }
        return { [weak self] in self?.perform(.edit, [text.id]) }
    }

    /// The parts of the text and file cards in sight, by asset, in their card's coordinates; for checks.
    public var cardParts: [String: [(name: String, text: String, frame: NSRect)]] {
        layoutSubtreeIfNeeded()
        var cards: [String: [(name: String, text: String, frame: NSRect)]] = [:]
        for tile in tiles.inSight {
            let frames: [String: CGRect], texts: [String: String]
            switch tile.content {
            case .photo: continue
            case .text(let model): (frames, texts) = (model.parts.frames, ["title": model.words.title, "file": model.words.fileName, "excerpt": model.words.excerpt, "line": Self.line(model.words.state, model.words.line)])
            case .file(let model): (frames, texts) = (model.parts.frames, ["title": model.words.title, "line": Self.line(model.words.state, model.words.line)])
            }
            let height = tiles.layout.tileHeight
            cards[tile.id.id] = frames.sorted { $0.key < $1.key }.map { ($0.key, texts[$0.key] ?? "", NSRect(x: $0.value.minX, y: height - $0.value.maxY, width: $0.value.width, height: $0.value.height)) }
        }
        return cards
    }

    private static func line(_ state: String?, _ rest: String) -> String { [state, rest].compactMap { $0 }.joined(separator: " · ") }

    // MARK: - Keyboard

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let characters = event.charactersIgnoringModifiers ?? ""
        if modifiers == .command || modifiers == [.command, .shift] {
            switch characters {
            case "f" where !compact: headerState.requestSearchFocus(); return true
            default: return false
            }
        }
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        if characters == " " {
            toggleQuickLook()
            return true
        }
        let extends = modifiers == .shift
        switch event.keyCode {
        case 123: tiles.move(.by(-1), extending: extends) // Left
        case 124: tiles.move(.by(1), extending: extends) // Right
        case 115: tiles.move(.first, extending: extends) // Home
        case 119: tiles.move(.last, extending: extends) // End
        case 36, 76: // Return, and Enter of the number pad
            guard !extends, onCommand != nil, !tiles.selected.isEmpty else { return false }
            // Held down, it places once.
            if !event.isARepeat { placeOnCurrentSpread(tiles.selected.map(\.id)) }
        default: return false
        }
        return true
    }

    // MARK: - The menus of the header

    /// The View menu items for `TestControl` and `menuShot`, built directly from `headerState.viewMenuSections()`
    /// so checks exercise the exact same item list and action dispatch as `AssetHeaderContentView`.
    public func viewMenuItems() -> [NSMenuItem] {
        let sections = headerState.viewMenuSections()
        var items: [NSMenuItem] = []
        for (index, section) in sections.enumerated() {
            if index > 0 { items.append(.separator()) }
            if let heading = section.heading { items.append(assetMenuHeader(heading)) }
            for item in section.items {
                items.append(AssetMenuItem(item.title, state: item.isChecked) { [weak self] in
                    self?.headerState.performViewMenuAction(item.action)
                })
            }
        }
        return items
    }

    /// Group by a custom time gap: the minutes a run may rest before the next group starts (1…10080), as
    /// Electron's TimeGapDialog asks.
    private func promptForGapMinutes() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Group Photos by Time Gap"
        alert.informativeText = "Start a new group after this many minutes without a photo."
        let field = NSTextField(string: "\(model.viewOptions.gapMinutes)")
        field.setAccessibilityLabel("Minutes")
        alert.accessoryView = field
        alert.addButton(withTitle: "Group Photos")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self,
                  let minutes = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
            self.model.updateView {
                $0.grouping = .gap
                $0.gapMinutes = min(10080, max(1, minutes))
            }
        }
    }

    // MARK: - Context menu

    /// The tile menu, for the selection (a right-click on an unselected tile selects it first), in
    /// this order, with an item of its own first for a text:
    /// Quick Look, Place on Current Spread, its placements, Rename… where the book owns the file, Show in
    /// Finder, the text's own Edit items, then the provider and repair commands (Show in Lightroom Classic
    /// for a reachable catalog, Open Lightroom Classic while its photos are offline, Retry where no provider
    /// offers anything better, Locate… / Locate Folder… where one does) — and Remove from Book last (C-12,
    /// C-13), which the host confirms for what is placed and runs undoable.
    public func contextMenu() -> NSMenu? {
        let chosen = tiles.selected
        guard let first = chosen.first else { return nil }
        let menu = NSMenu(), keys = chosen.map(\.id), subjects = chosen.map(Self.subject), context = commandContext
        menu.autoenablesItems = false
        func add(_ command: AssetCommand, to target: NSMenu? = nil, _ title: (Int) -> String) {
            guard let offer = AssetCommandRules.offer(command, for: subjects, in: context) else { return }
            (target ?? menu).addItem(AssetMenuItem(title(offer.subjects.count), enabled: offer.isEnabled) { [weak self] in self?.perform(command, keys) })
        }
        // A text's own way in: the pencil's action (C-7, C-13).
        add(.edit) { _ in "Edit Text…" }
        add(.quickLook) { $0 > 1 ? "Quick Look \($0) Items" : "Quick Look “\(first.name)”" }
        add(.placeOnCurrentSpread) { $0 > 1 ? "Place \($0) Assets on Current Spread" : "Place on Current Spread" }
        if chosen.count == 1, let place = first.sheets.first {
            if first.sheets.count == 1 { add(.goTo(place.sheet)) { _ in "Go to \(place.label)" } } else {
                let item = NSMenuItem(title: "Show Placements", action: nil, keyEquivalent: ""), submenu = NSMenu()
                for place in first.sheets { add(.goTo(place.sheet), to: submenu) { _ in place.label } }
                item.submenu = submenu
                menu.addItem(item)
            }
        }
        // Where the book owns the file: a linked original keeps its name (C-13).
        add(.rename) { _ in "Rename…" }
        add(.copyIntoBook) { $0 == 1 ? "Copy into Book…" : "Copy \($0) into Book…" }
        menu.addItem(.separator())
        add(.reveal) { _ in "Show in Finder" }
        if chosen.count == 1, first.kind == .text, let program = programOf?(first) {
            // A note in a vault opens there; any other text in the default app.
            menu.addItem(AssetMenuItem("Open in " + program.name) { program.open() })
        } else { add(.openInApp) { _ in "Open in Default App" } }
        // The repair section is offered only for sources that are not
        // available and only where their provider says a repair exists.
        add(.showInLightroom) { _ in "Show in Lightroom Classic" }
        add(.refreshLightroom) { _ in "Refresh from Lightroom Classic" }
        add(.showInPhotos) { _ in "Show in Photos" }
        add(.launchLightroom) { _ in "Open Lightroom Classic" }
        add(.allowPhotos) { _ in "Allow Access to Photos…" }
        add(.retry) { _ in "Retry" }
        add(.locate) { _ in "Locate…" }
        add(.locateFolder) { _ in "Locate Folder…" }
        // Remove from Book last, as the Electron asset menu ends with it: one undoable step that clears
        // the placements with it (C-12, C-13). The host asks again for what is placed.
        menu.addItem(.separator())
        add(.remove) { $0 > 1 ? "Remove \($0) Assets from Book" : "Remove from Book" }
        return menu
    }

    // MARK: - What the rules allow

    /// A photo whose original is not here can still be looked at: its preview is.
    private static func subject(_ asset: AssetItem) -> AssetSubject { AssetSubject(asset, hasFile: asset.shownPath != nil) }
    /// Says that a command was not for what is selected any more.
    public var beep: () -> Void = { NSSound.beep() }
    private var commandContext: AssetCommandContext { .init(acceptsEdits: !isReadOnly, canPlace: canPlace()) }

    /// Runs a command for those of these assets that it is for, as the book has them now: they, the book or its sheet may be others since it was offered. Whether it ran.
    @discardableResult
    private func perform(_ command: AssetCommand, _ keys: [AssetKey]) -> Bool {
        let assets = model.assets(keys)
        guard let offer = AssetCommandRules.offer(command, for: assets.map(Self.subject), in: commandContext), offer.isEnabled else {
            beep()
            return false
        }
        let taken = Set(offer.subjects.map(\.key))
        if command == .quickLook { showQuickLook() } else { onCommand?(command, assets.filter { taken.contains($0.id) }) }
        return true
    }

    // MARK: - Placing without a drag

    /// As the context menu's item: ↩ for the selected tiles, and for one tile an action of VoiceOver, which takes the selection along if the tile is part of it, as a drag does.
    @discardableResult
    private func placeOnCurrentSpread(_ keys: [AssetKey]) -> Bool { perform(.placeOnCurrentSpread, keys) }

    /// Gives the photos and texts that have a tile the action for it, now and whenever others get one. Whether the sheet on show can take one is asked as it is used.
    private func offerPlacing() {
        let (shown, isOffered) = withObservationTracking { (tiles.shown, !headerState.isReadOnly) } onChange: { [weak self] in
            // This comes before the change.
            DispatchQueue.main.async { self?.offerPlacing() }
        }
        for tile in shown {
            let key = tile.id, action: (() -> Void)? = isOffered ? { [weak self] in self.map { _ = $0.placeOnCurrentSpread($0.tiles.dragged(with: key)) } } : nil
            switch tile.content {
            case .photo(let model): model.offerPlacing(action)
            case .text(let model): model.offerPlacing(action)
            case .file: break
            }
        }
    }

    /// The menu for a right-click at a point of the tiles, from their upper left corner.
    private func contextMenu(at point: CGPoint) -> NSMenu? {
        guard let asset = tiles.asset(at: point) else { return nil }
        if !tiles.selection.contains(asset.source) { tiles.click(asset.source) }
        return contextMenu()
    }

    // MARK: - Quick Look

    private var previewAssets: [AssetItem] {
        tiles.selected.filter { $0.shownPath != nil }
    }

    private func toggleQuickLook() {
        guard !previewAssets.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func showQuickLook() {
        guard !previewAssets.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    /// Quick Look of an asset of the tab on show, which it selects; false if there is no file to show.
    public func quickLook(id: String) -> Bool {
        select(ids: [id])
        guard previewAssets.contains(where: { $0.source == id }) else { return false }
        window?.makeFirstResponder(tilesHost)
        showQuickLook()
        return true
    }

    public var isQuickLookOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    private func reloadQuickLookIfOpen() {
        guard let panel = previewPanel, panel.isVisible else { return }
        panel.reloadData()
    }

    // Quick Look calls these three on the main thread, which their declaration in Objective-C does not say.
    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            previewPanel = panel
            panel.dataSource = self
            panel.delegate = self
        }
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
            previewPanel = nil
        }
    }

    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewAssets.count
    }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let assets = previewAssets
        guard assets.indices.contains(index), let path = assets[index].shownPath else { return nil }
        return AssetPreviewItem(url: URL(fileURLWithPath: path), title: assets[index].name)
    }

    // MARK: - File drop destination

    /// The files a drag carries that the book can take, or nil when it carries none: only a drag from another app lands here.
    private func droppedFiles(_ info: NSDraggingInfo) -> DroppedFiles? { drops.read(info) { DroppedFiles($0, accept: model.state.fileTypes) } }

    private func dropMode(optionHeld: Bool = NSEvent.modifierFlags.contains(.option)) -> ImportMode { DroppedFiles.mode(model.state, optionHeld: optionHeld) }

    /// The drop a drag delivered, as a test drives the same path without a dragging session.
    public func performFileDrop(_ files: [URL], optionHeld: Bool) {
        guard !files.isEmpty else { return }
        onImportFiles?(DroppedFiles(files, accept: model.state.fileTypes), dropMode(optionHeld: optionHeld))
    }

    /// The label the guide puts at the bottom of the window while files are dragged over it: which of copy or
    /// link the drop will do, and that Option changes it.
    private func showDropHint() {
        let link = dropMode() == .link
        dropHint.stringValue = link
            ? "Linking to the originals — hold Option to copy them into the book"
            : "Copying into the book — hold Option to link to the originals"
        dropHint.isHidden = false
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        drops.forget()
        return draggingUpdated(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let dropped = droppedFiles(sender) else { return [] }
        showDropHint()
        sender.numberOfValidItemsForDrop = dropped.accepted
        return dropped.operation(sender.draggingSourceOperationMask, mode: dropMode())
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHint.isHidden = true
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        dropHint.isHidden = true
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        droppedFiles(sender) != nil
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let files = droppedFiles(sender) else { return false }
        dropHint.isHidden = true
        onImportFiles?(files, dropMode())
        return true
    }
}

private extension AssetStripModel {
    /// These, in this order, as far as the book has them.
    func assets(_ keys: [AssetKey]) -> [AssetItem] {
        guard keys.count > 1 else { return keys.compactMap { state[$0] } }
        let wanted = Set(keys)
        let found = state.items.filter { wanted.contains($0.id) }.map { ($0.id, $0) }
        let known = Dictionary(found) { first, _ in first }
        return keys.compactMap { known[$0] }
    }
}

// MARK: - Quick Look item

/// Of no actor: Quick Look also reads an item on a thread of its own while it loads the file, which its declaration in Objective-C does not say. One of the main actor would stop the app there.
final class AssetPreviewItem: NSObject, QLPreviewItem, Sendable {
    private let url: URL
    private let title: String

    init(url: URL, title: String) {
        self.url = url
        self.title = title
        super.init()
    }

    var previewItemURL: URL? { url }
    var previewItemTitle: String? { title }
}
