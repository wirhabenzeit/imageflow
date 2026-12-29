import AppKit
import ImageFlowUI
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
/// `onDragging`, acts on the context menu's book commands through `onPlace` and `onGoTo`,
/// and hands imports over through `onImport` (the panel) and `onImportFiles` (a drop) and the repair
/// callbacks (`onLocate`, `onLocateFolder`, `onRetry`, `onShowInLightroom`, `onLaunchLightroom`).
@MainActor
public final class AssetStripView: NSView, @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate {
    /// A tile is being dragged, or not any more. The canvas takes the drag itself (CanvasDrops.swift).
    public var onDragging: ((Bool) -> Void)? { get { tilesHost.onDragging } set { tilesHost.onDragging = newValue } }
    /// Place on Current Spread, for the chosen assets of one kind; nil leaves the menu item out.
    public var onPlace: ((AssetKind, [String]) -> Void)?
    /// Whether the live editor can take a placement now; the menu item is disabled otherwise.
    public var canPlace: (() -> Bool)?
    /// Go to a sheet, by the sidebar's sheet index.
    public var onGoTo: ((Int) -> Void)?
    /// Remove from Book, for the chosen assets of one kind: the host confirms what is placed and runs the
    /// undoable removal (C-12, C-13).
    public var onRemove: ((AssetKind, [String]) -> Void)?
    /// Rename…, for one chosen text or file the book owns, with its current name: the host prompts and runs
    /// the change (C-13).
    public var onRename: ((AssetKind, String, String) -> Void)?
    /// The pencil and Edit Text…: the host's editor.
    public var onEditText: ((TextAsset) -> Void)?
    /// The program that a text's folder belongs to, as Obsidian for a note in one of its vaults: its name, and what opens the text there.
    public var programOf: ((TextAsset) -> (name: String, open: () -> Void)?)?
    /// New Text, the bar's button on the Texts tab: the host prompts for the name and creates the text (C-7).
    public var onNewText: (() -> Void)?
    /// The strip wants another height (its edge was dragged, or another book has its own): the host updates its
    /// height constraint and gives the canvas the difference (C-14).
    public var onPreferredHeightChanged: (() -> Void)?
    /// Import…, the bar's button: the host opens its panel (files and folders, copy into the book or link).
    public var onImport: (() -> Void)?
    /// Files dropped on the strip from Finder or Photos, with the mode the drop means (`copy` or `link`): the
    /// Option key inverts the book's own policy for this drop, as the Electron strip's drop does.
    public var onImportFiles: ((DroppedFiles, String) -> Void)?
    /// Locate…, the repair menu item of one chosen asset whose provider offers it.
    public var onLocate: ((AssetKind, String) -> Void)?
    /// Locate Folder…, the repair menu item for any missing source the chosen folder may hold.
    public var onLocateFolder: (() -> Void)?
    /// Retry, the repair menu item while no provider offers anything better.
    public var onRetry: (() -> Void)?
    /// The photos' library is to hand them over anew.
    public var onRefresh: (([String]) -> Void)?
    /// The user chose tiles, or none any more, or pressed one that was chosen before.
    public var onChoose: (() -> Void)?
    /// Manage Assets…
    public var onManage: (() -> Void)? { get { headerState.onManage } set { headerState.onManage = newValue } }
    /// Copy into Book…, for chosen assets whose originals are outside the book: the host asks first.
    public var onCopy: (([(kind: AssetKind, id: String)]) -> Void)?
    /// Show in Photos, for chosen photos of the library of Apple Photos.
    public var onShowInPhotos: (([String]) -> Void)?
    /// Show in Lightroom Classic, for chosen photos of a reachable catalog.
    public var onShowInLightroom: ((AssetKind, [String]) -> Void)?
    /// Open Lightroom Classic, the repair menu item while its photos are offline.
    public var onLaunchLightroom: (() -> Void)?
    /// Allow Access to Photos…, the repair menu item for photos of a library ImageFlow may not read (Apple Photos).
    public var onAllowPhotos: (() -> Void)?

