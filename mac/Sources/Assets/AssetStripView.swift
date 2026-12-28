import AppKit
import ImageFlowUI
import ObjectiveC
import QuickLookUI
import SwiftUI

// MARK: - Constants and small helpers

private let assetPhotoItemID = NSUserInterfaceItemIdentifier("AssetStripView.PhotoItem")
private let assetTextItemID = NSUserInterfaceItemIdentifier("AssetStripView.TextItem")
private let assetFileItemID = NSUserInterfaceItemIdentifier("AssetStripView.FileItem")

/// A pixel snapshot of a tile, used as the drag image when no decoded thumbnail exists.
private func assetSnapshot(of view: NSView) -> NSImage? {
    let bounds = view.bounds
    guard bounds.width > 1, bounds.height > 1,
          let representation = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
    view.cacheDisplay(in: bounds, to: representation)
    let image = NSImage(size: bounds.size)
    image.addRepresentation(representation)
    return image
}

/// The AppKit colour of a Lightroom label.
func assetLabelColor(_ label: AssetColorLabel) -> NSColor {
    switch label {
    case .red: .systemRed
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .blue: .systemBlue
    case .purple: .systemPurple
    }
}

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

/// A button action that runs a closure.
@MainActor
private final class AssetButtonRunner: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

@MainActor
extension NSButton {
    func onAction(_ handler: @escaping () -> Void) {
        let runner = AssetButtonRunner(handler)
        target = runner
        action = #selector(AssetButtonRunner.run)
        // The runner lives as long as the button does.
        objc_setAssociatedObject(self, &AssetButtonRunnerAssociation.key, runner, .OBJC_ASSOCIATION_RETAIN)
    }
}

enum AssetButtonRunnerAssociation {
    nonisolated(unsafe) static var key: UInt8 = 0
}

/// A non-selectable heading inside a menu.
@MainActor
private func assetMenuHeader(_ title: String) -> NSMenuItem {
    NSMenuItem.sectionHeader(title: title)
}

// MARK: - Asset strip

