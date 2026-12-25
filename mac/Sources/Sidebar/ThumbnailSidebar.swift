import AppKit
import Foundation
import ImageIO

private let sidebarSheetPasteboardType = NSPasteboard.PasteboardType("ch.wirhabenzeit.imageflow.sidebar-sheet")
private let sidebarCoverID = ".cover"
private let sidebarThumbnailMaxPixelSize = 560

private enum SidebarPageSide: Equatable {
    case left
    case right
}

private enum SidebarDropTarget: Equatable {
    case move(source: Int, destination: Int, gap: Int)
    case swap(index: Int, side: SidebarPageSide)
}

/// ImageIO downsample used by the sidebar. This stays off the main thread and does not
/// retain the full-size sheet or an embedded preview that could be smaller than the tile.
private func sidebarDecodeThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

/// Bounded LRU keyed by `SheetItem.id`. Revisions create new identities, so a replaced
/// sheet can never pick up the previous revision's image. Duplicate requests are coalesced.
@MainActor
final class SidebarThumbnailStore {
    /// Tiles configured without decoded artwork, cumulative (tests check it does not grow when previews are replaced).
    var blankedTiles = 0
    static let shared = SidebarThumbnailStore()

    private let decodeQueue = DispatchQueue(
        label: "ch.wirhabenzeit.imageflow.sidebar.thumbnails",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let maxEntries = 128
    private let maxCost = 48 * 1024 * 1024

    private var images: [UUID: CGImage] = [:]
    private var costs: [UUID: Int] = [:]
    private var recency: [UUID] = []
    private var totalCost = 0
    private var inFlight = Set<UUID>()
    private var waiters: [UUID: [(CGImage?) -> Void]] = [:]
    private var failed = Set<UUID>()

    func evict(itemIDs: Set<UUID>) {
        guard !itemIDs.isEmpty else { return }
        for id in itemIDs {
            images.removeValue(forKey: id)
            if let cost = costs.removeValue(forKey: id) { totalCost -= cost }
            failed.remove(id)
        }
        recency.removeAll { itemIDs.contains($0) }
    }

    func clear() {
        images.removeAll()
        costs.removeAll()
        recency.removeAll()
        failed.removeAll()
        totalCost = 0
    }

    func cachedImage(for id: UUID) -> CGImage? {
        guard let image = images[id] else { return nil }
        touch(id)
        return image
    }

    func hasFailed(_ id: UUID) -> Bool {
        failed.contains(id)
    }

    /// Decodes a replacement before it is shown, so a tile never drops its old artwork for a loading state.
    func prepare(_ item: SheetItem) async {
        guard cachedImage(for: item.id) == nil, item.isReadable else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            request(item: item) { _ in done.resume() }
        }
    }

    /// Returns immediately for cached, failed or unreadable items. Otherwise calls `completion`
    /// on the main actor, once per request, when the decode finishes.
    func request(item: SheetItem, completion: @escaping (CGImage?) -> Void) {
        let id = item.id
        if let image = cachedImage(for: id) {
            completion(image)
            return
        }
        // An unreadable placeholder has no pixels to decode: answer at once instead of dispatching a doomed
        // background read, and do not remember it in `failed` (its file appears once the preview renders).
        guard item.isReadable else {
            completion(nil)
            return
        }
        if failed.contains(id) {
            completion(nil)
            return
        }
        if inFlight.contains(id) {
            waiters[id, default: []].append(completion)
            return
        }

        inFlight.insert(id)
        waiters[id] = [completion]
        let url = item.url, isExchanged = item.isExchanged
        let maxPixelSize = sidebarThumbnailMaxPixelSize
        decodeQueue.async { [weak self] in
            let decoded = sidebarDecodeThumbnail(url: url, maxPixelSize: maxPixelSize)
            let image = isExchanged ? decoded.flatMap(exchangingHalves) : decoded
            Task { @MainActor [weak self] in
                self?.finish(id: id, image: image)
            }
        }
    }

    private func finish(id: UUID, image: CGImage?) {
        inFlight.remove(id)
        let callbacks = waiters.removeValue(forKey: id) ?? []
        if let image {
            failed.remove(id)
            store(image, for: id)
        } else {
            failed.insert(id)
            if failed.count > 1024 { failed.removeAll() }
        }
        for callback in callbacks {
            callback(image)
        }
    }

    /// Has the tile of a sheet whose pages are swapped at once, from that of the sheet it stands in for.
    func exchange(_ item: SheetItem, for standIn: SheetItem) {
        if let image = cachedImage(for: item.id).flatMap(exchangingHalves) { store(image, for: standIn.id) }
    }

    private func store(_ image: CGImage, for id: UUID) {
        if let oldCost = costs[id] {
            totalCost -= oldCost
        }
        images[id] = image
        let cost = max(0, image.bytesPerRow) * max(0, image.height)
        costs[id] = cost
        totalCost += cost
        touch(id)

        while (recency.count > maxEntries || totalCost > maxCost), recency.count > 1 {
            let victim = recency.removeFirst()
            images.removeValue(forKey: victim)
            if let victimCost = costs.removeValue(forKey: victim) {
                totalCost -= victimCost
            }
        }
    }

    private func touch(_ id: UUID) {
        if let index = recency.firstIndex(of: id) {
            recency.remove(at: index)
        }
        recency.append(id)
    }
}