    /// The expanded strip's height until its edge is dragged: top border, control bar, tiles of 120 pt and the scroller inset below them.
    public static let stripHeight: CGFloat = 1 + 36 + 13 + 120
    /// What the edge can be dragged to. At the least a text card still has its title, a line of the text and its word count; the
    /// largest is Electron's (`limits.bottom` of src/panels.tsx), and never more than half the canvas column (`BookWindowController`).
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

    public let model = AssetStripModel()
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

    public override init(frame frameRect: NSRect) {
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
        headerState.onNewText = { [weak self] in self?.onNewText?() }
        headerState.onLocateFolder = { [weak self] in self?.onLocateFolder?() }
        headerState.onCopyFiles = { [weak self] in
            guard let self else { return }
            onCopy?(model.outsideFiles.map { (AssetKind.file, $0.id) })
        }
        headerState.onImport = { [weak self] in self?.onImport?() }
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
        headerState.barWidth = bounds.width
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
        for _ in 0..<AssetHeaderState.BarFit.allCases.count {
            let before = headerState.barFit
            layoutSubtreeIfNeeded()
            if headerState.barFit == before { break }
        }
        return headerState.controls().map {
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
    public var selectedID: String? { tiles.selected.first?.id }
    public var selectedIDs: [String] { tiles.selected.map(\.id) }
    /// The shown assets' IDs in strip order, for checks.
    public var displayedIDs: [String] { model.sections.flatMap { $0.assets.map(\.id) } }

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

    /// What each visible photo tile shows of its picture ("loaded", "loading" or "failed"), by asset ID, for checks.
    public var tileThumbnailStates: [String: String] {
        tiles.inSight.reduce(into: [:]) { states, tile in if case .photo(let model) = tile.content { states[tile.id.id] = model.loadState.rawValue } }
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

    /// Where a menu opens, in the strip's coordinates: the Filter or View button, or the first selected
    /// tile; for checks that photograph the menus.
    public func menuAnchor(_ which: String) -> NSRect? {
        switch which {
        case "filter":
            let rect = stripRect(fromBar: headerState.geometry.filter)
            return rect == .zero ? nil : rect
        case "view":
            let rect = stripRect(fromBar: headerState.geometry.view)
            return rect == .zero ? nil : rect
        default:
            return tiles.shown.first { tiles.selection.contains($0.id.id) }.map { stripRect(ofTile: $0.place) }
        }
    }

    /// The pencil's edit handler for one text (C-7).
    private func editHandler(for text: TextAsset) -> (() -> Void)? {
        guard canEdit(text) else { return nil }
        return { [weak self] in self?.onEditText?(text) }
    }
    private func canEdit(_ text: TextAsset) -> Bool { !isReadOnly && (text.originalPath != nil || text.provider == "linked") }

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
        default: return false
        }
        return true
    }

    // MARK: - Drag source

    /// For checks: what is dragged when this tile is pressed and moved, with the selection as it is.
    public func dragWriters(_ kind: AssetKind, _ id: String) -> [NSPasteboardWriting] {
        guard model.activeTab == kind, tiles.shows(id) else { return [] }
        return tiles.dragged(with: .init(kind, id)).map { AssetDragItem($0).pasteboardItem }
    }

    // MARK: - The menus of the header

    /// What the open popover shows, for pictures.
    public var filterPopoverContent: NSView? {
        guard headerState.showsFilter else { return nil }
        return window?.childWindows?.first { $0.className.contains("Popover") }?.contentView
    }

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

    /// The tile menu, for the selection (a right-click on an unselected tile selects it first), the
    /// Electron asset menu's order (src/asset-menu.ts) with the native shell's own first item for a text:
    /// Quick Look, Place on Current Spread, its placements, Rename… where the book owns the file, Show in
    /// Finder, the text's own Edit items, then the provider and repair commands (Show in Lightroom Classic
    /// for a reachable catalog, Open Lightroom Classic while its photos are offline, Retry where no provider
    /// offers anything better, Locate… / Locate Folder… where one does) — and Remove from Book last (C-12,
    /// C-13), which the host confirms for what is placed and runs undoable.
    public func contextMenu() -> NSMenu? {
        let chosen = tiles.selected
        guard let first = chosen.first else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // A text's own way in: the pencil's action, the in-app editor where one exists, the default app
        // otherwise (C-7, C-13).
        if chosen.count == 1, case .text(let text) = first {
            menu.addItem(AssetMenuItem("Edit Text…", enabled: canEdit(text)) { [weak self] in self?.onEditText?(text) })
        }
        let previewable = chosen.contains { $0.path != nil }
        menu.addItem(AssetMenuItem(chosen.count > 1 ? "Quick Look \(chosen.count) Items" : "Quick Look “\(first.title)”",
                                   enabled: previewable) { [weak self] in self?.showQuickLook() })
        if let onPlace, first.kind != .file {
            let ofKind = chosen.filter { $0.kind == first.kind }
            let title = ofKind.count > 1 ? "Place \(ofKind.count) Assets on Current Spread" : "Place on Current Spread"
            menu.addItem(AssetMenuItem(title, enabled: canPlace?() ?? true) {
                onPlace(first.kind, ofKind.map(\.id))
            })
        }
        if chosen.count == 1, let onGoTo {
            let places = first.places
            if places.count == 1 {
                menu.addItem(AssetMenuItem("Go to \(places[0].label)") { onGoTo(places[0].sheet) })
            } else if places.count > 1 {
                let item = NSMenuItem(title: "Show Placements", action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                for place in places {
                    submenu.addItem(AssetMenuItem(place.label) { onGoTo(place.sheet) })
                }
                item.submenu = submenu
                menu.addItem(item)
            }
        }
        // Rename…, where the book owns the file: a linked original keeps its name (C-13).
        if chosen.count == 1, first.kind != .photo, let onRename {
            let linked = first.provider == "linked"
            let fileName: String
            switch first {
            case .text(let text): fileName = text.fileName
            case .file(let file): fileName = file.fileName
            case .photo: fileName = ""
            }
            menu.addItem(AssetMenuItem("Rename…",
                                       enabled: !linked && first.sourceState != "missing" && !isReadOnly) {
                onRename(first.kind, first.id, fileName)
            })
        }
        let outside = chosen.filter { ($0.provider ?? "package") != "package" }
        if !outside.isEmpty, let onCopy {
            menu.addItem(AssetMenuItem(outside.count == 1 ? "Copy into Book…" : "Copy \(outside.count) into Book…", enabled: !isReadOnly) { onCopy(outside.map { ($0.kind, $0.id) }) })
        }
        menu.addItem(.separator())
        let paths = chosen.compactMap(\.path)
        menu.addItem(AssetMenuItem("Show in Finder", enabled: !paths.isEmpty && paths.count == chosen.count) {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        })
        if chosen.count == 1, case .text(let text) = first {
            // A note in a vault opens there; any other text in the default app.
            if let program = programOf?(text) { menu.addItem(AssetMenuItem("Open in " + program.name) { program.open() }) } else {
                menu.addItem(AssetMenuItem("Open in Default App", enabled: text.originalPath != nil) {
                    if let path = text.originalPath { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                })
            }
        }
        // The repair section as the Electron asset menu orders it, offered only for sources that are not
        // available and only where their provider says a repair exists (src/asset-menu.ts assetMenu).
        let missing = chosen.contains { $0.sourceState != nil && $0.sourceState != "available" }
        let offers = { (repair: String) in
            chosen.contains { asset in
                guard let state = asset.sourceState, state != "available" else { return false }
                return (asset.repairs ?? ["locate", "locate-folder"]).contains(repair)
            }
        }
        let lightroom = chosen.filter { $0.provider == "lightroom" }
        if !lightroom.isEmpty, let onShowInLightroom {
            // Lightroom can show one while its catalog can be reached and still holds it.
            let shows = lightroom.contains { $0.sourceState != "offline" && $0.sourceState != "missing" }
            menu.addItem(AssetMenuItem("Show in Lightroom Classic", enabled: shows) {
                onShowInLightroom(.photo, lightroom.map(\.id))
            })
        }
        let reachable = lightroom.filter { $0.sourceState == nil || $0.sourceState == "available" }
        if !reachable.isEmpty, let onRefresh {
            menu.addItem(AssetMenuItem("Refresh from Lightroom Classic") { onRefresh(reachable.map(\.id)) })
        }
        let inPhotos = chosen.filter { $0.provider == "photos" }
        if !inPhotos.isEmpty, let onShowInPhotos {
            menu.addItem(AssetMenuItem("Show in Photos", enabled: inPhotos.contains { $0.sourceState != "missing" && $0.sourceState != "denied" }) { onShowInPhotos(inPhotos.map(\.id)) })
        }
        if offers("launch"), let onLaunchLightroom {
            menu.addItem(AssetMenuItem("Open Lightroom Classic") { onLaunchLightroom() })
        }
        if offers("allow"), let onAllowPhotos {
            menu.addItem(AssetMenuItem("Allow Access to Photos…") { onAllowPhotos() })
        }
        if missing && !offers("locate") && !offers("locate-folder"), let onRetry {
            menu.addItem(AssetMenuItem("Retry") { onRetry() })
        }
        if chosen.count == 1, offers("locate"), let onLocate {
            menu.addItem(AssetMenuItem("Locate…", enabled: !isReadOnly) { onLocate(first.kind, first.id) })
        }
        if offers("locate-folder"), let onLocateFolder {
            menu.addItem(AssetMenuItem("Locate Folder…", enabled: !isReadOnly) { onLocateFolder() })
        }
        // Remove from Book last, as the Electron asset menu ends with it: one undoable step that clears
        // the placements with it (C-12, C-13). The host asks again for what is placed.
        if let onRemove {
            let ofKind = chosen.filter { $0.kind == first.kind }
            let title = ofKind.count > 1 ? "Remove \(ofKind.count) Assets from Book" : "Remove from Book"
            menu.addItem(.separator())
            menu.addItem(AssetMenuItem(title, enabled: !isReadOnly) {
                onRemove(first.kind, ofKind.map(\.id))
            })
        }
        return menu
    }

    /// The menu for a right-click at a point of the tiles, from their upper left corner.
    private func contextMenu(at point: CGPoint) -> NSMenu? {
        guard let asset = tiles.asset(at: point) else { return nil }
        if !tiles.selection.contains(asset.id) { tiles.click(asset.id) }
        return contextMenu()
    }

    // MARK: - Quick Look

    private var previewAssets: [AssetStripModel.Asset] {
        tiles.selected.filter { $0.path != nil }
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
        guard previewAssets.contains(where: { $0.id == id }) else { return false }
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
        guard assets.indices.contains(index), let path = assets[index].path else { return nil }
        return AssetPreviewItem(url: URL(fileURLWithPath: path), title: assets[index].title)
    }

    // MARK: - File drop destination

    /// The files a drag carries that the book can take, or nil when it carries none: only a drag from another app lands here.
    private func droppedFiles(_ info: NSDraggingInfo) -> DroppedFiles? { drops.read(info) { DroppedFiles($0, accept: model.state.fileTypes ?? []) } }

    private func dropMode(optionHeld: Bool = NSEvent.modifierFlags.contains(.option)) -> String { DroppedFiles.mode(model.state, optionHeld: optionHeld) }

    /// The drop a drag delivered, as a test drives the same path without a dragging session.
    public func performFileDrop(_ files: [URL], optionHeld: Bool) {
        guard !files.isEmpty else { return }
        onImportFiles?(DroppedFiles(files, accept: model.state.fileTypes ?? []), dropMode(optionHeld: optionHeld))
    }

    /// The label the guide puts at the bottom of the window while files are dragged over it: which of copy or
    /// link the drop will do, and that Option changes it.
    private func showDropHint() {
        let link = dropMode() == "link"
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

// MARK: - Quick Look item

@MainActor
private final class AssetPreviewItem: NSObject, @MainActor QLPreviewItem {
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