/// The native asset strip: a horizontal film strip of the book's photos and text clips, with a control bar
/// (tabs, search, Filter and View pull-downs, Import…), a context menu on tiles, spacebar
/// Quick Look, drags that bridge into the embedded editor, and a destination for files dropped from Finder or
/// Photos.app. It is the AppKit counterpart of the Electron Sources strip (src/Sources.tsx, PhotoFilter.tsx,
/// PhotoViewMenu.tsx, asset-menu.ts). What it lists is `AssetStripModel`'s: its tab, filters, search, View settings and sections.
///
/// The view owns the tiles and what is selected of them. `BookWindowController` pushes fresh snapshots through `apply` (which preserves
/// the selection, the scroll position and the on-screen tiles), tells of drags through
/// `onDragging`, acts on the context menu's book commands through `onPlace` and `onGoTo`,
/// and hands imports over through `onImport` (the panel) and `onImportFiles` (a drop) and the repair
/// callbacks (`onLocate`, `onLocateFolder`, `onRetry`, `onShowInLightroom`, `onLaunchLightroom`).
@MainActor
public final class AssetStripView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout,
    @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate, NSDraggingSource {
    /// A tile is being dragged, or not any more. The canvas takes the drag itself (CanvasDrops.swift).
    public var onDragging: ((Bool) -> Void)?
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
        if model.viewOptions.height != wanted { holdCentre() }
        model.setHeight(wanted, isOver: isOver)
        tellHeight()
    }

    /// A single row of small thumbnails filling the height, without the tab, filter and toolbar bar. Drag,
    /// selection and Quick Look keep working; the active tab, search and filters still apply.
    public var compact: Bool {
        get { model.isCompact }
        set {
            guard newValue != compact else { return }
            // While the tiles still lie as they did: the compact row has others, without groups.
            holdCentre()
            barView.isHidden = newValue
            barHeightConstraint.constant = newValue ? 0 : Metrics.barHeight
            scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: newValue ? 0 : Metrics.scrollerInset, right: 0)
            // Content insets move the scroller too; push it back down into the band kept free for it below the tiles.
            scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: newValue ? 0 : -Metrics.scrollerInset, right: 0)
            // The assets are the same, so what is in the middle stays there, although the list is another one.
            let kept = held
            isPlacing = true
            model.isCompact = newValue
            held = kept
            placeCentre()
            isPlacing = false
        }
    }

    private enum Metrics {
        /// The small controls of the header with as much room above as below them.
        static let barHeight: CGFloat = 36
        static let barInset: CGFloat = 12
        /// Room for the horizontal overlay scroller below the tiles, so it never covers them.
        static let scrollerInset: CGFloat = 13
        static let compactInset: CGFloat = 4
        /// The band above the tiles a grouped strip's headings draw in (C-10).
        static let headingBand: CGFloat = 18
        /// The narrowest a photo tile gets, as a fraction of its height.
        static let photoAspect: CGFloat = 0.8
        /// A text card is as wide at every height, as Electron's: a taller one shows more of the text.
        static let textWidth: CGFloat = 220
        static let fileWidth: CGFloat = 148
        /// The tiles begin where the header's first control does.
        static let sideInset: CGFloat = barInset
        static let tileSpacing: CGFloat = 10
        /// What separates one group's tiles from the next, as Electron's grouped strip gaps them.
        static let groupSpacing: CGFloat = 24
    }

    private struct PendingDrag {
        let kind: AssetKind
        let id: String
        /// What the pasteboard writer wrote: identifies this drag in the session.
        let token: String
    }

    public let model = AssetStripModel()
    private var sections: [AssetStripModel.Section] { model.sections }
    /// The height that the host was told last, of the strip that is not compact.
    private var toldHeight = AssetStripView.stripHeight

    private let backgroundView = NSBox()
    private let topBorder = NSBox()
    private let barView = NSView()
    public private(set) lazy var headerState = AssetHeaderState(model)
    public var isReadOnly: Bool { get { headerState.isReadOnly } set { headerState.isReadOnly = newValue } }
    private lazy var barHost = NSHostingView(rootView: AssetHeaderContentView(state: headerState))
    private lazy var emptyHost = NSHostingView(rootView: AssetEmptyStateView(model: model))
    private let scrollView = NSScrollView()
    private let collectionView = AssetCollectionView()
    /// The headings above a grouped strip's runs of photos (C-10), scrolling with the tiles.
    private let headingOverlay = AssetHeadingOverlay()
    /// What a file drag over the strip will do, as the guide's label at the window's bottom does: "Copy into
    /// the book" or "Link to the originals", changing while Option is held.
    private let dropHint = NSTextField(labelWithString: "")
    private let drops = DropReader<DroppedFiles>()
    private var barHeightConstraint: NSLayoutConstraint!
    /// The height the tile sizes were computed for; a change invalidates the layout.
    private var laidOutHeight: CGFloat = 0
    /// The strip's own size at its last layout, and the width of the tiles' view.
    private var laidOutSize: NSSize = .zero
    private var laidOutWidth: CGFloat = 0
    /// What stays in the middle while the strip changes its size or form. It is kept until the user scrolls or the list changes, not
    /// read anew with every step: a drag there and back ends where it began, also past an end of the list.
    private var held: Held?
    private enum Held {
        /// The whole list was in view, with nothing in its middle that the user could mean: it stays at its beginning, also when it grows past the strip.
        case start
        case centre(AssetStripCentre)
    }
    private var seenOffset: CGFloat = 0
    /// The strip scrolls itself.
    private var isPlacing = false
    /// The strip was scrolled, or its size changed by hand. Until then its list stays at the beginning, whatever size it gets as its book opens.
    private var isMoved = false

    private var pendingDrag: PendingDrag?
    private var activeDrag: PendingDrag?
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
        headerState.filter.sourceIcon = { source in
            let image = AssetSourceBadge.image(for: source)
            var rect = NSRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }

        // Its place is the bar's: with sizes of its own SwiftUI and Auto Layout change each other without end.
        barHost.sizingOptions = []
        barHost.translatesAutoresizingMaskIntoConstraints = false
        barView.addSubview(barHost)

        configureCollection()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyHost.sizingOptions = [.intrinsicContentSize]
        emptyHost.translatesAutoresizingMaskIntoConstraints = false
        emptyHost.isHidden = true
        addSubview(emptyHost)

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

            scrollView.topAnchor.constraint(equalTo: barView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyHost.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyHost.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyHost.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            emptyHost.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),

            dropHint.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Metrics.sideInset),
            dropHint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
        setAccessibilityLabel("Asset strip")
        // Files from Finder or Photos.app land here: the strip is the drop destination. Its own tiles drag out
        // with string tokens, which never match the file type, so an internal drag passes through untouched.
        registerForDraggedTypes(DroppedFiles.types)
        emptyHost.isHidden = model.emptyMessage.isEmpty
    }

    private func configureCollection() {
        let flowLayout = NSCollectionViewFlowLayout()
        flowLayout.scrollDirection = .horizontal
        flowLayout.minimumInteritemSpacing = Metrics.tileSpacing
        collectionView.collectionViewLayout = flowLayout
        collectionView.strip = self
        // The header and the tiles are one surface.
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsEmptySelection = true
        collectionView.allowsMultipleSelection = true
        collectionView.focusRingType = .none
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: true)
        collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
        collectionView.register(AssetPhotoItem.self, forItemWithIdentifier: assetPhotoItemID)
        collectionView.register(AssetTextItem.self, forItemWithIdentifier: assetTextItemID)
        collectionView.register(AssetFileItem.self, forItemWithIdentifier: assetFileItemID)
        collectionView.setAccessibilityLabel("Assets")
        collectionView.setAccessibilityHelp("Use arrow keys to select an asset. Space previews the selected assets. "
            + "Drag an asset onto a page to place it.")

        // The headings above a grouped strip's runs (C-10) draw over the tiles' top band and scroll with
        // them; a click on one selects its group's photos, as Electron's heading button does.
        headingOverlay.collection = collectionView
        headingOverlay.onSelectSection = { [weak self] section in self?.selectSection(section) }
        collectionView.addSubview(headingOverlay)
        headingOverlay.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headingOverlay.topAnchor.constraint(equalTo: collectionView.topAnchor),
            headingOverlay.leadingAnchor.constraint(equalTo: collectionView.leadingAnchor),
            headingOverlay.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
            headingOverlay.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor)
        ])

        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Metrics.scrollerInset, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -Metrics.scrollerInset, right: 0)
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = collectionView
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(tilesScrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    }

    @objc private func tilesScrolled() {
        let isElsewhere = abs(scrolledBy - seenOffset) > 0.5
        seenOffset = scrolledBy
        guard !isPlacing, isElsewhere else { return }
        isMoved = true
        releaseCentre()
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            pendingDrag = nil
            activeDrag = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private var isPassingScroll = false

    /// A scroll the tiles did not take (up and down, or over the header and the gaps) ends here: sideways it scrolls the tiles,
    /// anything else does nothing. It never goes on to what is behind the panel.
    public override func scrollWheel(with event: NSEvent) {
        guard !isPassingScroll, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.phase == .mayBegin,
              !scrollView.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        isPassingScroll = true
        defer { isPassingScroll = false }
        scrollView.scrollWheel(with: event)
    }

    /// How far the tiles are scrolled, for checks.
    public var scrolledBy: CGFloat { scrollView.contentView.bounds.minX }

    /// Tile sizes follow the strip's height: a resize re-flows the tiles in place, with what is in the middle staying there, and the
    /// grouped strip's headings draw where the tiles now sit.
    public override func layout() {
        headerState.barWidth = bounds.width
        let isPlacingAlready = isPlacing
        isPlacing = true
        // Before the tiles get their new place.
        if isMoved, held == nil, bounds.size != laidOutSize { held = whatToHold() }
        laidOutSize = bounds.size
        super.layout()
        let size = scrollView.bounds.size, isTall = abs(size.height - laidOutHeight) > 0.5
        if isTall {
            laidOutHeight = size.height
            collectionView.collectionViewLayout?.invalidateLayout()
            reconfigureVisibleItems()
        }
        if isTall || abs(size.width - laidOutWidth) > 0.5 {
            laidOutWidth = size.width
            placeCentre()
        }
        isPlacing = isPlacingAlready
        headingOverlay.needsDisplay = true
    }

    // MARK: - What stays in the middle

    /// The user changes the strip's size or form: what is in the middle now is to stay there.
    private func holdCentre() {
        guard !allIndexPaths.isEmpty else { return }
        isMoved = true
        if held == nil { held = whatToHold() }
    }

    /// The user scrolled, or the list is another one.
    private func releaseCentre() { held = nil }

    private func whatToHold() -> Held? {
        guard let content = collectionView.collectionViewLayout?.collectionViewContentSize.width else { return nil }
        return content <= scrollView.contentView.bounds.width + 0.5 ? .start : currentCentre().map(Held.centre)
    }

    private func currentCentre() -> AssetStripCentre? {
        let shown = scrollView.contentView.bounds
        let tiles = (collectionView.collectionViewLayout?.layoutAttributesForElements(in: NSRect(x: shown.minX, y: 0, width: shown.width, height: collectionView.bounds.height)) ?? [])
            .compactMap { tile in tile.indexPath.flatMap { asset(at: $0) }.map { (id: $0.id, span: tile.frame.minX...tile.frame.maxX) } }
        return AssetStripCentre(at: shown.midX, of: tiles)
    }

    /// Scrolls what is held back into the middle, once the tiles lie as they now do.
    private func placeCentre() {
        guard case .centre(let centre) = held, let path = indexPath(ofID: centre.id) else { return }
        let wasPlacing = isPlacing
        isPlacing = true
        defer { isPlacing = wasPlacing }
        collectionView.layoutSubtreeIfNeeded()
        guard let layout = collectionView.collectionViewLayout, let frame = layout.layoutAttributesForItem(at: path)?.frame else { return }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: centre.offset(tile: frame.minX...frame.maxX, viewport: clip.bounds.width, content: layout.collectionViewContentSize.width), y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The asset in the middle of what is shown, for checks.
    public var centreID: String? { currentCentre()?.id }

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

    /// Shows what the model lists now. When the list keeps its assets, the tiles are reconfigured in place —
    /// no reload, so nothing flashes and the scroll position is left alone; otherwise the list reloads with
    /// the previous selection (kept by ID) and the previous scroll offset restored.
    private func changed(_ change: AssetStripModel.Change, before: [AssetStripModel.Section]) {
        updateHeadings()
        switch change {
        case .looks: reconfigureVisibleItems()
        case .list: reloadPreservingScroll(restoring: selectedPaths.compactMap { Self.asset(at: $0, in: before)?.id })
        // IDs are per kind, so a tab change cannot carry a selection over.
        case .tab: reloadPreservingScroll(restoring: [])
        }
        emptyHost.isHidden = model.emptyMessage.isEmpty
        needsLayout = true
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
    public var selectedID: String? {
        selectedAssets().first?.id
    }

    public var selectedIDs: [String] {
        selectedAssets().map(\.id)
    }

    /// The shown assets' IDs in strip order, for checks.
    public var displayedIDs: [String] {
        sections.flatMap { $0.assets.map(\.id) }
    }

    /// The tiles' frames in strip coordinates, in list order, for the one-row and sizing checks (C-14).
    public var tileFrames: [NSRect] {
        layoutSubtreeIfNeeded()
        return collectionView.visibleItems().map { collectionView.convert($0.view.frame, to: self) }
            .sorted { $0.minX < $1.minX }
    }

    /// The control bar's frame in strip coordinates (zero while compact), for the bar check (C-5).
    public var barFrame: NSRect { barView.isHidden ? .zero : convert(barView.bounds, from: barView) }

    /// The badge strings of the visible tiles by asset ID ("3×", capture time), for checks (C-1, C-11).
    public var tileBadgeTexts: [String: [String]] {
        var texts: [String: [String]] = [:]
        for item in collectionView.visibleItems() {
            guard let id = item.view.identifier?.rawValue else { continue }
            texts[id] = Self.badgeTexts(in: item.view)
        }
        return texts
    }

    private static func badgeTexts(in view: NSView) -> [String] {
        var found: [String] = []
        if let badge = view as? AssetCountBadge, !badge.isHidden { found.append("count:" + badge.shownText) }
        if let chip = view as? AssetPhotoChip, !chip.isHidden { found.append(chip.name + ":" + chip.shownText) }
        if let source = view as? AssetSourceBadge, !source.isHidden { found.append("source") }
        for subview in view.subviews { found += badgeTexts(in: subview) }
        return found
    }

    /// What each visible photo tile shows of its picture ("loaded", "loading" or "failed"), by asset ID, for checks.
    public var tileThumbnailStates: [String: String] {
        var states: [String: String] = [:]
        func find(in view: NSView) -> AssetThumbnailView? {
            if let thumbnail = view as? AssetThumbnailView { return thumbnail }
            for subview in view.subviews { if let found = find(in: subview) { return found } }
            return nil
        }
        for item in collectionView.visibleItems() {
            guard let id = item.view.identifier?.rawValue, let thumbnail = find(in: item.view) else { continue }
            switch thumbnail.loadState {
            case .loaded: states[id] = thumbnail.image == nil ? "loading" : "loaded"
            case .loading: states[id] = "loading"
            case .failed: states[id] = "failed"
            }
        }
        return states
    }

    private func chose() {
        reloadQuickLookIfOpen()
        onChoose?()
    }
    public func shows(_ id: String) -> Bool { allIndexPaths.contains { asset(at: $0)?.id == id } }
    /// Selects the shown assets with these IDs. `chooses`: as clicks would.
    public func select(ids: [String], chooses: Bool = false) {
        let wanted = Set(ids)
        collectionView.selectionIndexPaths = Set(allIndexPaths.filter { asset(at: $0).map { wanted.contains($0.id) } ?? false })
        refreshSelectionVisuals()
        if let first = collectionView.selectionIndexPaths.min() {
            collectionView.scrollToItems(at: [first], scrollPosition: [.nearestVerticalEdge, .nearestHorizontalEdge])
        }
        if chooses { chose() }
    }

    /// Selects one section's assets, as a click on its heading does (C-10).
    public func selectSection(_ section: Int) {
        guard sections.indices.contains(section) else { return }
        let paths = sections[section].assets.indices.map { IndexPath(item: $0, section: section) }
        collectionView.selectionIndexPaths = Set(paths)
        refreshSelectionVisuals()
        chose()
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
            guard let first = collectionView.selectionIndexPaths.min(), let item = collectionView.item(at: first) else { return nil }
            return convert(item.view.bounds, from: item.view)
        }
    }

    // MARK: - State

    /// The headings the overlay draws: one per section that has a label, sticky over its tiles (C-10).
    private func updateHeadings() {
        let grouped = model.isGrouped
        headingOverlay.bandHeight = grouped ? Metrics.headingBand : 0
        headingOverlay.headings = grouped ? sections.enumerated().compactMap { index, section in
            guard let label = section.label else { return nil }
            return AssetHeadingOverlay.Heading(label: label, count: section.count ?? "", section: index)
        } : []
        headingOverlay.needsDisplay = true
    }

    private static func asset(at path: IndexPath, in sections: [AssetStripModel.Section]) -> AssetStripModel.Asset? { sections[safe: path.section]?.assets[safe: path.item] }
    private func asset(at path: IndexPath) -> AssetStripModel.Asset? { Self.asset(at: path, in: sections) }
    private var selectedPaths: [IndexPath] { collectionView.selectionIndexPaths.sorted() }

    private var allIndexPaths: [IndexPath] {
        sections.indices.flatMap { section in sections[section].assets.indices.map { IndexPath(item: $0, section: section) } }
    }

    private func indexPath(ofID id: String) -> IndexPath? { allIndexPaths.first { asset(at: $0)?.id == id } }
    private func selectedAssets() -> [AssetStripModel.Asset] { selectedPaths.compactMap(asset(at:)) }

    // MARK: - Tile geometry

    /// The tile height: always one row (C-14) — compact fills its row; otherwise what the panel's height leaves, with
    /// the grouped strip's heading band above the tiles.
    private var tileHeight: CGFloat {
        let band = model.isGrouped ? Metrics.headingBand : 0
        let available = max(36, scrollView.bounds.height
            - (compact ? 2 * Metrics.compactInset : Metrics.scrollerInset) - band)
        return available.rounded(.down)
    }

    /// What a photo tile shows besides its picture: the badges View settings and the book's own sources
    /// decide; the capture text is the photo's own, the time alone while grouped by day (C-11).
    private var tileDetail: AssetTileDetail {
        let options = model.viewOptions
        return AssetTileDetail(showSourceBadge: options.showSourceIndicators && model.hasMultipleSources,
                               showCaptureTime: options.showCaptureTime,
                               timeOnly: options.grouping == .day, isLarge: tileHeight > 150, hiddenMarks: options.hiddenMarks)
    }

    // MARK: - Reload and reconfigure

    private func reloadPreservingScroll(restoring previousSelection: [String]) {
        let clipView = scrollView.contentView
        let origin = clipView.bounds.origin
        let wasPlacing = isPlacing
        isPlacing = true
        defer { isPlacing = wasPlacing }
        releaseCentre()
        collectionView.reloadData()
        let wanted = Set(previousSelection)
        collectionView.selectionIndexPaths = Set(allIndexPaths.filter { asset(at: $0).map { wanted.contains($0.id) } ?? false })
        collectionView.layoutSubtreeIfNeeded()
        // Keep the same content under the viewport's left edge, clamped when the list shrank.
        let maxX = max(0, collectionView.frame.width - clipView.bounds.width)
        clipView.scroll(to: NSPoint(x: min(max(0, origin.x), maxX), y: 0))
        scrollView.reflectScrolledClipView(clipView)
        refreshSelectionVisuals()
        reloadQuickLookIfOpen()
    }

    /// Refreshes the visible tiles in place: same IDs means no reload, so nothing flashes and the scroll
    /// position is not touched.
    private func reconfigureVisibleItems() {
        for item in collectionView.visibleItems() {
            guard let indexPath = collectionView.indexPath(for: item) else { continue }
            configure(item: item, at: indexPath)
        }
    }

    private func refreshSelectionVisuals() {
        for item in collectionView.visibleItems() {
            guard let indexPath = collectionView.indexPath(for: item) else { continue }
            (item as? AssetTile)?.setCardSelected(collectionView.selectionIndexPaths.contains(indexPath))
        }
    }

    private func configure(item: NSCollectionViewItem, at indexPath: IndexPath) {
        guard let asset = asset(at: indexPath) else { return }
        let selected = collectionView.selectionIndexPaths.contains(indexPath)
        let index = flatIndex(of: indexPath)
        let detail = tileDetail
        switch (asset, item) {
        case (.photo(let photo), let photoItem as AssetPhotoItem):
            photoItem.configure(photo: photo, at: index, selected: selected, detail: detail)
        case (.text(let text), let textItem as AssetTextItem):
            textItem.configure(text: text, at: index, selected: selected, showSourceBadge: detail.showSourceBadge, onEdit: editHandler(for: text))
        case (.file(let file), let fileItem as AssetFileItem):
            fileItem.configure(file: file, at: index, selected: selected, showSourceBadge: detail.showSourceBadge)
        default:
            break
        }
    }

    /// The pencil's edit handler for one text (C-7).
    private func editHandler(for text: TextAsset) -> (() -> Void)? {
        guard canEdit(text) else { return nil }
        return { [weak self] in self?.onEditText?(text) }
    }
    private func canEdit(_ text: TextAsset) -> Bool { !isReadOnly && (text.originalPath != nil || text.provider == "linked") }

    /// An item's position in the whole list, for its accessibility identifier.
    private func flatIndex(of indexPath: IndexPath) -> Int {
        sections.prefix(indexPath.section).reduce(0) { $0 + $1.assets.count } + indexPath.item
    }

    // MARK: - Collection data source

    public func numberOfSections(in collectionView: NSCollectionView) -> Int {
        sections.count
    }

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections.indices.contains(section) ? sections[section].assets.count : 0
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        guard let asset = asset(at: indexPath) else {
            return NSCollectionViewItem()
        }
        let item: NSCollectionViewItem
        switch asset {
        case .photo:
            item = (collectionView.makeItem(withIdentifier: assetPhotoItemID, for: indexPath) as? AssetPhotoItem)
                ?? AssetPhotoItem()
        case .text:
            item = (collectionView.makeItem(withIdentifier: assetTextItemID, for: indexPath) as? AssetTextItem)
                ?? AssetTextItem()
        case .file:
            item = (collectionView.makeItem(withIdentifier: assetFileItemID, for: indexPath) as? AssetFileItem)
                ?? AssetFileItem()
        }
        configure(item: item, at: indexPath)
        return item
    }

    // MARK: - Collection delegate and flow layout

    public func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        for indexPath in indexPaths {
            (collectionView.item(at: indexPath) as? AssetTile)?.setCardSelected(true)
        }
        chose()
    }

    public func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        for indexPath in indexPaths {
            (collectionView.item(at: indexPath) as? AssetTile)?.setCardSelected(false)
        }
        chose()
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> NSSize {
        let height = tileHeight
        switch asset(at: indexPath) {
        case .file:
            return NSSize(width: Metrics.fileWidth, height: height)
        case .text, nil:
            return NSSize(width: Metrics.textWidth, height: height)
        case .photo(let photo)?:
            // A photo tile takes its picture's shape and fills it edge to edge (C-1), within sane bounds.
            let aspect = CGFloat(min(2.2, max(0.6, photo.aspectRatio ?? 1.4)))
            return NSSize(width: max(height * Metrics.photoAspect, (height * aspect).rounded()), height: height)
        }
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        let band = !compact && sections[safe: section]?.label != nil ? Metrics.headingBand : 0
        let vertical = compact ? Metrics.compactInset : 0
        // Grouped runs sit apart, as Electron's grouped strip gaps them; the edges keep the strip's inset.
        let leading = sections[safe: section]?.label == nil || section == 0 ? Metrics.sideInset : Metrics.groupSpacing
        let trailing = section == sections.count - 1 ? Metrics.sideInset : 8
        return NSEdgeInsets(top: band + vertical, left: leading, bottom: vertical, right: trailing)
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        Metrics.tileSpacing
    }

    public func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        Metrics.tileSpacing
    }

    /// The parts of the text and file cards in sight, by asset, in their card's coordinates; for checks.
    public var cardParts: [String: [(name: String, text: String, frame: NSRect)]] {
        layoutSubtreeIfNeeded()
        var cards: [String: [(name: String, text: String, frame: NSRect)]] = [:]
        for item in collectionView.visibleItems() {
            guard let id = item.view.identifier?.rawValue, let parts = (item as? AssetTextItem)?.parts ?? (item as? AssetFileItem)?.parts else { continue }
            item.view.layoutSubtreeIfNeeded()
            cards[id] = parts.map { ($0.name, $0.text, $0.view.frame) }
        }
        return cards
    }

    // MARK: - Keyboard

    fileprivate func handleKeyDown(_ event: NSEvent) -> Bool {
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
        case 123: moveSelection(.by(-1), extending: extends) // Left
        case 124: moveSelection(.by(1), extending: extends) // Right
        case 115: moveSelection(.first, extending: extends) // Home
        case 119: moveSelection(.last, extending: extends) // End
        default: return false
        }
        return true
    }

    /// The tile that ⇧ keeps while the selection grows and shrinks from it, and the one it reaches to.
    private var reach: (from: IndexPath, to: IndexPath)?

    private func moveSelection(_ move: AssetListing.Move, extending: Bool) {
        let paths = allIndexPaths, current = collectionView.selectionIndexPaths.sorted()
        // Whatever else was chosen since begins anew.
        let known = reach.flatMap { one in
            paths.firstIndex(of: one.from).flatMap { from in paths.firstIndex(of: one.to).map { (from: from, to: $0) } }
        }.flatMap { one in Set(paths[min(one.from, one.to)...max(one.from, one.to)]) == collectionView.selectionIndexPaths ? one : nil }
        guard let next = AssetListing.moved(move, extending: extending, in: paths.count, selected: current.compactMap { paths.firstIndex(of: $0) }, reach: known) else { return }
        let wanted = Set(paths[min(next.from, next.to)...max(next.from, next.to)])
        reach = (paths[next.from], paths[next.to])
        guard wanted != collectionView.selectionIndexPaths else { return }
        collectionView.selectionIndexPaths = wanted
        refreshSelectionVisuals()
        collectionView.scrollToItems(at: [paths[next.to]], scrollPosition: [.centeredHorizontally])
        chose()
    }

    // MARK: - Drag source

    public func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        // A tile of the selection takes all of it along, any other goes alone, as in the Finder.
        guard self.collectionView.drags(indexPath), let asset = asset(at: indexPath) else { return nil }
        let token = asset.kind.pasteboardText(asset.id)
        pendingDrag = PendingDrag(kind: asset.kind, id: asset.id, token: token)
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(token, forType: AssetKind.pasteboardType)
        return pasteboardItem
    }

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        beginDrag(session)
    }

    public func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        endDrag()
    }

    /// The collection view owns the session, so the delegate methods above are the live path; the
    /// `NSDraggingSource` methods below mirror them in case a session is ever begun with this view as its
    /// source. `pendingDrag` makes the shared handlers single-shot per session either way.
    public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    public func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems dragItems: [NSDraggingItem]) {
        beginDrag(session)
    }

    public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag()
    }

    private func beginDrag(_ session: NSDraggingSession) {
        guard let pending = pendingDrag,
              session.draggingPasteboard.pasteboardItems?.contains(where: { $0.string(forType: AssetKind.pasteboardType) == pending.token }) == true,
              model.asset(pending.kind, pending.id) != nil else {
            pendingDrag = nil
            return
        }
        pendingDrag = nil
        activeDrag = pending
        session.draggingFormation = .stack
        installDragImages(session)
        // Pressing the tile selected it, which a drag is not meant to.
        if let before = collectionView.selectionBeforeDrag, before != collectionView.selectionIndexPaths {
            collectionView.selectionIndexPaths = before
            refreshSelectionVisuals()
        }
        onDragging?(true)
    }

    private func endDrag() {
        guard activeDrag != nil else { return }
        activeDrag = nil
        onDragging?(false)
    }

    /// For checks: what is dragged when this tile is pressed and moved, with the selection as it is.
    public func dragWriters(_ kind: AssetKind, _ id: String) -> [NSPasteboardWriting] {
        for section in 0..<collectionView.numberOfSections {
            for item in 0..<collectionView.numberOfItems(inSection: section) {
                let path = IndexPath(item: item, section: section)
                guard let one = asset(at: path), one.kind == kind, one.id == id else { continue }
                collectionView.press(path)
                return (collectionView.selectionIndexPaths.union([path])).sorted().compactMap { collectionView(collectionView, pasteboardWriterForItemAt: $0) }
            }
        }
        return []
    }

    /// A clean drag image: the decoded thumbnail, aspect-fitted over the artwork box the user grabbed, or a
    /// snapshot of the whole tile for text clips and not-yet-decoded photos.
    private func installDragImages(_ session: NSDraggingSession) {
        session.enumerateDraggingItems(options: [], for: collectionView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            MainActor.assumeIsolated {
                guard let token = (item.item as? NSPasteboardItem)?.string(forType: AssetKind.pasteboardType),
                      let asset = self.allIndexPaths.lazy.compactMap({ self.asset(at: $0) }).first(where: { $0.kind.pasteboardText($0.id) == token }),
                      let (frame, contents) = self.dragImage(asset), frame.width > 1, frame.height > 1 else { return }
                item.setDraggingFrame(frame, contents: contents)
            }
        }
    }
    private func dragImage(_ asset: AssetStripModel.Asset) -> (NSRect, NSImage)? {
        let frame: NSRect
        let contents: NSImage
        switch asset {
        case .photo(let photo):
            let item = visibleItem(withID: photo.id) as? AssetPhotoItem
            let box = item.map { collectionView.convert($0.thumbnailView.bounds, from: $0.thumbnailView) } ?? .zero
            if let path = photo.thumbnailPath ?? photo.originalPath,
               let image = AssetThumbnailCache.shared.cachedImage(for: path) {
                frame = assetAspectFitRect(for: NSSize(width: image.width, height: image.height), in: box)
                contents = NSImage(cgImage: image, size: frame.size)
            } else if let item, let snapshot = assetSnapshot(of: item.view) {
                frame = collectionView.convert(item.view.bounds, from: item.view)
                contents = snapshot
            } else {
                return nil
            }
        case .text(let text):
            guard let item = visibleItem(withID: text.id), let snapshot = assetSnapshot(of: item.view) else { return nil }
            frame = collectionView.convert(item.view.bounds, from: item.view)
            contents = snapshot
        case .file(let file):
            guard let item = visibleItem(withID: file.id), let snapshot = assetSnapshot(of: item.view) else { return nil }
            frame = collectionView.convert(item.view.bounds, from: item.view)
            contents = snapshot
        }
        return (frame, contents)
    }

    private func visibleItem(withID id: String) -> NSCollectionViewItem? {
        collectionView.visibleItems().first { $0.view.identifier?.rawValue == id }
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
        let chosen = selectedAssets()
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

    /// The menu for a right-click at a point in the collection view.
    fileprivate func contextMenu(at point: NSPoint) -> NSMenu? {
        guard let indexPath = collectionView.indexPathForItem(at: point) else { return nil }
        if !collectionView.selectionIndexPaths.contains(indexPath) {
            collectionView.selectionIndexPaths = [indexPath]
            refreshSelectionVisuals()
            chose()
        }
        return contextMenu()
    }

    // MARK: - Quick Look

    private var previewAssets: [AssetStripModel.Asset] {
        selectedAssets().filter { $0.path != nil }
    }

    private func toggleQuickLook() {
        guard !previewAssets.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// A tile that is chosen was pressed, which the collection view tells of only when it was not chosen before.
    fileprivate func pressed(twice: Bool) {
        if twice { showQuickLook() } else { onChoose?() }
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
        window?.makeFirstResponder(collectionView)
        showQuickLook()
        return true
    }

    public var isQuickLookOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    private func reloadQuickLookIfOpen() {
        guard let panel = previewPanel, panel.isVisible else { return }
        panel.reloadData()
    }

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewPanel = panel
        panel.dataSource = self
        panel.delegate = self
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        previewPanel = nil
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

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Native collection view

@MainActor
private final class AssetCollectionView: NSCollectionView {
    weak var strip: AssetStripView?
    /// The tile a mouse-down landed on, and what was selected then.
    private var pressed: (tile: IndexPath, selection: Set<IndexPath>)?
    /// What the selection was, if a tile outside it was pressed.
    var selectionBeforeDrag: Set<IndexPath>? { pressed.flatMap { $0.selection.contains($0.tile) ? nil : $0.selection } }

    func press(_ tile: IndexPath?) { pressed = tile.map { ($0, selectionIndexPaths) } }
    /// Whether a drag of the tile that was pressed takes this one along.
    func drags(_ tile: IndexPath) -> Bool { pressed.map { $0.tile == tile || $0.selection.contains($0.tile) } ?? true }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        let tile = indexPathForItem(at: convert(event.locationInWindow, from: nil))
        press(tile)
        super.mouseDown(with: event)
        if let tile, selectionIndexPaths.contains(tile) { strip?.pressed(twice: event.clickCount == 2) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        strip?.contextMenu(at: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        if strip?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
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
