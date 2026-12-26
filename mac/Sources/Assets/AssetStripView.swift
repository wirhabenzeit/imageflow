import AppKit
import ImageFlowUI
import ObjectiveC
import QuickLookUI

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

/// A small filled circle, for colour label menu items.
private func assetSwatch(_ color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
        color.setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        return true
    }
}

/// A menu item that runs a closure: the strip's menus are rebuilt from state on every open, so their actions
/// capture what they change instead of routing through tags.
@MainActor
final class AssetMenuItem: NSMenuItem {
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

    @objc func fire() { handler() }
}

/// A button action that runs a closure: the strip's bar buttons are rebuilt from state, so their actions
/// capture what they change instead of routing through tags.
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

/// A non-selectable heading inside a menu: AppKit's section header where available.
@MainActor
private func assetMenuHeader(_ title: String) -> NSMenuItem {
    if #available(macOS 14, *) { return NSMenuItem.sectionHeader(title: title) }
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
}

// MARK: - Asset strip

/// The native asset strip: a horizontal film strip of the book's photos and text clips, with a control bar
/// (tabs, search, Filter and View pull-downs, Import…), a context menu on tiles, spacebar
/// Quick Look, drags that bridge into the embedded editor, and a destination for files dropped from Finder or
/// Photos.app. It is the AppKit counterpart of the Electron Sources strip (src/Sources.tsx, PhotoFilter.tsx,
/// PhotoViewMenu.tsx, asset-menu.ts); the list logic itself is in `AssetListing` and `AssetFilter`.
///
/// The view owns only its list. `BookWindowController` pushes fresh snapshots through `apply` (which preserves
/// the selection, the scroll position and the on-screen tiles), tells of drags through
/// `onDragging`, acts on the context menu's book commands through `onPlace` and `onGoTo`,
/// and hands imports over through `onImport` (the panel) and `onImportFiles` (a drop) and the repair
/// callbacks (`onLocate`, `onLocateFolder`, `onRetry`, `onShowInLightroom`, `onLaunchLightroom`).
@MainActor
final class AssetStripView: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate, NSCollectionViewDelegateFlowLayout,
    NSMenuDelegate, NSSearchFieldDelegate,
    @MainActor QLPreviewPanelDataSource, @MainActor QLPreviewPanelDelegate, NSDraggingSource {
    /// A tile is being dragged, or not any more. The canvas takes the drag itself (CanvasDrops.swift).
    var onDragging: ((Bool) -> Void)?
    /// Place on Current Spread, for the chosen assets of one kind; nil leaves the menu item out.
    var onPlace: ((AssetKind, [String]) -> Void)?
    /// Whether the live editor can take a placement now; the menu item is disabled otherwise.
    var canPlace: (() -> Bool)?
    /// Go to a sheet, by the sidebar's sheet index.
    var onGoTo: ((Int) -> Void)?
    /// Remove from Book, for the chosen assets of one kind: the host confirms what is placed and runs the
    /// undoable removal (C-12, C-13).
    var onRemove: ((AssetKind, [String]) -> Void)?
    /// Rename…, for one chosen text or file the book owns, with its current name: the host prompts and runs
    /// the change (C-13).
    var onRename: ((AssetKind, String, String) -> Void)?
    /// The pencil and Edit Text for a text with a file at the path: the host's editor, else the default app.
    var onEditText: ((String) -> Void)?
    /// New Text, the bar's button on the Texts tab: the host prompts for the name and creates the text (C-7).
    var onNewText: (() -> Void)?
    /// The strip wants another height (its edge was dragged, or another book has its own): the host updates its
    /// height constraint and gives the canvas the difference (C-14).
    var onPreferredHeightChanged: (() -> Void)?
    /// Import…, the bar's button: the host opens its panel (files and folders, copy into the book or link).
    var onImport: (() -> Void)?
    /// Files dropped on the strip from Finder or Photos, with the mode the drop means (`copy` or `link`): the
    /// Option key inverts the book's own policy for this drop, as the Electron strip's drop does.
    var onImportFiles: ((DroppedFiles, String) -> Void)?
    /// Locate…, the repair menu item of one chosen asset whose provider offers it.
    var onLocate: ((AssetKind, String) -> Void)?
    /// Locate Folder…, the repair menu item for any missing source the chosen folder may hold.
    var onLocateFolder: (() -> Void)?
    /// Retry, the repair menu item while no provider offers anything better.
    var onRetry: (() -> Void)?
    /// Show in Lightroom Classic, for chosen photos of a reachable catalog.
    var onShowInLightroom: ((AssetKind, [String]) -> Void)?
    /// Open Lightroom Classic, the repair menu item while its photos are offline.
    var onLaunchLightroom: (() -> Void)?
    /// Allow Access to Photos…, the repair menu item for photos of a library ImageFlow may not read (Apple Photos).
    var onAllowPhotos: (() -> Void)?

    /// The expanded strip's height until its edge is dragged: top border, control bar, tiles of 120 pt and the scroller inset below them.
    static let stripHeight: CGFloat = 1 + 36 + 13 + 120
    /// What the edge can be dragged to. At the least a text card still has its title, a line of the text and its word count; the
    /// largest is Electron's (`limits.bottom` of src/panels.tsx), and never more than half the canvas column (`BookWindowController`).
    static let minimumHeight: CGFloat = 126
    static let maximumHeight: CGFloat = 600
    /// The compact strip's height: top border and one row of small tiles, no control bar.
    static let compactHeight: CGFloat = 72

    /// The strip's height: compact is fixed; otherwise it is the one its edge was dragged to.
    var preferredHeight: CGFloat {
        compact ? Self.compactHeight : Self.bounded(viewOptions.height.map { CGFloat($0) } ?? Self.stripHeight)
    }
    private static func bounded(_ height: CGFloat) -> CGFloat { min(maximumHeight, max(minimumHeight, height.rounded())) }

    /// The edge is dragged: the tiles follow. `isOver` keeps the height for the book.
    func setPanelHeight(_ height: CGFloat, isOver: Bool) {
        let wanted = Double(Self.bounded(height)), changed = viewOptions.height != wanted
        viewOptions.height = wanted
        if isOver { saveViewOptions() }
        if changed { onPreferredHeightChanged?() }
    }

    /// Whether the tiles say what is wrong with their source. A window of the document service leaves that to the menus.
    var showsStates = false
    /// A single row of small thumbnails filling the height, without the tab, filter and toolbar bar. Drag,
    /// selection and Quick Look keep working; the active tab, search and filters still apply.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            applyCompact()
        }
    }

    private enum Metrics {
        /// The small controls of the header with as much room above as below them.
        static let barHeight: CGFloat = 36
        static let barInset: CGFloat = 12
        static let barSpacing: CGFloat = 8
        static let searchWidth: CGFloat = 140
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

    private enum DisplayedAsset {
        case photo(PhotoAsset)
        case text(TextAsset)
        case file(FileAsset)

        var kind: AssetKind {
            switch self {
            case .photo: .photo
            case .text: .text
            case .file: .file
            }
        }

        var id: String {
            switch self {
            case .photo(let photo): photo.id
            case .text(let text): text.id
            case .file(let file): file.id
            }
        }

        var title: String {
            switch self {
            case .photo(let photo): photo.title
            case .text(let text): text.title.isEmpty ? text.fileName : text.title
            case .file(let file): file.fileName
            }
        }

        var places: [AssetPlace] {
            switch self {
            case .photo(let photo): photo.places ?? []
            case .text(let text): text.places ?? []
            case .file(let file): file.places ?? []
            }
        }

        var path: String? {
            switch self {
            case .photo(let photo): photo.originalPath ?? photo.thumbnailPath
            case .text(let text): text.originalPath
            case .file(let file): file.originalPath
            }
        }

        /// Where the asset comes from (`package`, `linked`, `lightroom`, `photos`), as the strip filters by it.
        var provider: String? {
            switch self {
            case .photo(let photo): photo.provider
            case .text(let text): text.provider
            case .file(let file): file.provider
            }
        }

        /// The source's state as the Electron asset menu sees it (nil for an older payload).
        var sourceState: String? {
            switch self {
            case .photo(let photo): photo.sourceState
            case .text(let text): text.sourceState
            case .file(let file): file.sourceState
            }
        }

        /// The repairs the source's provider offers while it is unavailable (nil for an older payload).
        var repairs: [String]? {
            switch self {
            case .photo(let photo): photo.repairs
            case .text(let text): text.repairs
            case .file(let file): file.repairs
            }
        }

        /// How many times the book uses the asset, for the use-count badge (C-1); 0 when not placed.
        var uses: Int {
            let places = self.places
            return places.isEmpty && !usage.isEmpty ? 1 : places.count
        }

        private var usage: String {
            switch self {
            case .photo(let photo): photo.usage
            case .text(let text): text.usage
            case .file(let file): file.usage
            }
        }
    }

    /// One run of tiles: the whole list, or one capture day or time gap with its heading and count (C-10).
    private struct Section {
        let label: String?
        /// The heading's count, as Electron's reads: "3 photos", "2 of 5 photos", "1 unused".
        let count: String?
        let assets: [DisplayedAsset]
    }

    private struct PendingDrag {
        let kind: AssetKind
        let id: String
        /// What the pasteboard writer wrote: identifies this drag in the session.
        let token: String
    }

    private(set) var activeTab: AssetKind = .photo
    /// Photos, Texts and Files filter apart, as in the Electron strip: their sources and marks differ.
    private var filters: [AssetKind: AssetFilter] = [:]
    var activeFilter: AssetFilter { filters[activeTab] ?? .all }
    private(set) var searchText = ""
    private(set) var viewOptions = AssetViewOptions.standard
    /// The UserDefaults key of the book whose View settings are loaded.
    private var viewDefaultsKey: String?
    private var state = AssetState.empty
    private var sections: [Section] = []
    private var shownPhotoCount = 0
    private var shownTextCount = 0
    private var shownFileCount = 0

    private let backgroundView = NSBox()
    private let topBorder = NSBox()
    private let barView = NSView()
    private let segmentedControl = NSSegmentedControl()
    private let searchField = NSSearchField()
    /// The Filter control, which opens the popover (C-8) — no pull-down menu any more.
    private let filterButton = NSButton(title: "Filter", target: nil, action: nil)
    /// The chips of what the active filter narrows, each one removing itself when clicked (C-8).
    private let chipStack = NSStackView()
    private let viewButton = NSPopUpButton(frame: .zero, pullsDown: true)
    /// The bar's New Text button, shown on the Texts tab only (C-7).
    private let newTextButton = NSButton(title: "New Text", target: nil, action: nil)
    /// The bar's Import… button: the host opens its panel (the strip styles nothing about the choice itself).
    private let importButton = NSButton(title: "Import…", target: nil, action: nil)
    private let scrollView = NSScrollView()
    private let collectionView = AssetCollectionView()
    /// The headings above a grouped strip's runs of photos (C-10), scrolling with the tiles.
    private let headingOverlay = AssetHeadingOverlay()
    /// The Filter popover, rebuilt from state on each open (C-8).
    private let filterPopover = AssetFilterPopover()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyClearButton = NSButton(title: "Clear Filters", target: nil, action: nil)
    private let emptyStack = NSStackView()
    /// What a file drag over the strip will do, as the guide's label at the window's bottom does: "Copy into
    /// the book" or "Link to the originals", changing while Option is held.
    private let dropHint = NSTextField(labelWithString: "")
    private let drops = DropReader<DroppedFiles>()
    private var barHeightConstraint: NSLayoutConstraint!
    private var searchWidthConstraint: NSLayoutConstraint!
    private let leadingControls = NSStackView(), trailingControls = NSStackView()
    /// What the bar gave up for its width, and the width and content it was last fitted to.
    private var barFit = BarFit.full
    private var fittedBar = ""
    /// The height the tile sizes were computed for; a change invalidates the layout.
    private var laidOutHeight: CGFloat = 0
    /// The strip's own height at its last layout.
    private var laidOutBounds: CGFloat = 0

    private var pendingDrag: PendingDrag?
    private var activeDrag: PendingDrag?
    /// The Quick Look panel while this strip is its controller.
    private var previewPanel: QLPreviewPanel?

    // MARK: - Lifecycle

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureView()
    }

    required init?(coder: NSCoder) {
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

        segmentedControl.segmentCount = 2
        segmentedControl.segmentStyle = .automatic
        segmentedControl.trackingMode = .selectOne
        segmentedControl.controlSize = .small
        segmentedControl.target = self
        segmentedControl.action = #selector(segmentChanged)
        segmentedControl.setContentCompressionResistancePriority(.required, for: .horizontal)

        searchField.controlSize = .small
        searchField.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        searchField.placeholderString = "Search"
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.setAccessibilityLabel("Search assets")
        searchField.toolTip = "Search by title, file name, text, keywords or caption"

        // The Filter control opens the popover, and takes the accent colour while a filter is in effect.
        filterButton.bezelStyle = .rounded
        filterButton.controlSize = .small
        filterButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        filterButton.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: nil)
        filterButton.imagePosition = .imageLeading
        filterButton.target = self
        filterButton.action = #selector(filterPressed)
        filterButton.setAccessibilityLabel("Filter")
        filterPopover.onFilter = { [weak self] filter in self?.setFilter(filter) }

        chipStack.orientation = .horizontal
        chipStack.alignment = .centerY
        chipStack.spacing = 4
        chipStack.setHuggingPriority(.defaultHigh, for: .horizontal)
        chipStack.distribution = .fill
        chipStack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        chipStack.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        configurePullDown(viewButton, title: "View", symbol: "rectangle.grid.1x2",
                          tooltip: "Sort, group, source indicators and capture times")

        // New Text, the Texts tab's own button (C-7): the host prompts for the name and creates the text.
        newTextButton.bezelStyle = .rounded
        newTextButton.controlSize = .small
        newTextButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        newTextButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        newTextButton.imagePosition = .imageLeading
        newTextButton.target = self
        newTextButton.action = #selector(newTextPressed)
        newTextButton.toolTip = "New Text"
        newTextButton.setAccessibilityLabel("New Text")
        newTextButton.isHidden = true

        importButton.bezelStyle = .rounded
        importButton.controlSize = .small
        importButton.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        importButton.setButtonType(.momentaryPushIn)
        importButton.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        importButton.imagePosition = .noImage
        importButton.target = self
        importButton.action = #selector(importPressed)
        importButton.toolTip = "Import photos, Markdown texts and other files into this book"
        importButton.setAccessibilityLabel("Import")

        // As Electron's bar: the tabs at the left (and the search, which only its Files tab has), what opens or adds something at the
        // right, and the filter's chips in the space between.
        for (stack, views) in [(leadingControls, [segmentedControl, searchField, chipStack]),
                               (trailingControls, [filterButton, viewButton, newTextButton, importButton])] {
            stack.setViews(views, in: .leading)
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = Metrics.barSpacing
            stack.translatesAutoresizingMaskIntoConstraints = false
            barView.addSubview(stack)
        }

        configureCollection()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyClearButton.controlSize = .small
        emptyClearButton.bezelStyle = .push
        emptyClearButton.target = self
        emptyClearButton.action = #selector(clearEmptyState)
        emptyStack.orientation = .vertical
        emptyStack.spacing = 6
        emptyStack.addArrangedSubview(emptyLabel)
        emptyStack.addArrangedSubview(emptyClearButton)
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        emptyStack.isHidden = true
        addSubview(emptyStack)

        dropHint.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        dropHint.textColor = .labelColor
        dropHint.isHidden = true
        dropHint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dropHint)

        searchWidthConstraint = searchField.widthAnchor.constraint(equalToConstant: Metrics.searchWidth)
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

            leadingControls.leadingAnchor.constraint(equalTo: barView.leadingAnchor, constant: Metrics.barInset),
            leadingControls.centerYAnchor.constraint(equalTo: barView.centerYAnchor),
            trailingControls.trailingAnchor.constraint(equalTo: barView.trailingAnchor, constant: -Metrics.barInset),
            trailingControls.centerYAnchor.constraint(equalTo: barView.centerYAnchor),
            searchWidthConstraint,

            scrollView.topAnchor.constraint(equalTo: barView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyStack.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),

            dropHint.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Metrics.sideInset),
            dropHint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
        setAccessibilityLabel("Asset strip")
        // Files from Finder or Photos.app land here: the strip is the drop destination. Its own tiles drag out
        // with string tokens, which never match the file type, so an internal drag passes through untouched.
        registerForDraggedTypes(DroppedFiles.types)
        refreshChrome()
        updateEmptyState()
    }

    private func configurePullDown(_ button: NSPopUpButton, title: String, symbol: String, tooltip: String) {
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        button.toolTip = tooltip
        button.setAccessibilityLabel(title)
        button.menu?.delegate = self
        let titleItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        titleItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.menu?.addItem(titleItem)
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .arrowAtBottom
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
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            pendingDrag = nil
            activeDrag = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private var isPassingScroll = false

    /// A scroll the tiles did not take (up and down, or over the header and the gaps) ends here: sideways it scrolls the tiles,
    /// anything else does nothing. It never goes on to what is behind the panel.
    override func scrollWheel(with event: NSEvent) {
        guard !isPassingScroll, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) || event.phase == .mayBegin,
              !scrollView.frame.contains(convert(event.locationInWindow, from: nil)) else { return }
        isPassingScroll = true
        defer { isPassingScroll = false }
        scrollView.scrollWheel(with: event)
    }

    /// How far the tiles are scrolled, for checks.
    var scrolledBy: CGFloat { scrollView.contentView.bounds.minX }

    /// Tile sizes follow the strip's height: a resize re-flows the tiles in place, with the tile at the left edge
    /// staying there, and the grouped strip's headings draw where the tiles now sit.
    override func layout() {
        fitBar()
        let anchor = leftmostTile()
        super.layout()
        let height = scrollView.bounds.height
        if abs(height - laidOutHeight) > 0.5 {
            laidOutHeight = height
            collectionView.collectionViewLayout?.invalidateLayout()
            reconfigureVisibleItems()
            if let anchor { hold(anchor) }
        }
        headingOverlay.needsDisplay = true
    }

    /// The tile at the left edge of what is scrolled to, and how much of it is past the edge; nil at the very start.
    private func leftmostTile() -> (path: IndexPath, past: CGFloat)? {
        let left = scrollView.contentView.bounds.minX
        guard left > 0.5, abs(bounds.height - laidOutBounds) > 0.5 else { laidOutBounds = bounds.height; return nil }
        laidOutBounds = bounds.height
        let shown = collectionView.visibleItems().compactMap { item in collectionView.indexPath(for: item).map { ($0, item.view.frame) } }
        guard let first = shown.filter({ $0.1.maxX > left && $0.1.width > 0 }).min(by: { ($0.1.minX, $0.1.minY) < ($1.1.minX, $1.1.minY) }) else { return nil }
        return (first.0, (left - first.1.minX) / first.1.width)
    }
    private func hold(_ anchor: (path: IndexPath, past: CGFloat)) {
        collectionView.layoutSubtreeIfNeeded()
        guard asset(at: anchor.path) != nil, let frame = collectionView.layoutAttributesForItem(at: anchor.path)?.frame else { return }
        let clip = scrollView.contentView, most = max(0, collectionView.frame.width - clip.bounds.width)
        clip.scroll(to: NSPoint(x: min(most, max(0, frame.minX + anchor.past * frame.width)), y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - The bar in a narrow window

    /// What the bar gives up as it narrows, one after the other: nothing is ever cut off or shortened to dots. A button without its
    /// title keeps its symbol and its tooltip.
    private enum BarFit: Int, CaseIterable {
        case full, smallSearch, symbols, withoutChips, withoutCounts, tight
    }

    private func fitBar() {
        guard !compact, bounds.width > 0 else { return }
        let content = "\(bounds.width)|\(activeTab)|\(tabLabels(counts: true))|\(chipTitles)|\(!searchText.isEmpty)"
        guard content != fittedBar else { return }
        fittedBar = content
        for fit in BarFit.allCases {
            show(fit)
            let needed = 2 * Metrics.barInset + leadingControls.fittingSize.width + leadingControls.spacing + trailingControls.fittingSize.width
            if needed <= bounds.width { break }
        }
    }

    private func show(_ fit: BarFit) {
        barFit = fit
        func past(_ step: BarFit) -> Bool { fit.rawValue >= step.rawValue }
        for button in [filterButton, newTextButton, importButton] { button.imagePosition = past(.symbols) ? .imageOnly : button === importButton ? .noImage : .imageLeading }
        (viewButton.cell as? NSPopUpButtonCell)?.imagePosition = past(.symbols) ? .imageOnly : .imageLeading
        viewButton.imagePosition = past(.symbols) ? .imageOnly : .imageLeading
        chipStack.isHidden = past(.withoutChips) || chipStack.arrangedSubviews.isEmpty
        for (index, label) in tabLabels(counts: !past(.withoutCounts)).enumerated() where index < segmentedControl.segmentCount {
            segmentedControl.setLabel(label, forSegment: index)
        }
        // Room for the glass and what is typed, or in the end for little more than the glass.
        searchWidthConstraint.constant = past(.tight) ? 34 : past(.smallSearch) ? 80 : Metrics.searchWidth
        searchField.placeholderString = past(.tight) ? "" : "Search"
        for stack in [leadingControls, trailingControls] { stack.spacing = past(.withoutCounts) ? 4 : Metrics.barSpacing }
    }

    /// The tabs' labels: plain totals, or shown/total while a search or filter narrows the list (C-6).
    private func tabLabels(counts: Bool) -> [String] {
        func label(_ name: String, _ kind: AssetKind, _ shown: Int, _ total: Int) -> String {
            guard counts else { return name }
            return (filters[kind] ?? .all).isActive || !searchText.isEmpty ? "\(name) \(shown)/\(total)" : "\(name) \(total)"
        }
        return [label("Photos", .photo, shownPhotoCount, state.photos.count), label("Texts", .text, shownTextCount, state.texts.count)]
            + (state.offersFiles ? [label("Files", .file, shownFileCount, state.fileList.count)] : [])
    }

    /// One control of the bar as it stands, for checks.
    struct BarControl {
        let name: String
        /// What it says; empty for one that shows its symbol alone.
        let title: String
        let toolTip: String?
        /// In the strip's coordinates.
        let frame: NSRect
        /// Narrower than what it says.
        let isCut: Bool
    }
    var barControls: [BarControl] {
        layoutSubtreeIfNeeded()
        let named: [(String, NSControl, String)] = [("Tabs", segmentedControl, tabTitles.joined(separator: " ")), ("Search", searchField, searchField.placeholderString ?? ""),
            ("Filter", filterButton, filterButton.title), ("View", viewButton, viewButton.title), ("New Text", newTextButton, newTextButton.title), ("Import", importButton, importButton.title)]
            + chipStack.arrangedSubviews.compactMap { $0 as? NSButton }.map { ("Chip", $0, $0.title) }
        return named.filter { !$0.1.isHiddenOrHasHiddenAncestor }.map { name, control, title in
            BarControl(name: name, title: (control as? NSButton)?.imagePosition == .imageOnly ? "" : title, toolTip: control.toolTip, frame: convert(control.bounds, from: control),
                       isCut: control !== searchField && control.bounds.width < control.intrinsicContentSize.width - 1)
        }
    }

    // MARK: - Public API

    /// Installs a fresh snapshot. When the visible list keeps its IDs, the tiles are reconfigured in place —
    /// no reload, so nothing flashes and the scroll position is left alone; otherwise the list reloads with
    /// the previous selection (kept by ID) and the previous scroll offset restored.
    func apply(_ state: AssetState) {
        let previousIDs = displayedSectionIDs
        let previousSelection = selectedIDs
        self.state = state
        loadViewOptions(for: state.book)
        recomputeDisplayed()
        refreshChrome()
        if displayedSectionIDs == previousIDs {
            reconfigureVisibleItems()
        } else {
            reloadPreservingScroll(restoring: previousSelection)
        }
        updateEmptyState()
    }

    func setTab(_ kind: AssetKind) {
        guard kind != activeTab else {
            syncSegmented()
            return
        }
        activeTab = kind
        // IDs are per-kind, so a tab change cannot carry a selection over.
        relist(restoring: [])
    }

    func setFilter(_ filter: AssetFilter) {
        guard filter != activeFilter else { return }
        filters[activeTab] = filter
        // The popover's controls follow a chip removed while the popover is open.
        if filterPopover.isShown { filterPopover.refresh(filter) }
        relist(restoring: selectedIDs)
    }

    func setSearch(_ text: String) {
        if searchField.stringValue != text { searchField.stringValue = text }
        guard text != searchText else { return }
        searchText = text
        relist(restoring: selectedIDs)
    }

    func setViewOptions(_ options: AssetViewOptions) {
        guard options != viewOptions else { return }
        let reorders = options.photoSort != viewOptions.photoSort || options.textSort != viewOptions.textSort
            || options.grouping != viewOptions.grouping || options.gapMinutes != viewOptions.gapMinutes
        let before = preferredHeight
        viewOptions = options
        saveViewOptions()
        if reorders {
            relist(restoring: selectedIDs)
        } else {
            collectionView.collectionViewLayout?.invalidateLayout()
            reconfigureVisibleItems()
        }
        if preferredHeight != before { onPreferredHeightChanged?() }
    }

    var visibleCount: Int {
        switch activeTab {
        case .photo: shownPhotoCount
        case .text: shownTextCount
        case .file: shownFileCount
        }
    }

    /// The selected asset shown first in the strip.
    var selectedID: String? {
        selectedAssets().first?.id
    }

    var selectedIDs: [String] {
        selectedAssets().map(\.id)
    }

    /// The shown assets' IDs in strip order, for checks.
    var displayedIDs: [String] {
        sections.flatMap { $0.assets.map(\.id) }
    }

    /// The tabs' labels with their counts ("Photos 9"), for checks; "Files" appears only where the book offers it (C-3).
    var tabTitles: [String] {
        (0..<segmentedControl.segmentCount).map { segmentedControl.label(forSegment: $0) ?? "" }
    }

    /// The bar's filter chips by title, for checks (C-8).
    var chipTitles: [String] {
        chipStack.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
    }

    /// Runs the chip with that label, as a click on it would.
    @discardableResult
    func removeChip(labeled label: String) -> Bool {
        guard let button = chipStack.arrangedSubviews.compactMap({ $0 as? NSButton }).first(where: { $0.title.hasPrefix(label) }) else { return false }
        button.performClick(nil)
        return true
    }

    /// The tiles' frames in strip coordinates, in list order, for the one-row and sizing checks (C-14).
    var tileFrames: [NSRect] {
        layoutSubtreeIfNeeded()
        return collectionView.visibleItems().map { collectionView.convert($0.view.frame, to: self) }
            .sorted { $0.minX < $1.minX }
    }

    /// The control bar's frame in strip coordinates (zero while compact), for the bar check (C-5).
    var barFrame: NSRect { barView.isHidden ? .zero : convert(barView.bounds, from: barView) }

    /// The search field's width, for the narrower and shrinkable bar (C-5).
    var searchWidth: CGFloat { searchField.frame.width }

    /// Whether the bar carries a close button: it must not any more (C-5).
    var barButtonTitles: [String] {
        barView.subviews.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
    }

    /// The badge strings of the visible tiles by asset ID ("3×", capture time), for checks (C-1, C-11).
    var tileBadgeTexts: [String: [String]] {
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
    var tileThumbnailStates: [String: String] {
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

    /// The day headers shown, for checks.
    var sectionLabels: [String] {
        sections.compactMap(\.label)
    }

    /// Selects the shown assets with these IDs, as clicks would.
    func select(ids: [String]) {
        let wanted = Set(ids)
        collectionView.selectionIndexPaths = Set(allIndexPaths.filter { asset(at: $0).map { wanted.contains($0.id) } ?? false })
        refreshSelectionVisuals()
        if let first = collectionView.selectionIndexPaths.min() {
            collectionView.scrollToItems(at: [first], scrollPosition: [.nearestVerticalEdge, .nearestHorizontalEdge])
        }
    }

    /// Selects one section's assets, as a click on its heading does (C-10).
    func selectSection(_ section: Int) {
        guard sections.indices.contains(section) else { return }
        let paths = sections[section].assets.indices.map { IndexPath(item: $0, section: section) }
        collectionView.selectionIndexPaths = Set(paths)
        refreshSelectionVisuals()
        reloadQuickLookIfOpen()
    }

    /// Where a menu opens, in the strip's coordinates: the Filter or View button, or the first selected
    /// tile; for checks that photograph the menus.
    func menuAnchor(_ which: String) -> NSRect? {
        switch which {
        case "filter": return convert(filterButton.bounds, from: filterButton)
        case "view": return convert(viewButton.bounds, from: viewButton)
        default:
            guard let first = collectionView.selectionIndexPaths.min(), let item = collectionView.item(at: first) else { return nil }
            return convert(item.view.bounds, from: item.view)
        }
    }

    // MARK: - State

    private var displayedSectionIDs: [[String]] {
        sections.map { $0.assets.map(\.id) }
    }

    private func relist(restoring selection: [String]) {
        recomputeDisplayed()
        syncSegmented()
        refreshChrome()
        reloadPreservingScroll(restoring: selection)
        updateEmptyState()
    }

    private func recomputeDisplayed() {
        let photoFilter = filters[.photo] ?? .all
        let textFilter = filters[.text] ?? .all
        let fileFilter = filters[.file] ?? .all
        let photos = AssetListing.photos(state, filter: photoFilter, search: searchText, view: viewOptions)
        let texts = AssetListing.texts(state, filter: textFilter, search: searchText, view: viewOptions)
        let files = AssetListing.files(state, filter: fileFilter, search: searchText)
        shownPhotoCount = photos.count
        shownTextCount = texts.count
        shownFileCount = files.count
        // The last file removed while its tab was open takes the tab with it, as the Electron strip's does.
        if activeTab == .file && !state.offersFiles { activeTab = .photo }
        switch activeTab {
        case .photo where viewOptions.grouping != .none && !compact:
            // The runs come from every photo in strip order, so a hidden photo still holds its day and the
            // count; each run keeps what the filter and search show (photo-view.ts `photoGroups`).
            let all = AssetListing.sorted(state.photos, by: viewOptions.photoSort)
            let groups = AssetListing.groups(all: all, shown: photos, view: viewOptions)
            let onlyUnused = photoFilter.placement == .unused && photoFilter.chips(for: .photo).count == 1
            sections = groups.map { group in
                let count = Self.groupCount(shown: group.photos.count, total: group.total, onlyUnused: onlyUnused)
                return Section(label: group.label, count: count, assets: group.photos.map { .photo($0) })
            }
        case .photo:
            sections = [Section(label: nil, count: nil, assets: photos.map { .photo($0) })]
        case .text:
            sections = [Section(label: nil, count: nil, assets: texts.map { .text($0) })]
        case .file:
            sections = [Section(label: nil, count: nil, assets: files.map { .file($0) })]
        }
        updateHeadings()
    }

    /// "3 photos", or "2 of 5 photos" while a filter narrows the day, and "1 unused" while that is all the
    /// filter asks — the count Sources.tsx's heading reads.
    private static func groupCount(shown: Int, total: Int, onlyUnused: Bool) -> String {
        let base = shown == total ? "\(total)" : "\(shown) of \(total)"
        let noun = shown == 1 && total == 1 ? "photo" : "photos"
        return base + (onlyUnused ? " unused " : " ") + noun
    }

    /// The headings the overlay draws: one per section that has a label, sticky over its tiles (C-10).
    private func updateHeadings() {
        let grouped = !compact && activeTab == .photo && viewOptions.grouping != .none
        headingOverlay.bandHeight = grouped ? Metrics.headingBand : 0
        headingOverlay.headings = grouped ? sections.enumerated().compactMap { index, section in
            guard let label = section.label else { return nil }
            return AssetHeadingOverlay.Heading(label: label, count: section.count ?? "", section: index)
        } : []
        headingOverlay.needsDisplay = true
    }

    private func asset(at indexPath: IndexPath) -> DisplayedAsset? {
        guard sections.indices.contains(indexPath.section),
              sections[indexPath.section].assets.indices.contains(indexPath.item) else { return nil }
        return sections[indexPath.section].assets[indexPath.item]
    }

    private var allIndexPaths: [IndexPath] {
        sections.indices.flatMap { section in sections[section].assets.indices.map { IndexPath(item: $0, section: section) } }
    }

    private func indexPath(ofID id: String) -> IndexPath? {
        allIndexPaths.first { asset(at: $0)?.id == id }
    }

    private func selectedAssets() -> [DisplayedAsset] {
        collectionView.selectionIndexPaths.sorted().compactMap(asset(at:))
    }

    private func assetWithID(_ kind: AssetKind, _ id: String) -> DisplayedAsset? {
        switch kind {
        case .photo:
            state.photos.first { $0.id == id }.map { .photo($0) }
        case .text:
            state.texts.first { $0.id == id }.map { .text($0) }
        case .file:
            state.fileList.first { $0.id == id }.map { .file($0) }
        }
    }

    // MARK: - View settings

    private func loadViewOptions(for book: String?) {
        let key = book.map { "AssetStrip.view." + $0 }
        guard key != viewDefaultsKey else { return }
        viewDefaultsKey = key
        guard let key, let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode(AssetViewOptions.self, from: data) else { return }
        let before = preferredHeight
        viewOptions = stored
        collectionView.collectionViewLayout?.invalidateLayout()
        if preferredHeight != before { onPreferredHeightChanged?() }
    }

    private func saveViewOptions() {
        guard let key = viewDefaultsKey, let data = try? JSONEncoder().encode(viewOptions) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    // MARK: - Chrome

    private var narrowing: Bool { activeFilter.isActive || !searchText.isEmpty }

    /// The distinct providers of the tab's assets, in the Source pills' order.
    private var activeSources: [String] {
        let providers: [String?]
        switch activeTab {
        case .photo: providers = state.photos.map(\.provider)
        case .text: providers = state.texts.map(\.provider)
        case .file: providers = state.fileList.map(\.provider)
        }
        return AssetFilter.orderedSources(providers + activeFilter.sources.map { Optional($0) })
    }

    /// Whether the book's own assets come from more than one source: only then do the tiles carry a badge
    /// for where each comes from (C-2).
    private var multipleSources: Bool { activeSources.count > 1 }

    /// The bar's visible buttons, in order, for checks.
    var barButtons: [String] {
        var titles = ["Photos", "Texts"]
        if state.offersFiles { titles.append("Files") }
        titles.append("Filter")
        if activeTab != .file { titles.append("View") }
        if activeTab == .text { titles.append("New Text") }
        titles.append("Import…")
        return titles
    }

    private func refreshChrome() {
        let wantedSegments = state.offersFiles ? 3 : 2
        if segmentedControl.segmentCount != wantedSegments { segmentedControl.segmentCount = wantedSegments }
        for (index, label) in tabLabels(counts: barFit.rawValue < BarFit.withoutCounts.rawValue).enumerated() { segmentedControl.setLabel(label, forSegment: index) }
        newTextButton.isHidden = activeTab != .text
        // Files have one order, by name, and nothing else to choose. Electron's Files tab has no View menu either.
        viewButton.isHidden = activeTab == .file
        needsLayout = true

        // The Filter button fills and takes the accent colour while a filter is in effect, with its summary
        // as the tooltip; the chips of what is in effect sit in the bar beside it (C-8).
        let active = activeFilter.isActive
        let symbol = active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        filterButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        filterButton.contentTintColor = active ? .controlAccentColor : nil
        let summary = activeFilter.summary(for: activeTab)
        filterButton.toolTip = active ? "Filtered: " + summary : "Filter by placement, source, rating, flag and color label"
        filterButton.setAccessibilityValue(active ? summary : "None")
        rebuildChips()
        syncSegmented()
    }

    /// The chips of what the active filter narrows, each one removing its own part when clicked (C-8).
    private func rebuildChips() {
        for view in chipStack.arrangedSubviews { chipStack.removeArrangedSubview(view); view.removeFromSuperview() }
        for chip in activeFilter.chips(for: activeTab) {
            let button = NSButton(title: chip.label + "  ×", target: nil, action: nil)
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            button.bezelStyle = .inline
            button.lineBreakMode = .byTruncatingTail
            button.cell?.truncatesLastVisibleLine = true
            button.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            button.toolTip = chip.title
            button.setAccessibilityLabel("Remove filter: " + chip.title)
            button.onAction { [weak self] in
                guard let self else { return }
                self.filters[self.activeTab] = chip.remove
                if self.filterPopover.isShown { self.filterPopover.refresh(chip.remove) }
                self.relist(restoring: self.selectedIDs)
            }
            button.sizeToFit()
            button.widthAnchor.constraint(equalToConstant: ceil(button.frame.width) + 6).isActive = true
            chipStack.addArrangedSubview(button)
        }
        chipStack.isHidden = barFit.rawValue >= BarFit.withoutChips.rawValue || chipStack.arrangedSubviews.isEmpty
    }

    private func syncSegmented() {
        segmentedControl.setSelected(activeTab == .photo, forSegment: 0)
        segmentedControl.setSelected(activeTab == .text, forSegment: 1)
        if segmentedControl.segmentCount > 2 { segmentedControl.setSelected(activeTab == .file, forSegment: 2) }
    }

    private func updateEmptyState() {
        let text: String
        let noun = activeTab.nounPlural
        var clear = false
        if visibleCount == 0 {
            if state.photos.isEmpty && state.texts.isEmpty && state.fileList.isEmpty {
                text = "This book has no assets yet"
            } else if narrowing {
                if activeFilter.isActive {
                    text = "No \(noun) match the filters"
                } else {
                    text = "No \(noun) match “\(searchText)”"
                }
                clear = true
            } else {
                switch activeTab {
                case .photo: text = "No photos"
                case .text: text = "No text clips"
                case .file: text = "No files"
                }
            }
        } else {
            text = ""
        }
        emptyLabel.stringValue = text
        emptyClearButton.title = activeFilter.isActive ? "Clear Filters" : "Clear Search"
        emptyClearButton.isHidden = !clear || compact
        emptyStack.isHidden = text.isEmpty
    }

    private func applyCompact() {
        barView.isHidden = compact
        barHeightConstraint.constant = compact ? 0 : Metrics.barHeight
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: compact ? 0 : Metrics.scrollerInset, right: 0)
        // Content insets move the scroller too; push it back down into the band kept free for it below the tiles.
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: compact ? 0 : -Metrics.scrollerInset, right: 0)
        // The grouped strip's headings stay out of the compact row.
        relist(restoring: selectedIDs)
    }

    // MARK: - Tile geometry

    /// The tile height: always one row (C-14) — compact fills its row; otherwise what the panel's height leaves, with
    /// the grouped strip's heading band above the tiles.
    private var tileHeight: CGFloat {
        let band = !compact && activeTab == .photo && viewOptions.grouping != .none ? Metrics.headingBand : 0
        let available = max(36, scrollView.bounds.height
            - (compact ? 2 * Metrics.compactInset : Metrics.scrollerInset) - band)
        return available.rounded(.down)
    }

    /// What a photo tile shows besides its picture: the badges View settings and the book's own sources
    /// decide; the capture text is the photo's own, the time alone while grouped by day (C-11).
    private var tileDetail: AssetTileDetail {
        AssetTileDetail(showSourceBadge: viewOptions.showSourceIndicators && multipleSources,
                        showCaptureTime: viewOptions.showCaptureTime,
                        timeOnly: viewOptions.grouping == .day, showState: showsStates, isLarge: tileHeight > 150)
    }

    // MARK: - Reload and reconfigure

    private func reloadPreservingScroll(restoring previousSelection: [String]) {
        let clipView = scrollView.contentView
        let origin = clipView.bounds.origin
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
            textItem.configure(text: text, at: index, selected: selected, showSourceBadge: detail.showSourceBadge, showState: showsStates, onEdit: editHandler(for: text))
        case (.file(let file), let fileItem as AssetFileItem):
            fileItem.configure(file: file, at: index, selected: selected, showSourceBadge: detail.showSourceBadge, showState: showsStates)
        default:
            break
        }
    }

    /// The pencil's edit handler for one text (C-7): the default app opens the file, as no in-app editor
    /// exists in the native shell yet.
    private func editHandler(for text: TextAsset) -> (() -> Void)? {
        guard let path = text.originalPath else { return nil }
        return { [weak self] in self?.editText(path: path) }
    }

    private func editText(path: String) {
        if let onEditText { onEditText(path) } else { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    /// An item's position in the whole list, for its accessibility identifier.
    private func flatIndex(of indexPath: IndexPath) -> Int {
        sections.prefix(indexPath.section).reduce(0) { $0 + $1.assets.count } + indexPath.item
    }

    // MARK: - Collection data source

    func numberOfSections(in collectionView: NSCollectionView) -> Int {
        sections.count
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        sections.indices.contains(section) ? sections[section].assets.count : 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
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

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        for indexPath in indexPaths {
            (collectionView.item(at: indexPath) as? AssetTile)?.setCardSelected(true)
        }
        reloadQuickLookIfOpen()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        for indexPath in indexPaths {
            (collectionView.item(at: indexPath) as? AssetTile)?.setCardSelected(false)
        }
        reloadQuickLookIfOpen()
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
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

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        insetForSectionAt section: Int) -> NSEdgeInsets {
        let band = !compact && sections[safe: section]?.label != nil ? Metrics.headingBand : 0
        let vertical = compact ? Metrics.compactInset : 0
        // Grouped runs sit apart, as Electron's grouped strip gaps them; the edges keep the strip's inset.
        let leading = sections[safe: section]?.label == nil || section == 0 ? Metrics.sideInset : Metrics.groupSpacing
        let trailing = section == sections.count - 1 ? Metrics.sideInset : 8
        return NSEdgeInsets(top: band + vertical, left: leading, bottom: vertical, right: trailing)
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        Metrics.tileSpacing
    }

    func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        Metrics.tileSpacing
    }

    /// The parts of the text and file cards in sight, by asset, in their card's coordinates; for checks.
    var cardParts: [String: [(name: String, text: String, frame: NSRect)]] {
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
            case "f" where !compact: window?.makeFirstResponder(searchField); return true
            default: return false
            }
        }
        guard modifiers.isEmpty else { return false }
        if characters == " " {
            toggleQuickLook()
            return true
        }
        switch event.keyCode {
        case 123: // Left
            moveSelection(-1)
            return true
        case 124: // Right
            moveSelection(1)
            return true
        default:
            return false
        }
    }

    private func moveSelection(_ step: Int) {
        let paths = allIndexPaths
        guard !paths.isEmpty else { return }
        let current = collectionView.selectionIndexPaths.sorted()
        let anchor = step > 0 ? current.last : current.first
        let position = anchor.flatMap { paths.firstIndex(of: $0) }
        let next = position.map { min(paths.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : paths.count - 1)
        guard current != [paths[next]] else { return }
        collectionView.selectionIndexPaths = [paths[next]]
        refreshSelectionVisuals()
        collectionView.scrollToItems(at: [paths[next]], scrollPosition: [.centeredHorizontally])
        reloadQuickLookIfOpen()
    }

    // MARK: - Drag source

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        // A tile of the selection takes all of it along, any other goes alone, as in the Finder.
        guard self.collectionView.drags(indexPath), let asset = asset(at: indexPath) else { return nil }
        let token = asset.kind.pasteboardText(asset.id)
        pendingDrag = PendingDrag(kind: asset.kind, id: asset.id, token: token)
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(token, forType: AssetKind.pasteboardType)
        return pasteboardItem
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        beginDrag(session)
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        endDrag()
    }

    /// The collection view owns the session, so the delegate methods above are the live path; the
    /// `NSDraggingSource` methods below mirror them in case a session is ever begun with this view as its
    /// source. `pendingDrag` makes the shared handlers single-shot per session either way.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forItems dragItems: [NSDraggingItem]) {
        beginDrag(session)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        endDrag()
    }

    private func beginDrag(_ session: NSDraggingSession) {
        guard let pending = pendingDrag,
              session.draggingPasteboard.pasteboardItems?.contains(where: { $0.string(forType: AssetKind.pasteboardType) == pending.token }) == true,
              assetWithID(pending.kind, pending.id) != nil else {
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
    func dragWriters(_ kind: AssetKind, _ id: String) -> [NSPasteboardWriting] {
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
    private func dragImage(_ asset: DisplayedAsset) -> (NSRect, NSImage)? {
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

    // MARK: - Filter popover and View menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === viewButton.menu else { return }
        // A pull-down's first item is its title.
        while menu.items.count > 1 { menu.removeItem(at: 1) }
        for item in viewMenuItems() { menu.addItem(item) }
    }

    /// Opens the Filter popover on the bar's button, rebuilt from the strip's state (C-8). It stays open
    /// while filters combine; a click outside closes it.
    func openFilterPopover() {
        filterPopover.onFilter = { [weak self] filter in self?.setFilter(filter) }
        filterPopover.configure(kind: activeTab, filter: activeFilter, sources: activeSources) { [weak self] kind in
            guard let self, self.activeTab == .photo else { return false }
            return self.state.photos.contains { $0.properties?.contains(kind) ?? false }
        }
        filterPopover.show(relativeTo: filterButton.bounds, of: filterButton, preferredEdge: .maxY)
    }

    func closeFilterPopover() {
        // Without the fade, so a close during the opening animation lands at once.
        filterPopover.animates = false
        filterPopover.close()
        filterPopover.animates = true
    }

    var filterPopoverVisible: Bool { filterPopover.isShown }

    /// What the open popover shows, for checks and pictures.
    var filterPopoverContent: NSView? { filterPopover.isShown ? filterPopover.contentViewController?.view : nil }

    /// Every control the popover holds, titled as a check reads them (C-8).
    func filterPopoverTitles() -> [String] {
        filterPopover.controlTitles()
    }

    /// Runs the popover's control with that title, as a click on it would.
    @discardableResult
    func chooseInFilterPopover(titled title: String) -> Bool {
        filterPopover.choose(titled: title)
    }

    /// The View pull-down: the tab's sort, grouping (by day, or by a time gap C-9), capture times, source
    /// indicators while the book's assets come from several sources (C-2).
    func viewMenuItems() -> [NSMenuItem] {
        let options = viewOptions
        var items: [NSMenuItem] = []
        switch activeTab {
        case .photo:
            items.append(assetMenuHeader("Sort Photos By"))
            let sorts: [(String, AssetViewOptions.PhotoSort)] = [("Capture Time", .capture), ("Name", .name), ("Import Order", .importOrder)]
            for (title, sort) in sorts {
                items.append(AssetMenuItem(title, state: options.photoSort == sort) { [weak self] in
                    self?.updateView { $0.photoSort = sort }
                })
            }
            items.append(.separator())
            items.append(assetMenuHeader("Group Photos"))
            items.append(AssetMenuItem("None", state: options.grouping == .none) { [weak self] in
                self?.updateView { $0.grouping = .none }
            })
            items.append(AssetMenuItem("By Day", state: options.grouping == .day) { [weak self] in
                self?.updateView { $0.grouping = .day }
            })
            for (minutes, title) in [(30, "30 Minutes"), (120, "2 Hours"), (360, "6 Hours")] {
                items.append(AssetMenuItem(title, state: options.grouping == .gap && options.gapMinutes == minutes) { [weak self] in
                    self?.updateView {
                        $0.grouping = .gap
                        $0.gapMinutes = minutes
                    }
                })
            }
            items.append(AssetMenuItem("Custom…", state: options.grouping == .gap
                && ![30, 120, 360].contains(options.gapMinutes)) { [weak self] in
                self?.promptForGapMinutes()
            })
            items.append(.separator())
            items.append(AssetMenuItem("Show Capture Time", state: options.showCaptureTime) { [weak self] in
                self?.updateView { $0.showCaptureTime.toggle() }
            })
        case .text:
            items.append(assetMenuHeader("Sort Texts By"))
            let sorts: [(String, AssetViewOptions.TextSort)] = [("Name", .name), ("Import Order", .importOrder)]
            for (title, sort) in sorts {
                items.append(AssetMenuItem(title, state: options.textSort == sort) { [weak self] in
                    self?.updateView { $0.textSort = sort }
                })
            }
        case .file: break
        }
        // The badge for where an asset comes from shows only while the tab's assets come from several sources, so the
        // toggle is offered only then (C-2, C-9).
        if multipleSources, activeTab != .file {
            if activeTab == .text { items.append(.separator()) }
            items.append(AssetMenuItem("Show Source Indicators", state: options.showSourceIndicators) { [weak self] in
                self?.updateView { $0.showSourceIndicators.toggle() }
            })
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
        let field = NSTextField(string: "\(viewOptions.gapMinutes)")
        field.setAccessibilityLabel("Minutes")
        alert.accessoryView = field
        alert.addButton(withTitle: "Group Photos")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self,
                  let minutes = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
            self.updateView {
                $0.grouping = .gap
                $0.gapMinutes = min(10080, max(1, minutes))
            }
        }
    }

    private func updateFilter(_ change: (inout AssetFilter) -> Void) {
        var filter = activeFilter
        change(&filter)
        setFilter(filter)
    }

    private func updateView(_ change: (inout AssetViewOptions) -> Void) {
        var options = viewOptions
        change(&options)
        setViewOptions(options)
    }

    // MARK: - Context menu

    /// The tile menu, for the selection (a right-click on an unselected tile selects it first), the
    /// Electron asset menu's order (src/asset-menu.ts) with the native shell's own first item for a text:
    /// Quick Look, Place on Current Spread, its placements, Rename… where the book owns the file, Show in
    /// Finder, the text's own Edit items, then the provider and repair commands (Show in Lightroom Classic
    /// for a reachable catalog, Open Lightroom Classic while its photos are offline, Retry where no provider
    /// offers anything better, Locate… / Locate Folder… where one does) — and Remove from Book last (C-12,
    /// C-13), which the host confirms for what is placed and runs undoable.
    func contextMenu() -> NSMenu? {
        let chosen = selectedAssets()
        guard let first = chosen.first else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // A text's own way in: the pencil's action, the in-app editor where one exists, the default app
        // otherwise (C-7, C-13).
        if chosen.count == 1, case .text(let text) = first {
            menu.addItem(AssetMenuItem("Edit Text", enabled: text.originalPath != nil) { [weak self] in
                if let path = text.originalPath { self?.editText(path: path) }
            })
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
        // Rename…, where the book owns the file: a linked original keeps its name (the Electron menu's
        // "Copy into Book First" rule, C-13).
        if chosen.count == 1, first.kind != .photo, let onRename {
            let linked = first.provider == "linked"
            let fileName: String
            switch first {
            case .text(let text): fileName = text.fileName
            case .file(let file): fileName = file.fileName
            case .photo: fileName = ""
            }
            menu.addItem(AssetMenuItem(linked ? "Rename… (Copy into Book First)" : "Rename…",
                                       enabled: !linked && first.sourceState != "missing") {
                onRename(first.kind, first.id, fileName)
            })
        }
        menu.addItem(.separator())
        let paths = chosen.compactMap(\.path)
        menu.addItem(AssetMenuItem("Show in Finder", enabled: !paths.isEmpty && paths.count == chosen.count) {
            NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
        })
        if chosen.count == 1, case .text(let text) = first {
            menu.addItem(AssetMenuItem("Edit in Default App", enabled: text.originalPath != nil) {
                if let path = text.originalPath { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            })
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
            menu.addItem(AssetMenuItem("Locate…") { onLocate(first.kind, first.id) })
        }
        if offers("locate-folder"), let onLocateFolder {
            menu.addItem(AssetMenuItem("Locate Folder…") { onLocateFolder() })
        }
        // Remove from Book last, as the Electron asset menu ends with it: one undoable step that clears
        // the placements with it (C-12, C-13). The host asks again for what is placed.
        if let onRemove {
            let ofKind = chosen.filter { $0.kind == first.kind }
            let title = ofKind.count > 1 ? "Remove \(ofKind.count) Assets from Book" : "Remove from Book"
            menu.addItem(.separator())
            menu.addItem(AssetMenuItem(title) {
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
            reloadQuickLookIfOpen()
        }
        return contextMenu()
    }

    // MARK: - Quick Look

    private var previewAssets: [DisplayedAsset] {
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

    private func showQuickLook() {
        guard !previewAssets.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.reloadData()
    }

    private func reloadQuickLookIfOpen() {
        guard let panel = previewPanel, panel.isVisible else { return }
        panel.reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewPanel = panel
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        previewPanel = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewAssets.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        let assets = previewAssets
        guard assets.indices.contains(index), let path = assets[index].path else { return nil }
        return AssetPreviewItem(url: URL(fileURLWithPath: path), title: assets[index].title)
    }

    // MARK: - Actions

    @objc private func segmentChanged() {
        setTab(segmentedControl.selectedSegment == 0 ? .photo : segmentedControl.selectedSegment == 1 ? .text : .file)
    }

    @objc private func searchChanged() {
        setSearch(searchField.stringValue)
    }

    func controlTextDidChange(_ notification: Notification) {
        setSearch(searchField.stringValue)
    }

    /// The Filter control: the popover opens on its button and stays while filters combine (C-8).
    @objc private func filterPressed() {
        if filterPopoverVisible { closeFilterPopover() } else { openFilterPopover() }
    }

    /// The bar's New Text: the host prompts for the name and creates the text (C-7).
    @objc private func newTextPressed() {
        onNewText?()
    }


    /// Clear Filters leaves the search alone, as the Electron strip does.
    @objc func clearFilters() {
        setFilter(.all)
    }

    /// The empty state's button: whatever hides every asset goes, the filter and the search.
    @objc private func clearEmptyState() {
        filters[activeTab] = nil
        searchField.stringValue = ""
        searchText = ""
        relist(restoring: selectedIDs)
    }

    /// The bar's Import…: the host opens its panel; the strip only hands the request over.
    @objc private func importPressed() {
        onImport?()
    }

    // MARK: - File drop destination

    /// The files a drag carries that the book can take, or nil when it carries none: only a drag from another app lands here.
    private func droppedFiles(_ info: NSDraggingInfo) -> DroppedFiles? { drops.read(info) { DroppedFiles($0, accept: state.fileTypes ?? []) } }

    private func dropMode(optionHeld: Bool = NSEvent.modifierFlags.contains(.option)) -> String { DroppedFiles.mode(state, optionHeld: optionHeld) }

    /// The drop a drag delivered, as a test drives the same path without a dragging session.
    func performFileDrop(_ files: [URL], optionHeld: Bool) {
        guard !files.isEmpty else { return }
        onImportFiles?(DroppedFiles(files, accept: state.fileTypes ?? []), dropMode(optionHeld: optionHeld))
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

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        drops.forget()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let dropped = droppedFiles(sender) else { return [] }
        showDropHint()
        sender.numberOfValidItemsForDrop = dropped.accepted
        return dropped.operation(sender.draggingSourceOperationMask, mode: dropMode())
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHint.isHidden = true
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropHint.isHidden = true
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        droppedFiles(sender) != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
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
        press(indexPathForItem(at: convert(event.locationInWindow, from: nil)))
        super.mouseDown(with: event)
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