/// The thumbnail sidebar: one row per sheet, with selection, keyboard navigation, drag to reorder and drag to swap pages.
///
/// The view owns only its list, its header, the Book settings section and the quick-action row. Splitting,
/// hiding and document mutations belong to the parent, which receives callbacks and supplies fresh state
/// through `update`.
@MainActor
final class ThumbnailSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((Int) -> Void)?
    /// Source and final destination sheet indices, including the cover.
    var onMove: ((Int, Int) -> Void)?
    /// Index of the sheet whose facing pages should be swapped.
    var onSwap: ((Int) -> Void)?
    /// Receives "undo" or "redo".
    var onHistory: ((String) -> Void)?
    /// Receives "add", "duplicate" or "delete" for the selected sheet: the quick-action row, the right-click
    /// menu and the Delete key all route here, as Electron's SpreadBar and spread menu do.
    var onAction: ((String, Int) -> Void)?
    /// A layout chosen in a sheet's Change Layout menu: the sheet's index and the layout's ID. The menu lists the
    /// same choices as Electron's spread menu and applies one as the inspector's picker does.
    var onChangeLayout: ((Int, String) -> Void)?

    private static let tileCellID = NSUserInterfaceItemIdentifier("ThumbnailSidebar.TileCell")

    private let backgroundView = NSVisualEffectView()
    /// Everything above the list: the header with the book's title and counts, the folding Book settings
    /// section and the "Spreads" quick-action row. The compact rail shows none of it.
    private let topView = NSView()
    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let busyIndicator = NSProgressIndicator()
    private var busyIndicatorWidthConstraint: NSLayoutConstraint!
    /// The book's document parameters, folded below the header (the controller wires its commits).
    let bookSettings = BookSettingsSection(frame: .zero)
    private let actionsView = NSView()
    private let spreadsLabel = NSTextField(labelWithString: "Spreads")
    /// The book has no spreads, and New Spread adds its first.
    var canStartBook = false { didSet { if canStartBook != oldValue { updateActions(selection: tableView.selectedRow) } } }
    private let addButton = NSButton()
    private let duplicateButton = NSButton()
    private let upButton = NSButton()
    private let downButton = NSButton()
    private let deleteButton = NSButton()
    private let headerSeparator = NSBox()
    private let scrollView = SidebarScrollView(frame: .zero)
    private let tableView = SidebarTableView(frame: .zero)
    private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ThumbnailSidebar.Column"))
    private let insertionIndicator = SidebarInsertionIndicator(frame: .zero)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No sheets")

    private var items: [SheetItem] = []
    private var modelIDs: [String] = []
    private var modelItemIDs: [UUID] = []
    private var modelMovable: [Bool] = []
    private var modelSwappable: [Bool] = []
    private var modelLabels: [SidebarSheetLabel] = []
    private var modelActions: [SidebarSheetActions] = []
    private var modelLayouts: [SidebarSheetLayouts] = []
    private var modelBook: SidebarBookInfo?
    private var isBusy = false
    private var canUndo = false
    private var canRedo = false

    private var isSyncingSelection = false
    private var lastSyncedSelection = -1
    private var dragRevision = 0
    private var lastLayoutWidth: CGFloat = 0
    /// The list below its header, or from the top edge when the header is out of the way in compact mode.
    private var scrollBelowHeader: NSLayoutConstraint!
    private var scrollAtTop: NSLayoutConstraint!

    /// The compact rail (`PanelMode.compact`): thumbnails only, fitted to the rail's width, without the header,
    /// the Book settings section, the action row and the labels. Selection, keyboard navigation, drag reorder
    /// and swaps work the same; the tooltip and the accessibility label still name each sheet.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            topView.isHidden = compact
            scrollBelowHeader.isActive = !compact
            scrollAtTop.isActive = compact
            layoutSubtreeIfNeeded()
            let selection = validSelection() ?? -1
            reloadTablePreservingScroll(desiredSelection: selection, previousSelection: selection)
            if selection >= 0 { tableView.scrollRowToVisible(selection) }
        }
    }

    /// The artwork's inset from the row's sides: the rail keeps just enough for the selection ring.
    private var tileInset: CGFloat { compact ? 8 : 14 }

    private struct DragContext {
        let source: Int
        let itemID: UUID
        let id: String
        let grabSide: SidebarPageSide?
        let token: UUID
        let revision: Int
    }

    private var pendingDrag: DragContext?
    private var activeDrag: DragContext? {
        didSet { if (oldValue == nil) != (activeDrag == nil) { onDragging?(activeDrag != nil) } }
    }
    /// A sheet is being dragged, or not any more.
    var onDragging: ((Bool) -> Void)?
    private var draggingSession: NSDraggingSession?
    private var currentDropTarget: SidebarDropTarget?
    private var dragPointerWindow: NSPoint?
    private var autoscrollTimer: Timer?
    private var lastAutoscrollTime: TimeInterval = 0
    private weak var highlightedSwapCell: SidebarTileCell?
    private weak var draggingSourceCell: SidebarTileCell?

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
        backgroundView.material = .sidebar
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .followsWindowActiveState
        addSubview(backgroundView)

        // The top area holds everything above the list: the header (the book's title and its page and spread
        // counts, like the Electron project-head), the folding Book settings section, and the "Spreads"
        // quick-action row. Undo and redo live in the toolbar.
        topView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(topView)

        headerView.translatesAutoresizingMaskIntoConstraints = false
        topView.addSubview(headerView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.cell?.wraps = false
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerView.addSubview(titleLabel)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.maximumNumberOfLines = 1
        countLabel.usesSingleLineMode = true
        countLabel.cell?.wraps = false
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerView.addSubview(countLabel)

        busyIndicator.translatesAutoresizingMaskIntoConstraints = false
        busyIndicator.style = .spinning
        busyIndicator.controlSize = .small
        busyIndicator.isDisplayedWhenStopped = false
        busyIndicator.setAccessibilityLabel("Updating sheets")
        headerView.addSubview(busyIndicator)

        bookSettings.translatesAutoresizingMaskIntoConstraints = false
        topView.addSubview(bookSettings)

        actionsView.translatesAutoresizingMaskIntoConstraints = false
        topView.addSubview(actionsView)

        spreadsLabel.translatesAutoresizingMaskIntoConstraints = false
        spreadsLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        spreadsLabel.textColor = .labelColor
        actionsView.addSubview(spreadsLabel)

        configureActionButton(addButton, symbolName: "plus", fallbackTitle: "New", label: "New Spread",
                               help: "Add a spread after the selected one (⇧⌘N)", action: #selector(addButtonPressed))
        configureActionButton(duplicateButton, symbolName: "square.on.square", fallbackTitle: "Duplicate", label: "Duplicate Spread",
                               help: "Duplicate the selected spread (⌘D)", action: #selector(duplicateButtonPressed))
        configureActionButton(upButton, symbolName: "chevron.up", fallbackTitle: "Up", label: "Move Spread Up",
                               help: "Move the selected spread up (⌥⌘↑)", action: #selector(upButtonPressed))
        configureActionButton(downButton, symbolName: "chevron.down", fallbackTitle: "Down", label: "Move Spread Down",
                               help: "Move the selected spread down (⌥⌘↓)", action: #selector(downButtonPressed))
        configureActionButton(deleteButton, symbolName: "trash", fallbackTitle: "Delete", label: "Delete Spread",
                               help: "Delete the selected spread", action: #selector(deleteButtonPressed))
        for button in [addButton, duplicateButton, upButton, downButton, deleteButton] {
            actionsView.addSubview(button)
        }

        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.boxType = .separator
        topView.addSubview(headerSeparator)

        configureTable()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.sidebarOwner = self
        addSubview(scrollView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        insertionIndicator.translatesAutoresizingMaskIntoConstraints = true
        insertionIndicator.isHidden = true
        addSubview(insertionIndicator, positioned: .above, relativeTo: scrollView)

        busyIndicatorWidthConstraint = busyIndicator.widthAnchor.constraint(equalToConstant: 0)
        scrollBelowHeader = scrollView.topAnchor.constraint(equalTo: topView.bottomAnchor)
        scrollAtTop = scrollView.topAnchor.constraint(equalTo: topAnchor)
        let countTrailing = countLabel.trailingAnchor.constraint(lessThanOrEqualTo: busyIndicator.leadingAnchor, constant: -4)
        countTrailing.priority = .defaultHigh
        let titleTrailing = titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: busyIndicator.leadingAnchor, constant: -4)
        titleTrailing.priority = .defaultHigh

        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),

            topView.topAnchor.constraint(equalTo: topAnchor),
            topView.leadingAnchor.constraint(equalTo: leadingAnchor),
            topView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerView.topAnchor.constraint(equalTo: topView.topAnchor),
            headerView.leadingAnchor.constraint(equalTo: topView.leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: topView.trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 46),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 12),
            titleTrailing,

            countLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            countLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),
            countTrailing,

            busyIndicator.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
            busyIndicator.topAnchor.constraint(equalTo: headerView.topAnchor, constant: 12),
            busyIndicatorWidthConstraint,
            busyIndicator.heightAnchor.constraint(equalToConstant: 16),

            bookSettings.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            bookSettings.leadingAnchor.constraint(equalTo: topView.leadingAnchor),
            bookSettings.trailingAnchor.constraint(equalTo: topView.trailingAnchor),

            actionsView.topAnchor.constraint(equalTo: bookSettings.bottomAnchor),
            actionsView.leadingAnchor.constraint(equalTo: topView.leadingAnchor),
            actionsView.trailingAnchor.constraint(equalTo: topView.trailingAnchor),
            actionsView.heightAnchor.constraint(equalToConstant: 32),

            spreadsLabel.leadingAnchor.constraint(equalTo: actionsView.leadingAnchor, constant: 14),
            spreadsLabel.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),

            deleteButton.trailingAnchor.constraint(equalTo: actionsView.trailingAnchor, constant: -8),
            deleteButton.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),
            downButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -2),
            downButton.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),
            upButton.trailingAnchor.constraint(equalTo: downButton.leadingAnchor, constant: -2),
            upButton.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),
            duplicateButton.trailingAnchor.constraint(equalTo: upButton.leadingAnchor, constant: -2),
            duplicateButton.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),
            addButton.trailingAnchor.constraint(equalTo: duplicateButton.leadingAnchor, constant: -2),
            addButton.centerYAnchor.constraint(equalTo: actionsView.centerYAnchor),

            headerSeparator.topAnchor.constraint(equalTo: actionsView.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: topView.leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: topView.trailingAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),
            headerSeparator.bottomAnchor.constraint(equalTo: topView.bottomAnchor),

            scrollBelowHeader,
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16)
        ])

        updateHeader()
        updateActions(selection: -1)
        updateEmptyState()
    }

    /// A compact icon button of the "Spreads" row, sized like the Electron row's 26 pt buttons.
    private func configureActionButton(_ button: NSButton, symbolName: String, fallbackTitle: String,
                                       label: String, help: String, action: Selector) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.setButtonType(.momentaryChange)
        button.imageScaling = .scaleProportionallyDown
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: label) {
            image.isTemplate = true
            button.image = image
            button.imagePosition = .imageOnly
        } else {
            button.title = fallbackTitle
            button.imagePosition = .noImage
            button.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        }
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        button.toolTip = help
        button.setAccessibilityLabel(label)
        button.setAccessibilityHelp(help)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    private func configureTable() {
        tableView.sidebarOwner = self
        tableView.dataSource = self
        tableView.delegate = self
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.allowsColumnSelection = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.gridStyleMask = []
        tableView.rowHeight = 154
        tableView.focusRingType = .none
        tableView.refusesFirstResponder = false
        tableView.autoresizingMask = [.width]
        tableView.style = .plain
        // Not a drop destination: as one, NSTableView autoscrolls on every drag update (private
        // _autoscrollForDraggingInfo) and never reports drops over the dragged row, where page swaps happen.
        // SidebarScrollView receives the drags and forwards them to ThumbnailSidebar instead.
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.setDraggingSourceOperationMask([], forLocal: false)
        tableView.draggingDestinationFeedbackStyle = .none
        tableView.setAccessibilityLabel("Sheets")
        tableView.setAccessibilityHelp("Use arrow keys to select a sheet. Option-Command-Up or Down moves it. Option-Command-Left, Right or S swaps its pages. Command-Z undoes; Shift-Command-Z redoes.")

        column.title = "Sheets"
        column.width = 220
        // The compact rail is 72 pt wide; a wider minimum would scroll the column sideways there.
        column.minWidth = 40
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
    }

    override func layout() {
        super.layout()
        let width = max(0, scrollView.contentSize.width)
        if abs(column.width - width) > 0.5 {
            column.width = width
        }
        if case .move(_, _, let gap)? = currentDropTarget {
            positionInsertionIndicator(forGap: gap)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            invalidateDragFeedback(clearActive: true)
            draggingSession = nil
            pendingDrag = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - Public API

    func update(items: [SheetItem], state: SidebarState, selection: Int, busy: Bool) {
        let ids = state.ids
        let movable = state.movable
        let swappable = state.swappable
        let labels = state.labels ?? []
        let actions = state.actions ?? []
        let layouts = state.layouts ?? []
        let book = state.book
        let newItemIDs = items.map(\.id)
        // Rows are the spreads. New artwork for a spread (a fresh SheetItem after a preview refresh) only
        // redraws that tile; it must not cancel a drag, or every drag during a background refresh does nothing.
        // Labels, actions and the book facts change with edits that do not move a sheet (a layout switch, a
        // rename), so they count as a row change too.
        let rowsChanged = ids != modelIDs || movable != modelMovable || swappable != modelSwappable ||
            items.count != modelItemIDs.count || labels != modelLabels || actions != modelActions || book != modelBook ||
            layouts != modelLayouts
        let artworkChanged = !rowsChanged ? IndexSet(newItemIDs.indices.filter { newItemIDs[$0] != modelItemIDs[$0] }) : IndexSet()
        let structuralChanged = rowsChanged || busy != isBusy
        let busyChanged = busy != isBusy

        if structuralChanged {
            dragRevision &+= 1
            if activeDrag != nil {
                invalidateDragFeedback(clearActive: true)
            }
        }

        let previousIDs = modelIDs
        self.items = items
        self.modelIDs = ids
        self.modelItemIDs = newItemIDs
        self.modelMovable = movable
        self.modelSwappable = swappable
        self.modelLabels = labels
        self.modelActions = actions
        self.modelLayouts = layouts
        self.modelBook = book
        self.isBusy = busy
        self.canUndo = state.canUndo
        self.canRedo = state.canRedo

        updateHeader()
        if busyChanged {
            refreshVisibleCells()
        }

        let desiredSelection = items.indices.contains(selection) ? selection : -1
        // A pure move animation needs both orders to be permutations of each other: same length, same set and no
        // duplicates. Duplicate row IDs would make `firstIndex(of:)` chase the wrong row, so reload instead.
        let sameRowCount = ids.count == previousIDs.count
        let bothUnique = Set(ids).count == ids.count && Set(previousIDs).count == previousIDs.count
        if rowsChanged && ids != previousIDs && sameRowCount && bothUnique && Set(ids) == Set(previousIDs)
            && tableView.numberOfRows == ids.count {
            animateRowMoves(from: previousIDs, to: ids, desiredSelection: desiredSelection)
        } else if rowsChanged {
            reloadTablePreservingScroll(desiredSelection: desiredSelection, previousSelection: lastSyncedSelection)
        } else {
            if !artworkChanged.isEmpty {
                tableView.reloadData(forRowIndexes: artworkChanged, columnIndexes: IndexSet(integer: 0))
            }
            syncSelection(desiredSelection)
        }
        lastSyncedSelection = desiredSelection
        updateActions(selection: desiredSelection)
        updateEmptyState()
    }

    func focusList() {
        needsLayout = true
        layoutSubtreeIfNeeded()
        if let row = validSelection(), !tableView.visibleRect.intersects(tableView.rect(ofRow: row)) {
            tableView.scrollRowToVisible(row)
        }
        if let window = window {
            window.makeFirstResponder(tableView)
        } else {
            Task { @MainActor [weak self] in
                guard let self, let window = self.window else { return }
                window.makeFirstResponder(self.tableView)
            }
        }
    }

    // MARK: - State and selection

    private func id(at index: Int) -> String {
        modelIDs.indices.contains(index) ? modelIDs[index] : ""
    }

    private func isMovable(at index: Int) -> Bool {
        modelMovable.indices.contains(index) ? modelMovable[index] : false
    }

    private func isSwappable(at index: Int) -> Bool {
        modelSwappable.indices.contains(index) ? modelSwappable[index] : false
    }

    private func isCover(at index: Int) -> Bool {
        id(at: index) == sidebarCoverID
    }

    private func validSelection() -> Int? {
        let row = tableView.selectedRow
        return items.indices.contains(row) ? row : nil
    }

    /// The header shows the book's title and its page and spread counts, like the Electron project-head; the
    /// toolbar owns undo and redo, so no history buttons live here.
    private func updateHeader() {
        if let book = modelBook {
            titleLabel.stringValue = book.title
            countLabel.stringValue = "\(book.pages) pages · \(book.spreads) spreads"
        } else {
            titleLabel.stringValue = ""
            countLabel.stringValue = items.isEmpty ? "" : "· \(items.count)"
        }
        busyIndicator.isHidden = !isBusy
        busyIndicatorWidthConstraint.constant = isBusy ? 16 : 0
        if isBusy {
            busyIndicator.startAnimation(nil)
        } else {
            busyIndicator.stopAnimation(nil)
        }
    }

    /// The quick-action row follows the selection and the busy state: each button matches what the selected
    /// sheet's actions allow, as Electron's SpreadBar does.
    private func updateActions(selection: Int) {
        let acts = modelActions.indices.contains(selection) ? modelActions[selection] : SidebarSheetActions.none
        let usable = !isBusy && modelActions.indices.contains(selection)
        addButton.isEnabled = usable && acts.add || !isBusy && canStartBook
        duplicateButton.isEnabled = usable && acts.duplicate
        upButton.isEnabled = usable && acts.up
        downButton.isEnabled = usable && acts.down
        deleteButton.isEnabled = usable && acts.delete
    }

    private func updateEmptyState() {
        emptyLabel.stringValue = items.isEmpty ? (isBusy ? "Loading sheets…" : "No sheets") : ""
        emptyLabel.isHidden = !items.isEmpty
    }

    /// A reorder or undo of one: slide the existing rows to their new places, then refresh the moved range
    /// (titles, captured row indices, artwork) once the rows have settled.
    private func animateRowMoves(from previous: [String], to next: [String], desiredSelection: Int) {
        var working = previous
        var touched = IndexSet()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = reduceMotion ? 0 : 0.3
            context.allowsImplicitAnimation = !reduceMotion
            tableView.beginUpdates()
            for (target, id) in next.enumerated() {
                guard let current = working.firstIndex(of: id), current != target else { continue }
                tableView.moveRow(at: current, to: target)
                working.insert(working.remove(at: current), at: target)
                touched.insert(integersIn: min(current, target)...max(current, target))
            }
            tableView.endUpdates()
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let rows = touched.filteredIndexSet { $0 < self.tableView.numberOfRows }
                if !rows.isEmpty { self.tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
            }
        })
        isSyncingSelection = true
        if desiredSelection >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: desiredSelection), byExtendingSelection: false)
            tableView.scrollRowToVisible(desiredSelection)
        } else {
            tableView.deselectAll(nil)
        }
        isSyncingSelection = false
    }

    private func reloadTablePreservingScroll(desiredSelection: Int, previousSelection: Int) {
        let clipView = scrollView.contentView
        let oldOrigin = clipView.bounds.origin
        let hadRows = tableView.numberOfRows > 0
        let selectionChanged = desiredSelection != previousSelection

        isSyncingSelection = true
        tableView.reloadData()
        if desiredSelection >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: desiredSelection), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isSyncingSelection = false

        tableView.layoutSubtreeIfNeeded()
        lastLayoutWidth = tableView.bounds.width
        if desiredSelection >= 0 && (selectionChanged || !hadRows) {
            tableView.scrollRowToVisible(desiredSelection)
        } else {
            let maxY = max(0, tableView.frame.height - clipView.bounds.height)
            clipView.scroll(to: NSPoint(x: oldOrigin.x, y: min(max(0, oldOrigin.y), maxY)))
            scrollView.reflectScrolledClipView(clipView)
        }
    }

    private func syncSelection(_ desiredSelection: Int) {
        guard tableView.selectedRow != desiredSelection else { return }
        isSyncingSelection = true
        if desiredSelection >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: desiredSelection), byExtendingSelection: false)
        } else {
            tableView.deselectAll(nil)
        }
        isSyncingSelection = false
        if desiredSelection >= 0 {
            tableView.scrollRowToVisible(desiredSelection)
        }
    }

    private func refreshVisibleCells() {
        let rows = tableView.rows(in: tableView.visibleRect)
        guard rows.length > 0 else { return }
        for row in rows.location..<(rows.location + rows.length) {
            guard items.indices.contains(row), let cell = cellForRow(row) else { continue }
            configure(cell, at: row)
        }
    }

    private func selectRowFromKeyboard(_ index: Int) {
        guard items.indices.contains(index) else { return }
        if tableView.selectedRow != index {
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            isSyncingSelection = false
        }
        tableView.scrollRowToVisible(index)
        onSelect?(index)
    }

    private func activateTile(at index: Int, itemID: UUID) {
        guard items.indices.contains(index), items[index].id == itemID else { return }
        tableView.scrollRowToVisible(index)
        if tableView.selectedRow != index {
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            isSyncingSelection = false
            onSelect?(index)
        }
    }

    // MARK: - Geometry

    private func artworkHeight(for index: Int) -> CGFloat {
        let ratio: CGFloat
        if items.indices.contains(index) {
            let candidate = items[index].aspectRatio
            ratio = candidate.isFinite && candidate > 0 ? min(max(candidate, 0.45), 3.2) : 4.0 / 3.0
        } else {
            ratio = 4.0 / 3.0
        }
        let available = tableView.bounds.width > 0 ? tableView.bounds.width : max(bounds.width, compact ? 72 : 220)
        if compact {
            // The rail fits the artwork to its width: a spread is a short strip, the cover a taller page.
            let width = max(24, available - tileInset * 2)
            return min(max((width / ratio).rounded(), 24), 160)
        }
        let width = max(48, available - 28)
        return min(max((width / ratio).rounded(), 78), 192)
    }

    /// The artwork plus its top inset and, expanded, the label row; the rail has no labels.
    private func rowHeight(for index: Int) -> CGFloat {
        artworkHeight(for: index) + (compact ? 12 : 35)
    }

    /// A row's artwork in global top-left screen points, scrolled into view first (UI tests post real drags at it).
    func artworkScreenRect(row: Int) -> [Double]? {
        guard items.indices.contains(row), let window else { return nil }
        tableView.scrollRowToVisible(row)
        layoutSubtreeIfNeeded()
        let rect = window.convertToScreen(tableView.convert(artworkRect(forRow: row), to: nil))
        let height = NSScreen.screens.first?.frame.height ?? 0
        return [rect.minX, height - rect.maxY, rect.width, rect.height].map(Double.init)
    }

    private func artworkRect(forRow row: Int) -> NSRect {
        guard items.indices.contains(row) else { return .zero }
        let rowRect = tableView.rect(ofRow: row)
        return NSRect(
            x: rowRect.minX + tileInset,
            y: rowRect.minY + 6,
            width: max(0, rowRect.width - tileInset * 2),
            height: artworkHeight(for: row)
        )
    }

    private func cellForRow(_ row: Int) -> SidebarTileCell? {
        guard items.indices.contains(row) else { return nil }
        return tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarTileCell
    }

    private func insertionGap(atY y: CGFloat) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let middle = (low + high) / 2
            let rect = tableView.rect(ofRow: middle)
            if y < rect.midY {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }

    private func positionInsertionIndicator(forGap gap: Int) {
        guard !items.isEmpty, gap >= 0, gap <= items.count else {
            insertionIndicator.isHidden = true
            return
        }
        let lineY: CGFloat
        if gap == 0 {
            lineY = tableView.rect(ofRow: 0).minY
        } else if gap >= items.count {
            lineY = tableView.rect(ofRow: items.count - 1).maxY
        } else {
            let above = tableView.rect(ofRow: gap - 1)
            let below = tableView.rect(ofRow: gap)
            lineY = (above.maxY + below.minY) / 2
        }

        let pointInSelf = convert(NSPoint(x: 0, y: lineY), from: tableView)
        let scrollRectInSelf = convert(scrollView.bounds, from: scrollView)
        let width = max(0, scrollRectInSelf.width - (compact ? 12 : 24))
        let visible = pointInSelf.y >= scrollRectInSelf.minY - 1 && pointInSelf.y <= scrollRectInSelf.maxY + 1
        insertionIndicator.isHidden = !visible
        insertionIndicator.frame = NSRect(
            x: scrollRectInSelf.minX + (compact ? 6 : 12),
            y: pointInSelf.y - 1.5,
            width: width,
            height: 3
        )
    }

    /// A row plus how far the viewport's top edge is into it: enough to glue the same spot of the same
    /// row to the same screen point while the row heights above reflow.
    private struct ScrollAnchor {
        let row: Int
        let offset: CGFloat
    }

    /// The row at the top edge of the viewport, before a re-tile moves anything.
    private func scrollAnchor() -> ScrollAnchor? {
        guard tableView.numberOfRows > 0 else { return nil }
        let y = scrollView.contentView.bounds.minY
        var row = tableView.row(at: NSPoint(x: 0, y: y))
        if row < 0 {
            // `row(at:)` answers -1 in the gaps between rows and beyond the ends; take the last row
            // whose top is at or above the viewport's edge.
            var low = 0
            var high = tableView.numberOfRows
            while low < high {
                let middle = (low + high) / 2
                if tableView.rect(ofRow: middle).minY <= y {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            row = max(0, low - 1)
        }
        return ScrollAnchor(row: row, offset: y - tableView.rect(ofRow: row).minY)
    }

    /// Puts the anchored spot of the anchored row back at the top edge of the viewport.
    private func restore(scrollAnchor anchor: ScrollAnchor?) {
        let clipView = scrollView.contentView
        let y: CGFloat
        if let anchor, anchor.row < tableView.numberOfRows {
            y = tableView.rect(ofRow: anchor.row).minY + anchor.offset
        } else {
            y = clipView.bounds.minY
        }
        let proposed = NSRect(origin: NSPoint(x: clipView.bounds.minX, y: y), size: clipView.bounds.size)
        clipView.scroll(to: clipView.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    fileprivate func tableWidthDidChange() {
        let width = tableView.bounds.width
        guard !items.isEmpty else {
            lastLayoutWidth = width
            return
        }
        guard abs(width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = width
        guard width > 1 else { return }

        // Capture where the list is before the re-tile: row heights depend on the width, so the
        // same clip-view origin would land on different content afterwards.
        let anchor = scrollAnchor()

        // Tracking the divider is not an animation: recache the heights with implicit animation off,
        // so AppKit never animates the rows to their new places mid-drag.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        }

        // The artwork cards of the visible cells take their new heights now, in the layout pass that
        // is still running, so the drawn frame has the row, the card and the scroll position all
        // agreeing on the same width instead of catching up one frame later.
        let rows = tableView.rows(in: tableView.visibleRect)
        if rows.length > 0 {
            for row in rows.location..<(rows.location + rows.length) {
                cellForRow(row)?.setArtworkHeight(artworkHeight(for: row))
            }
        }
        tableView.layoutSubtreeIfNeeded()
        restore(scrollAnchor: anchor)
        if case .move(_, _, let gap)? = currentDropTarget {
            positionInsertionIndicator(forGap: gap)
        }
    }

    // MARK: - Table data source and delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let cell: SidebarTileCell
        if let reused = tableView.makeView(withIdentifier: Self.tileCellID, owner: nil) as? SidebarTileCell {
            cell = reused
        } else {
            cell = SidebarTileCell(frame: .zero)
            cell.identifier = Self.tileCellID
        }
        configure(cell, at: row)
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rowHeight(for: row)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let row = SidebarRowView(frame: .zero)
        row.compact = compact
        return row
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection else { return }
        let row = tableView.selectedRow
        updateActions(selection: row)
        guard items.indices.contains(row) else { return }
        onSelect?(row)
    }

    private func configure(_ cell: SidebarTileCell, at row: Int) {
        guard items.indices.contains(row) else { return }
        let item = items[row]
        let cover = isCover(at: row)
        // The Electron tile's two spans: its printed pages and the layout that names it. No pixel sizes.
        let label = modelLabels.indices.contains(row) ? modelLabels[row]
            : SidebarSheetLabel(pages: cover ? "Cover" : "Sheet \(row + 1)", name: "")
        let title = label.pages.isEmpty ? (cover ? "Cover" : "Sheet \(row + 1)") : label.pages
        let subtitle = label.name.isEmpty ? nil : label.name
        let accessibilityLabel = subtitle.map { "\(title), \($0)" } ?? title

        var hints: [String] = []
        if isSwappable(at: row) && !cover && !isBusy {
            hints.append("Drag a page half onto the opposite half to swap pages.")
        }
        if isMovable(at: row) && !cover && !isBusy {
            hints.append("Drag to reorder.")
        }
        if isBusy {
            hints.append("Updating.")
        }
        let accessibilityHelp = hints.isEmpty ? "Sheet \(row + 1) of \(items.count)." : hints.joined(separator: " ")

        cell.configure(
            index: row,
            item: item,
            title: title,
            subtitle: subtitle,
            isCover: cover,
            showsPageDivider: isSwappable(at: row) && !cover,
            artworkHeight: artworkHeight(for: row),
            compact: compact,
            accessibilityLabel: accessibilityLabel,
            accessibilityHelp: accessibilityHelp,
            onActivate: { [weak self] in self?.activateTile(at: row, itemID: item.id) }
        )
    }

    // MARK: - Keyboard

    fileprivate func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let keyCode = event.keyCode
        // Letters come from the layout-mapped characters, not the ANSI key code, so ⌘Z / ⇧⌘Z / ⌥⌘S also work
        // on QWERTZ, AZERTY and other non-QWERTY layouts. Function keys keep their key codes.
        let letter = event.charactersIgnoringModifiers?.lowercased()

        if modifiers == [.command, .option] {
            guard let selected = validSelection() else { return true }
            switch keyCode {
            case 126: // Up
                moveSelection(by: -1)
                return true
            case 125: // Down
                moveSelection(by: 1)
                return true
            case 123, 124: // Left, Right
                if canSwap(at: selected) {
                    onSwap?(selected)
                }
                return true
            default:
                if letter == "s" {
                    if canSwap(at: selected) {
                        onSwap?(selected)
                    }
                    return true
                }
                return false
            }
        }

        if modifiers == [.command] {
            if letter == "z" {
                if !isBusy, canUndo {
                    onHistory?("undo")
                }
                return true
            }
            return false
        }

        if modifiers == [.command, .shift] {
            if letter == "z" {
                if !isBusy, canRedo {
                    onHistory?("redo")
                }
                return true
            }
            return false
        }

        guard modifiers.isEmpty || modifiers == [.shift] else { return false }
        // Delete, as the Electron list's Backspace does.
        if modifiers.isEmpty, keyCode == 51 {
            if let selected = validSelection(), canDelete(at: selected) {
                onAction?("delete", selected)
                return true
            }
            return false
        }
        guard !items.isEmpty else {
            switch keyCode {
            case 126, 125, 123, 124, 115, 119, 116, 121:
                return true
            default:
                return false
            }
        }

        let current = validSelection()
        let count = items.count
        let visibleRows = max(1, tableView.rows(in: tableView.visibleRect).length)
        let page = max(1, visibleRows - 1)
        let next: Int
        switch keyCode {
        case 126, 123: // Up, Left
            next = current.map { max(0, $0 - 1) } ?? (count - 1)
        case 125, 124: // Down, Right
            next = current.map { min(count - 1, $0 + 1) } ?? 0
        case 115: // Home
            next = 0
        case 119: // End
            next = count - 1
        case 116: // Page Up
            next = current.map { max(0, $0 - page) } ?? 0
        case 121: // Page Down
            next = current.map { min(count - 1, $0 + page) } ?? 0
        default:
            return false
        }

        if next != current || current == nil {
            selectRowFromKeyboard(next)
        }
        return true
    }

    private func canSwap(at index: Int) -> Bool {
        !isBusy && items.indices.contains(index) && isSwappable(at: index) && !isCover(at: index)
    }

    private func canDelete(at index: Int) -> Bool {
        !isBusy && modelActions.indices.contains(index) && modelActions[index].delete && !isCover(at: index)
    }

    private func canMove(from source: Int, to destination: Int) -> Bool {
        guard !isBusy, items.indices.contains(source), items.indices.contains(destination),
              source != destination, isMovable(at: source), !isCover(at: source) else {
            return false
        }
        let low = min(source, destination)
        let high = max(source, destination)
        for index in low...high {
            guard isMovable(at: index), !isCover(at: index) else { return false }
        }
        return true
    }

    // MARK: - Quick actions

    /// The selected sheet's quick action (the "Spreads" row's buttons, the context menu, the Delete key).
    private func runAction(_ op: String) {
        if op == "add", canStartBook, !isBusy { onAction?(op, 0); return }
        guard !isBusy, let selected = validSelection() else { return }
        let acts = modelActions.indices.contains(selected) ? modelActions[selected] : SidebarSheetActions.none
        let allowed: Bool
        switch op {
        case "add": allowed = acts.add
        case "duplicate": allowed = acts.duplicate
        case "delete": allowed = acts.delete
        case "start": allowed = acts.start
        case "end": allowed = acts.end
        default: allowed = false
        }
        guard allowed else { return }
        onAction?(op, selected)
    }

    /// Moves the selected sheet one row, the ⌥⌘↑/↓ path the Move Up and Move Down buttons share.
    func moveSelection(by direction: Int) {
        guard !isBusy, let selected = validSelection() else { return }
        let destination = selected + direction
        guard items.indices.contains(destination) else { NSSound.beep(); return }
        if canMove(from: selected, to: destination) {
            onMove?(selected, destination)
        } else {
            NSSound.beep()
        }
    }

    @objc private func addButtonPressed() { runAction("add") }
    @objc private func duplicateButtonPressed() { runAction("duplicate") }
    @objc private func deleteButtonPressed() { runAction("delete") }

    @objc private func startMenuPressed() { runAction("start") }
    @objc private func endMenuPressed() { runAction("end") }

    @objc private func changeLayoutChosen(_ sender: NSMenuItem) {
        guard !isBusy, let choice = sender.representedObject as? [String: Any], let row = choice["row"] as? Int,
              let definition = choice["id"] as? String, items.indices.contains(row), !isCover(at: row) else { return }
        onChangeLayout?(row, definition)
    }

    @objc private func upButtonPressed() { moveSelection(by: -1) }
    @objc private func downButtonPressed() { moveSelection(by: 1) }

    // MARK: - Context menu

    /// The sheet's right-click menu, Electron's spread menu in its order: new and duplicate, the moves (up, down,
    /// to the start, to the end) with the page swap, Change Layout with the layouts the sheet can take (the current
    /// one checked), and delete.
    func contextMenu(forRow row: Int) -> NSMenu? {
        guard items.indices.contains(row), !isCover(at: row) else { return nil }
        // A right click selects the row first, as a left click does, so the menu always acts on the sheet
        // under the pointer.
        if tableView.selectedRow != row {
            selectRowFromKeyboard(row)
        }
        let acts = modelActions.indices.contains(row) ? modelActions[row] : SidebarSheetActions.none
        let menu = NSMenu(title: "Spread")
        menu.autoenablesItems = false
        func item(_ title: String, action: Selector, enabled: Bool, keyEquivalent: String = "") {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: keyEquivalent)
            entry.target = self
            entry.isEnabled = enabled
        }
        item("New Spread", action: #selector(addButtonPressed), enabled: !isBusy && acts.add)
        item("Duplicate Spread", action: #selector(duplicateButtonPressed), enabled: !isBusy && acts.duplicate)
        menu.addItem(.separator())
        item("Move Up", action: #selector(upButtonPressed), enabled: !isBusy && acts.up)
        item("Move Down", action: #selector(downButtonPressed), enabled: !isBusy && acts.down)
        item("Move to Start", action: #selector(startMenuPressed), enabled: !isBusy && acts.start)
        item("Move to End", action: #selector(endMenuPressed), enabled: !isBusy && acts.end)
        if canSwap(at: row) {
            item("Swap Pages", action: #selector(swapPagesPressed), enabled: true)
        }
        let layouts = modelLayouts.indices.contains(row) ? modelLayouts[row] : SidebarSheetLayouts.none
        if layouts.choices.count > 1 {
            menu.addItem(.separator())
            let parent = menu.addItem(withTitle: "Change Layout", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "Change Layout")
            submenu.autoenablesItems = false
            for choice in layouts.choices {
                let entry = submenu.addItem(withTitle: choice.label, action: #selector(changeLayoutChosen(_:)), keyEquivalent: "")
                entry.target = self
                entry.isEnabled = !isBusy
                entry.state = choice.id == layouts.current ? .on : .off
                entry.representedObject = ["row": row, "id": choice.id] as [String: Any]
            }
            parent.submenu = submenu
        }
        menu.addItem(.separator())
        item("Delete Spread", action: #selector(deleteButtonPressed), enabled: !isBusy && acts.delete)
        return menu
    }

    @objc private func swapPagesPressed() {
        guard let selected = validSelection(), canSwap(at: selected) else { return }
        onSwap?(selected)
    }

    // MARK: - Drag source

    private func makeDragContext(forRow row: Int) -> DragContext? {
        guard !isBusy, items.indices.contains(row) else { return nil }
        let cover = isCover(at: row)
        let swappable = isSwappable(at: row) && !cover
        let movable = isMovable(at: row) && !cover
        let point = tableView.lastMouseDownPoint
        let artRect = artworkRect(forRow: row)
        let grabSide: SidebarPageSide?
        if swappable, artRect.contains(point) {
            grabSide = point.x < artRect.midX ? .left : .right
        } else {
            grabSide = nil
        }
        guard movable || grabSide != nil else { return nil }
        return DragContext(
            source: row,
            itemID: items[row].id,
            id: id(at: row),
            grabSide: grabSide,
            token: UUID(),
            revision: dragRevision
        )
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let context = makeDragContext(forRow: row) else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(context.token.uuidString, forType: sidebarSheetPasteboardType)
        pendingDrag = context
        return pasteboardItem
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        guard let pending = pendingDrag, pending.revision == dragRevision, !isBusy,
              rowIndexes.contains(pending.source), items.indices.contains(pending.source),
              id(at: pending.source) == pending.id else {
            pendingDrag = nil
            return
        }
        pendingDrag = nil
        activeDrag = pending
        draggingSession = session
        session.animatesToStartingPositionsOnCancelOrFail = true
        currentDropTarget = nil
        if let cell = cellForRow(pending.source) {
            draggingSourceCell = cell
            cell.setDraggingSource(true)
        }
        // Poll the pointer for swap feedback, the drag image and autoscroll (see autoscrollTick).
        dragPointerWindow = window.map { $0.convertPoint(fromScreen: screenPoint) }
        dragImageMode = nil
        edgeEnteredAt = nil
        updateDragImage(atTablePoint: self.tableView.lastMouseDownPoint)
        startAutoscrollTimerIfNeeded()
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // An accepted drop has already cleared activeDrag in commitDrop.
        // Escape and system cancellations (app switch, modal alert) also end the session without an operation;
        // only a real mouse release over the other page swaps.
        // `screenPoint` is where the drag image ended up, not the pointer: use the pointer itself.
        let pointer = window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero
        if operation == [], activeDrag != nil, window != nil, NSApp.currentEvent?.type == .leftMouseUp,
           case .swap(let index, _)? = dropTarget(forWindowPoint: pointer) {
            invalidateDragFeedback(clearActive: true)
            draggingSession = nil
            pendingDrag = nil
            onSwap?(index)
            return
        }
        draggingSession = nil
        pendingDrag = nil
        invalidateDragFeedback(clearActive: true)
    }

    private func isCurrentLocalDrag(_ info: NSDraggingInfo) -> Bool {
        guard let drag = activeDrag, drag.revision == dragRevision, !isBusy,
              items.indices.contains(drag.source),
              id(at: drag.source) == drag.id else {
            return false
        }
        return info.draggingPasteboard.string(forType: sidebarSheetPasteboardType) == drag.token.uuidString
    }

    // MARK: - Drag destination

    private func windowPointInScrollView(_ windowPoint: NSPoint) -> NSPoint? {
        guard window != nil else { return nil }
        return scrollView.convert(windowPoint, from: nil)
    }

    private func dropTarget(forWindowPoint windowPoint: NSPoint) -> SidebarDropTarget? {
        guard let drag = activeDrag, drag.revision == dragRevision, !isBusy,
              items.indices.contains(drag.source),
              id(at: drag.source) == drag.id else {
            return nil
        }
        guard let scrollPoint = windowPointInScrollView(windowPoint), scrollView.bounds.contains(scrollPoint) else {
            return nil
        }

        let tablePoint = tableView.convert(windowPoint, from: nil)
        if let grabbed = drag.grabSide, isSwappable(at: drag.source), !isCover(at: drag.source) {
            let artRect = artworkRect(forRow: drag.source)
            if artRect.contains(tablePoint) {
                let side: SidebarPageSide = tablePoint.x < artRect.midX ? .left : .right
                return side != grabbed ? .swap(index: drag.source, side: side) : nil
            }
        }

        guard isMovable(at: drag.source), !isCover(at: drag.source) else { return nil }
        let gap = insertionGap(atY: tablePoint.y)
        let destination = gap > drag.source ? gap - 1 : gap
        guard destination != drag.source, canMove(from: drag.source, to: destination) else { return nil }
        return .move(source: drag.source, destination: destination, gap: gap)
    }

    private func updateDragFeedback(forWindowPoint windowPoint: NSPoint) -> NSDragOperation {
        guard let drag = activeDrag, drag.revision == dragRevision, !isBusy,
              items.indices.contains(drag.source),
              id(at: drag.source) == drag.id else {
            clearDropFeedback()
            stopAutoscrollTimer()
            return []
        }
        dragPointerWindow = windowPoint
        guard let scrollPoint = windowPointInScrollView(windowPoint), scrollView.bounds.contains(scrollPoint) else {
            clearDropFeedback()
            stopAutoscrollTimer()
            return []
        }

        let target = dropTarget(forWindowPoint: windowPoint)
        applyDropFeedback(target)
        startAutoscrollTimerIfNeeded()
        return target == nil ? [] : .move
    }

    private func applyDropFeedback(_ target: SidebarDropTarget?) {
        if currentDropTarget == target {
            if case .move(_, _, let gap)? = target {
                positionInsertionIndicator(forGap: gap)
            }
            return
        }
        highlightedSwapCell?.setSwapSide(nil)
        highlightedSwapCell = nil
        insertionIndicator.isHidden = true
        currentDropTarget = target

        switch target {
        case .swap(let index, let side)?:
            if let cell = cellForRow(index) {
                cell.setSwapSide(side)
                highlightedSwapCell = cell
            }
        case .move(_, _, let gap)?:
            positionInsertionIndicator(forGap: gap)
        case nil:
            break
        }
    }

    private func clearDropFeedback() {
        highlightedSwapCell?.setSwapSide(nil)
        highlightedSwapCell = nil
        insertionIndicator.isHidden = true
        currentDropTarget = nil
    }

    private func invalidateDragFeedback(clearActive: Bool) {
        stopAutoscrollTimer()
        clearDropFeedback()
        draggingSourceCell?.setDraggingSource(false)
        draggingSourceCell = nil
        dragPointerWindow = nil
        if clearActive {
            activeDrag = nil
        }
    }

    // The scroll view, not the table, is the drop destination (see configureTable), so there are no
    // validateDrop/acceptDrop data-source methods here: SidebarScrollView forwards drags to commitDrop.

    private func commitDrop(_ info: NSDraggingInfo) -> Bool {
        guard isCurrentLocalDrag(info) else {
            invalidateDragFeedback(clearActive: true)
            return false
        }
        let target = dropTarget(forWindowPoint: info.draggingLocation)
        invalidateDragFeedback(clearActive: true)
        pendingDrag = nil
        switch target {
        case .move(let source, let destination, _)?:
            onMove?(source, destination)
            return true
        case .swap(let index, _)?:
            onSwap?(index)
            return true
        case nil:
            return false
        }
    }

    fileprivate func destinationDraggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        destinationDraggingUpdated(info)
    }

    fileprivate func destinationDraggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        guard isCurrentLocalDrag(info) else {
            clearDropFeedback()
            stopAutoscrollTimer()
            return []
        }
        return updateDragFeedback(forWindowPoint: info.draggingLocation)
    }

    fileprivate func destinationDraggingExited() {
        clearDropFeedback()
        stopAutoscrollTimer()
        dragPointerWindow = nil
    }

    fileprivate func destinationPrepare(_ info: NSDraggingInfo) -> Bool {
        guard isCurrentLocalDrag(info) else { return false }
        return dropTarget(forWindowPoint: info.draggingLocation) != nil
    }

    fileprivate func destinationPerform(_ info: NSDraggingInfo) -> Bool {
        commitDrop(info)
    }

    fileprivate func destinationDragEnded() {
        // AppKit ends the destination before the source. Keep activeDrag: the source's endedAt still has to
        // decide whether a release over the source's opposite page is a swap, and clears everything after.
        invalidateDragFeedback(clearActive: false)
    }

    // MARK: - Edge autoscroll

    private var edgeEnteredAt: TimeInterval?

    // MARK: - Drag image: one page over the source spread, the whole spread elsewhere

    private enum DragImageMode { case page, spread }
    private var dragImageMode: DragImageMode?

    /// Over its own thumbnail a page drag shows the grabbed page (it can only swap there); anywhere else it shows
    /// the spread it would move. The image keeps the point under the pointer that was grabbed.
    private func updateDragImage(atTablePoint point: NSPoint) {
        guard let drag = activeDrag, let session = draggingSession, items.indices.contains(drag.source),
              let image = SidebarThumbnailStore.shared.cachedImage(for: items[drag.source].id) else { return }
        let art = artworkRect(forRow: drag.source)
        let mode: DragImageMode = drag.grabSide != nil && art.contains(point) ? .page : .spread
        guard mode != dragImageMode else { return }
        dragImageMode = mode
        let grab = tableView.lastMouseDownPoint
        var rect = art
        var contents: CGImage? = image
        if mode == .page, let side = drag.grabSide {
            rect = NSRect(x: side == .left ? art.minX : art.midX, y: art.minY, width: art.width / 2, height: art.height)
            let half = image.width / 2
            contents = image.cropping(to: CGRect(x: side == .left ? 0 : half, y: 0, width: half, height: image.height))
        }
        guard let contents else { return }
        // The grabbed point stays under the pointer: offset the image by how far the pointer moved.
        let frame = rect.offsetBy(dx: point.x - grab.x, dy: point.y - grab.y)
        let picture = NSImage(cgImage: contents, size: frame.size)
        session.enumerateDraggingItems(options: [], for: tableView, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, _ in
            item.setDraggingFrame(frame, contents: picture)
        }
    }

    private func startAutoscrollTimerIfNeeded() {
        guard autoscrollTimer == nil else { return }
        lastAutoscrollTime = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60.0, target: self, selector: #selector(autoscrollTick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        autoscrollTimer = timer
    }

    private func stopAutoscrollTimer() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
    }

    @objc private func autoscrollTick() {
        guard let drag = activeDrag, drag.revision == dragRevision, !isBusy, let window = window else {
            stopAutoscrollTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let deltaTime = CGFloat(min(0.05, max(0.001, now - lastAutoscrollTime)))
        lastAutoscrollTime = now

        // Ask the window for the live pointer rather than relying only on drag updates,
        // which stop arriving when the pointer is held still at an edge.
        let windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        dragPointerWindow = windowPoint
        let scrollPoint = scrollView.convert(windowPoint, from: nil)
        guard scrollView.bounds.contains(scrollPoint) else {
            clearDropFeedback()
            return
        }
        let polled = dropTarget(forWindowPoint: windowPoint)
        if case .swap? = polled {
            applyDropFeedback(polled)
        } else if case .swap? = currentDropTarget {
            // Left the opposite page: drop the highlight; the scroll view's drag updates resume move feedback.
            applyDropFeedback(polled)
        }

        updateDragImage(atTablePoint: tableView.convert(windowPoint, from: nil))
        let bounds = scrollView.bounds
        let edge = min(28, bounds.height / 4)
        let distanceFromTop = scrollView.isFlipped ? scrollPoint.y - bounds.minY : bounds.maxY - scrollPoint.y
        let distanceFromBottom = scrollView.isFlipped ? bounds.maxY - scrollPoint.y : scrollPoint.y - bounds.minY
        var direction: CGFloat = 0
        var strength: CGFloat = 0
        if distanceFromTop < edge {
            direction = -1
            strength = min(1, max(0, (edge - distanceFromTop) / edge))
        } else if distanceFromBottom < edge {
            direction = 1
            strength = min(1, max(0, (edge - distanceFromBottom) / edge))
        }
        // Hovering the source's own artwork is a page swap in progress: never scroll it away.
        let overSource = artworkRect(forRow: drag.source).contains(tableView.convert(windowPoint, from: nil))
        guard direction != 0, strength > 0, !overSource else {
            edgeEnteredAt = nil
            return
        }
        // Only scroll after resting in the edge zone briefly, then ramp up, so passing near an edge does nothing.
        let entered = edgeEnteredAt ?? now
        edgeEnteredAt = entered
        let ramp = min(1, max(0, (now - entered - 0.35) / 0.4))
        guard ramp > 0 else { return }

        let clipView = scrollView.contentView
        let maxY = max(0, tableView.frame.height - clipView.bounds.height)
        let origin = clipView.bounds.origin
        let newY = min(max(0, origin.y + direction * strength * CGFloat(ramp) * 600 * deltaTime), maxY)
        guard abs(newY - origin.y) > 0.01 else { return }
        clipView.scroll(to: NSPoint(x: origin.x, y: newY))
        scrollView.reflectScrolledClipView(clipView)
        applyDropFeedback(dropTarget(forWindowPoint: windowPoint))
    }
}

// MARK: - Native table and scroll view

@MainActor
private final class SidebarTableView: NSTableView {
    weak var sidebarOwner: ThumbnailSidebar?
    var lastMouseDownPoint: NSPoint = .zero

    /// A width change that still needs the row heights recached; consumed by `layout` below.
    private var widthChangedSinceLayout = false

    override var acceptsFirstResponder: Bool { true }

    /// The sheet's context menu, built by the sidebar for the row under the pointer.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let owner = sidebarOwner else { return nil }
        return owner.contextMenu(forRow: row)
    }

    override func mouseDown(with event: NSEvent) {
        lastMouseDownPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if sidebarOwner?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func layout() {
        super.layout()
        guard widthChangedSinceLayout else { return }
        widthChangedSinceLayout = false
        // The tile for the new width has run and no delegate callback is in flight here, so the
        // recache is a top-level table operation, not a re-entrant one.
        sidebarOwner?.tableWidthDidChange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            // A live divider drag re-frames the table on every mouse-moved event. The heights and the
            // scroll anchor have to be reapplied in this very layout pass, the one AppKit is about to
            // draw: deferring them by one runloop turn paints the new width with the old heights and
            // the list wobbles behind the divider for the whole drag.
            widthChangedSinceLayout = true
            needsLayout = true
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { refreshVisibleRowViews() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { refreshVisibleRowViews() }
        return resigned
    }

    private func refreshVisibleRowViews() {
        let rows = rows(in: visibleRect)
        guard rows.length > 0 else { return }
        for row in rows.location..<(rows.location + rows.length) {
            rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
        }
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        sidebarOwner?.destinationDraggingExited()
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // NSTableView and NSScrollView don't implement draggingEnded:, so calling super throws.
        sidebarOwner?.destinationDragEnded()
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        super.draggingUpdated(sender)
    }

    override func wantsPeriodicDraggingUpdates() -> Bool {
        true
    }
}

@MainActor
private final class SidebarScrollView: NSScrollView {
    weak var sidebarOwner: ThumbnailSidebar?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        contentView.drawsBackground = false
        borderType = .noBorder
        automaticallyAdjustsContentInsets = false
        verticalScrollElasticity = .allowed
        horizontalScrollElasticity = .none
        registerForDraggedTypes([sidebarSheetPasteboardType])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sidebarOwner?.destinationDraggingEntered(sender) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sidebarOwner?.destinationDraggingUpdated(sender) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        sidebarOwner?.destinationDraggingExited()
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        sidebarOwner?.destinationPrepare(sender) ?? false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        sidebarOwner?.destinationPerform(sender) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        sidebarOwner?.destinationDragEnded()
        super.concludeDragOperation(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        // NSTableView and NSScrollView don't implement draggingEnded:, so calling super throws.
        sidebarOwner?.destinationDragEnded()
    }

    override func wantsPeriodicDraggingUpdates() -> Bool {
        true
    }
}

@MainActor
private final class SidebarInsertionIndicator: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(false)
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        layer?.cornerRadius = 1.5
        layer?.shadowColor = NSColor.controlAccentColor.cgColor
        layer?.shadowOpacity = 0.4
        layer?.shadowRadius = 3
        layer?.shadowOffset = .zero
    }
}

// MARK: - Row, cell and thumbnail drawing

@MainActor
private final class SidebarRowView: NSTableRowView {
    private var hovered = false
    private var hoverTrackingArea: NSTrackingArea?
    /// The rail's rows are 72 pt wide: the selection ring hugs the artwork more closely there.
    var compact = false

    /// The selection is a light wash of the accent colour, so the tile's text stays dark on it instead of turning
    /// white as a table row's text does on a solid selection; the cell marks the selected row's page number with
    /// the accent colour instead (`SidebarTileCell.rowSelectionChanged`).
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    override var isSelected: Bool {
        didSet {
            guard oldValue != isSelected else { return }
            for case let cell as SidebarTileCell in subviews { cell.rowSelectionChanged(isSelected) }
        }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? SidebarTileCell)?.rowSelectionChanged(isSelected)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var selectionRect: NSRect {
        bounds.insetBy(dx: compact ? 3 : 6, dy: 1)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: selectionRect, xRadius: 7, yRadius: 7).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let rowViewPath = NSBezierPath(roundedRect: selectionRect, xRadius: 7, yRadius: 7)
        let emphatic = isEmphasized && (window?.isKeyWindow ?? false)
        NSColor.controlAccentColor.withAlphaComponent(emphatic ? 0.20 : 0.12).setFill()
        rowViewPath.fill()

        let table = hostTableView
        let focused = (table?.window?.firstResponder as? NSView) === table
        NSColor.controlAccentColor.withAlphaComponent(focused ? 0.85 : 0.38).setStroke()
        rowViewPath.lineWidth = focused ? 1.5 : 1.0
        rowViewPath.stroke()
    }

    private var hostTableView: NSTableView? {
        var view = superview
        while let current = view {
            if let table = current as? NSTableView { return table }
            view = current.superview
        }
        return nil
    }
}

@MainActor
private final class SidebarTileCell: NSTableCellView {
    private let thumbnailView = SidebarThumbnailView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let labelStack = NSStackView()
    private var thumbnailHeightConstraint: NSLayoutConstraint!
    private var thumbnailLeading: NSLayoutConstraint!
    private var thumbnailTrailing: NSLayoutConstraint!
    /// The label row below the artwork; a hidden label stack still constrains, so the rail drops these.
    private var labelConstraints: [NSLayoutConstraint] = []
    private var itemID: UUID?
    private var onActivate: (() -> Void)?
    private var rowSelected = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCell()
    }

    /// The selected row, like Electron's: the page number in the accent colour and the name in the normal dark text,
    /// on the light selection. Unselected, the number is the primary text and the name the secondary.
    func rowSelectionChanged(_ selected: Bool) {
        rowSelected = selected
        applyTextColors()
    }

    private func applyTextColors() {
        titleLabel.textColor = rowSelected ? .controlAccentColor : .labelColor
        subtitleLabel.textColor = rowSelected ? .labelColor : .secondaryLabelColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTextColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureCell() {
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnailView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byClipping
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.usesSingleLineMode = true
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        labelStack.translatesAutoresizingMaskIntoConstraints = false
        labelStack.orientation = .horizontal
        labelStack.alignment = .centerY
        labelStack.spacing = 5
        labelStack.addArrangedSubview(titleLabel)
        labelStack.addArrangedSubview(subtitleLabel)
        addSubview(labelStack)

        thumbnailHeightConstraint = thumbnailView.heightAnchor.constraint(equalToConstant: 120)
        thumbnailLeading = thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14)
        thumbnailTrailing = thumbnailView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            thumbnailLeading,
            thumbnailTrailing,
            thumbnailHeightConstraint,
        ])
        labelConstraints = [
            labelStack.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 4),
            labelStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            labelStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            labelStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -7)
        ]
        NSLayoutConstraint.activate(labelConstraints)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    func configure(index: Int, item: SheetItem, title: String, subtitle: String?, isCover: Bool,
                   showsPageDivider: Bool, artworkHeight: CGFloat, compact: Bool, accessibilityLabel: String,
                   accessibilityHelp: String, onActivate: @escaping () -> Void) {
        itemID = item.id
        self.onActivate = onActivate
        setArtworkHeight(artworkHeight)
        let inset: CGFloat = compact ? 8 : 14
        if thumbnailLeading.constant != inset {
            thumbnailLeading.constant = inset
            thumbnailTrailing.constant = -inset
        }
        labelStack.isHidden = compact
        if labelConstraints.first?.isActive == compact {
            if compact { NSLayoutConstraint.deactivate(labelConstraints) } else { NSLayoutConstraint.activate(labelConstraints) }
        }
        thumbnailView.cornerRadius = compact ? 3 : 7

        thumbnailView.image = nil
        thumbnailView.loadState = .loading
        thumbnailView.isCover = isCover
        thumbnailView.showsPageDivider = showsPageDivider
        thumbnailView.swapSide = nil
        thumbnailView.isDraggingSource = false

        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = (subtitle ?? "").isEmpty
        applyTextColors()

        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityHelp(accessibilityHelp)
        setAccessibilityIdentifier("sidebar.sheet.\(index)")
        // The rail has no labels: there the tooltip names the sheet.
        toolTip = compact ? title : nil

        let failureState: SidebarThumbnailView.LoadState = item.isReadable ? .failed : .loading
        if let cached = SidebarThumbnailStore.shared.cachedImage(for: item.id) {
            thumbnailView.image = cached
            thumbnailView.loadState = .loaded
        } else if SidebarThumbnailStore.shared.hasFailed(item.id) {
            thumbnailView.loadState = failureState
        } else {
            SidebarThumbnailStore.shared.blankedTiles += 1
            SidebarThumbnailStore.shared.request(item: item) { [weak self] image in
                guard let self, self.itemID == item.id else { return }
                self.thumbnailView.image = image
                self.thumbnailView.loadState = image == nil ? failureState : .loaded
            }
        }
    }

    func setArtworkHeight(_ height: CGFloat) {
        if abs(thumbnailHeightConstraint.constant - height) > 0.01 {
            thumbnailHeightConstraint.constant = height
        }
    }

    func setSwapSide(_ side: SidebarPageSide?) {
        thumbnailView.swapSide = side
    }

    func setDraggingSource(_ dragging: Bool) {
        thumbnailView.isDraggingSource = dragging
    }

    override func accessibilityPerformPress() -> Bool {
        onActivate?()
        return true
    }
}

@MainActor
private final class SidebarThumbnailView: NSView {
    enum LoadState {
        case loading
        case loaded
        case failed
    }

    var image: CGImage? {
        didSet { needsDisplay = true }
    }
    var loadState: LoadState = .loading {
        didSet { if oldValue != loadState { needsDisplay = true } }
    }
    var isCover = false {
        didSet { if oldValue != isCover { needsDisplay = true } }
    }
    var showsPageDivider = false {
        didSet { if oldValue != showsPageDivider { needsDisplay = true } }
    }
    var swapSide: SidebarPageSide? {
        didSet { if oldValue != swapSide { needsDisplay = true } }
    }
    var isDraggingSource = false {
        didSet { if oldValue != isDraggingSource { needsDisplay = true } }
    }
    /// The card's corner radius: the rail's small thumbnails use a tighter one, like a page's corner.
    var cornerRadius: CGFloat = 7 {
        didSet { if oldValue != cornerRadius { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        guard cardRect.width > 2, cardRect.height > 2 else { return }
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: cornerRadius, yRadius: cornerRadius)

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        NSColor.controlBackgroundColor.setFill()
        cardPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        cardPath.addClip()

        if let image {
            let imageSize = NSSize(width: image.width, height: image.height)
            let target = aspectFitRect(for: imageSize, in: cardRect)
            let nsImage = NSImage(cgImage: image, size: imageSize)
            nsImage.draw(in: target, from: .zero, operation: .sourceOver,
                         fraction: isDraggingSource ? 0.5 : 1.0,
                         respectFlipped: true,
                         hints: [.interpolation: NSImageInterpolation.high])
        } else {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.10).setFill()
            cardRect.fill()
            let symbolName: String
            if loadState == .failed {
                symbolName = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil) != nil
                    ? "exclamationmark.triangle" : "exclamationmark.circle"
            } else {
                symbolName = "photo.on.rectangle.angled"
            }
            let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
            if let icon {
                drawSymbol(icon, pointSize: 24, weight: .regular, color: .tertiaryLabelColor,
                           in: NSRect(x: cardRect.midX - 22, y: cardRect.midY - 22, width: 44, height: 44))
            }
        }

        if showsPageDivider {
            let seam = NSBezierPath()
            seam.move(to: NSPoint(x: cardRect.midX, y: cardRect.minY))
            seam.line(to: NSPoint(x: cardRect.midX, y: cardRect.maxY))
            seam.lineWidth = 1
            NSColor.black.withAlphaComponent(0.14).setStroke()
            seam.stroke()
            let highlight = NSBezierPath()
            highlight.move(to: NSPoint(x: cardRect.midX + 1, y: cardRect.minY))
            highlight.line(to: NSPoint(x: cardRect.midX + 1, y: cardRect.maxY))
            highlight.lineWidth = 1
            NSColor.white.withAlphaComponent(0.18).setStroke()
            highlight.stroke()
        }

        if let swapSide {
            let half = NSRect(x: swapSide == .left ? cardRect.minX : cardRect.midX,
                              y: cardRect.minY,
                              width: cardRect.width / 2,
                              height: cardRect.height)
            NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
            half.fill()
            let border = NSBezierPath(roundedRect: half.insetBy(dx: 2.5, dy: 2.5), xRadius: 5, yRadius: 5)
            border.lineWidth = 2.5
            NSColor.controlAccentColor.setStroke()
            border.stroke()

            let diameter: CGFloat = 24
            let circleRect = NSRect(x: half.midX - diameter / 2, y: half.midY - diameter / 2,
                                    width: diameter, height: diameter)
            NSColor.controlBackgroundColor.withAlphaComponent(0.95).setFill()
            NSBezierPath(ovalIn: circleRect).fill()
            if let icon = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil) {
                drawSymbol(icon, pointSize: 11, weight: .semibold, color: .controlAccentColor,
                           in: circleRect.insetBy(dx: 4, dy: 4))
            }
        }

        NSGraphicsContext.restoreGraphicsState()

        if isCover {
            NSGraphicsContext.saveGraphicsState()
            cardPath.addClip()
            let text = "COVER" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let textSize = text.size(withAttributes: attributes)
            let badgeRect = NSRect(x: cardRect.minX + 5, y: cardRect.minY + 5,
                                   width: ceil(textSize.width) + 10, height: ceil(textSize.height) + 4)
            NSColor.black.withAlphaComponent(0.58).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4).fill()
            text.draw(at: NSPoint(x: badgeRect.minX + 5, y: badgeRect.minY + 2), withAttributes: attributes)
            NSGraphicsContext.restoreGraphicsState()
        }

        NSColor.labelColor.withAlphaComponent(0.14).setStroke()
        cardPath.lineWidth = 1
        cardPath.stroke()
    }

    private func aspectFitRect(for size: NSSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let scaled = NSSize(width: size.width * scale, height: size.height * scale)
        return NSRect(x: rect.midX - scaled.width / 2, y: rect.midY - scaled.height / 2,
                      width: scaled.width, height: scaled.height)
    }

    private func drawSymbol(_ symbol: NSImage, pointSize: CGFloat, weight: NSFont.Weight,
                            color: NSColor, in rect: NSRect) {
        let base = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let palette = NSImage.SymbolConfiguration(paletteColors: [color])
        let configuration = base.applying(palette)
        guard let image = symbol.withSymbolConfiguration(configuration) else { return }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let target = aspectFitRect(for: size, in: rect)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
    }
}
