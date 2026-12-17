import AppKit
import Foundation
import ImageIO

private let sidebarSheetPasteboardType = NSPasteboard.PasteboardType("dev.imageflow.sidebar-sheet")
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
        label: "dev.imageflow.sidebar.thumbnails",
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

    /// Returns immediately for cached or failed items. Otherwise calls `completion`
    /// on the main actor, once per request, when the decode finishes.
    func request(item: SheetItem, completion: @escaping (CGImage?) -> Void) {
        let id = item.id
        if let image = cachedImage(for: id) {
            completion(image)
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
        let url = item.url
        let maxPixelSize = sidebarThumbnailMaxPixelSize
        decodeQueue.async { [weak self] in
            let image = sidebarDecodeThumbnail(url: url, maxPixelSize: maxPixelSize)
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

/// Native AppKit thumbnail sidebar for the CEF spike.
///
/// The view owns only its list, drag mostly within itself and its header. Splitting,
/// hiding and document mutations belong to the parent, which receives callbacks and
/// supplies fresh state through `update`.
@MainActor
final class ThumbnailSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((Int) -> Void)?
    /// Source and final destination sheet indices, including the cover.
    var onMove: ((Int, Int) -> Void)?
    /// Index of the sheet whose facing pages should be swapped.
    var onSwap: ((Int) -> Void)?
    /// Receives "undo" or "redo".
    var onHistory: ((String) -> Void)?

    private static let tileCellID = NSUserInterfaceItemIdentifier("ThumbnailSidebar.TileCell")

    private let backgroundView = NSVisualEffectView()
    private let headerView = NSView()
    private let titleLabel = NSTextField(labelWithString: "Sheets")
    private let countLabel = NSTextField(labelWithString: "· 0")
    private let busyIndicator = NSProgressIndicator()
    private var busyIndicatorWidthConstraint: NSLayoutConstraint!
    private let undoButton = NSButton()
    private let redoButton = NSButton()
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
    private var isBusy = false
    private var canUndo = false
    private var canRedo = false

    private var isSyncingSelection = false
    private var lastSyncedSelection = -1
    private var dragRevision = 0
    private var lastLayoutWidth: CGFloat = 0

    private struct DragContext {
        let source: Int
        let itemID: UUID
        let id: String
        let grabSide: SidebarPageSide?
        let token: UUID
        let revision: Int
    }

    private var pendingDrag: DragContext?
    private var activeDrag: DragContext?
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

        headerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byClipping
        titleLabel.usesSingleLineMode = true
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setAccessibilityLabel("Sheets")
        headerView.addSubview(titleLabel)

        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byClipping
        countLabel.usesSingleLineMode = true
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerView.addSubview(countLabel)

        busyIndicator.translatesAutoresizingMaskIntoConstraints = false
        busyIndicator.style = .spinning
        busyIndicator.controlSize = .small
        busyIndicator.isDisplayedWhenStopped = false
        busyIndicator.setAccessibilityLabel("Updating sheets")
        headerView.addSubview(busyIndicator)

        configureHeaderButton(
            undoButton,
            symbolName: "arrow.uturn.backward",
            fallbackTitle: "Undo",
            label: "Undo",
            help: "Undo the last edit (⌘Z)",
            action: #selector(undoButtonPressed)
        )
        configureHeaderButton(
            redoButton,
            symbolName: "arrow.uturn.forward",
            fallbackTitle: "Redo",
            label: "Redo",
            help: "Redo the next edit (⇧⌘Z)",
            action: #selector(redoButtonPressed)
        )
        headerView.addSubview(undoButton)
        headerView.addSubview(redoButton)

        headerSeparator.translatesAutoresizingMaskIntoConstraints = false
        headerSeparator.boxType = .separator
        addSubview(headerSeparator)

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
        let countTrailing = countLabel.trailingAnchor.constraint(lessThanOrEqualTo: busyIndicator.leadingAnchor, constant: -4)
        countTrailing.priority = .defaultHigh

        NSLayoutConstraint.activate([
            backgroundView.topAnchor.constraint(equalTo: topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
            backgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerView.topAnchor.constraint(equalTo: topAnchor),
            headerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerView.heightAnchor.constraint(equalToConstant: 40),

            titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            countLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            countTrailing,

            redoButton.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -8),
            redoButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            undoButton.trailingAnchor.constraint(equalTo: redoButton.leadingAnchor, constant: -2),
            undoButton.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            busyIndicator.trailingAnchor.constraint(equalTo: undoButton.leadingAnchor, constant: -4),
            busyIndicator.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
            busyIndicatorWidthConstraint,
            busyIndicator.heightAnchor.constraint(equalToConstant: 16),

            headerSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            headerSeparator.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerSeparator.trailingAnchor.constraint(equalTo: trailingAnchor),
            headerSeparator.heightAnchor.constraint(equalToConstant: 1),

            scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16)
        ])

        updateHeader()
        updateEmptyState()
    }

    private func configureHeaderButton(_ button: NSButton, symbolName: String, fallbackTitle: String,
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
        button.toolTip = label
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
        column.minWidth = 100
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        scrollView.registerForDraggedTypes([sidebarSheetPasteboardType])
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

    func update(items: [SheetItem], ids: [String], selection: Int, movable: [Bool], swappable: [Bool],
                busy: Bool, canUndo: Bool, canRedo: Bool) {
        let newItemIDs = items.map(\.id)
        // Rows are the spreads. New artwork for a spread (a fresh SheetItem after a preview refresh) only
        // redraws that tile; it must not cancel a drag, or every drag during a background refresh does nothing.
        let rowsChanged = ids != modelIDs || movable != modelMovable || swappable != modelSwappable ||
            items.count != modelItemIDs.count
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
        self.isBusy = busy
        self.canUndo = canUndo
        self.canRedo = canRedo

        updateHeader()
        if busyChanged {
            refreshVisibleCells()
        }

        let desiredSelection = items.indices.contains(selection) ? selection : -1
        if rowsChanged && ids != previousIDs && ids.count == previousIDs.count && Set(ids) == Set(previousIDs)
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

    private func updateHeader() {
        countLabel.stringValue = "· \(items.count)"
        busyIndicator.isHidden = !isBusy
        busyIndicatorWidthConstraint.constant = isBusy ? 16 : 0
        if isBusy {
            busyIndicator.startAnimation(nil)
        } else {
            busyIndicator.stopAnimation(nil)
        }
        undoButton.isEnabled = canUndo && !isBusy
        redoButton.isEnabled = canRedo && !isBusy
        undoButton.toolTip = canUndo && !isBusy ? "Undo (⌘Z)" : "Nothing to Undo"
        redoButton.toolTip = canRedo && !isBusy ? "Redo (⇧⌘Z)" : "Nothing to Redo"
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
        let width = max(48, (tableView.bounds.width > 0 ? tableView.bounds.width : max(bounds.width, 220)) - 28)
        return min(max((width / ratio).rounded(), 78), 192)
    }

    private func rowHeight(for index: Int) -> CGFloat {
        artworkHeight(for: index) + 35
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
            x: rowRect.minX + 14,
            y: rowRect.minY + 6,
            width: max(0, rowRect.width - 28),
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
        let width = max(0, scrollRectInSelf.width - 24)
        let visible = pointInSelf.y >= scrollRectInSelf.minY - 1 && pointInSelf.y <= scrollRectInSelf.maxY + 1
        insertionIndicator.isHidden = !visible
        insertionIndicator.frame = NSRect(
            x: scrollRectInSelf.minX + 12,
            y: pointInSelf.y - 1.5,
            width: width,
            height: 3
        )
    }

    fileprivate func tableWidthDidChange() {
        let width = tableView.bounds.width
        guard !items.isEmpty else {
            lastLayoutWidth = width
            return
        }
        guard abs(width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = width

        let clipView = scrollView.contentView
        let oldOrigin = clipView.bounds.origin
        tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<items.count))
        tableView.layoutSubtreeIfNeeded()
        let maxY = max(0, tableView.frame.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: oldOrigin.x, y: min(max(0, oldOrigin.y), maxY)))
        scrollView.reflectScrolledClipView(clipView)

        let rows = tableView.rows(in: tableView.visibleRect)
        if rows.length > 0 {
            for row in rows.location..<(rows.location + rows.length) {
                cellForRow(row)?.setArtworkHeight(artworkHeight(for: row))
            }
        }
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
        SidebarRowView(frame: .zero)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection else { return }
        let row = tableView.selectedRow
        guard items.indices.contains(row) else { return }
        onSelect?(row)
    }

    private func configure(_ cell: SidebarTileCell, at row: Int) {
        guard items.indices.contains(row) else { return }
        let item = items[row]
        let cover = isCover(at: row)
        let title = cover ? "Cover" : "Sheet \(row + 1)"
        let width = Int(item.pixelSize.width.rounded())
        let height = Int(item.pixelSize.height.rounded())
        let subtitle: String?
        if width > 0, height > 0 {
            subtitle = "\(width) × \(height)"
        } else {
            let name = item.url.lastPathComponent
            subtitle = name.isEmpty ? nil : name
        }
        let dimensionsText = width > 0 && height > 0 ? "\(width) by \(height) points" : (subtitle ?? "")
        let accessibilityLabel = dimensionsText.isEmpty ? title : "\(title), \(dimensionsText)"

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
            accessibilityLabel: accessibilityLabel,
            accessibilityHelp: accessibilityHelp,
            onActivate: { [weak self] in self?.activateTile(at: row, itemID: item.id) }
        )
    }

    // MARK: - Keyboard

    fileprivate func handleKeyDown(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let keyCode = event.keyCode

        if modifiers == [.command, .option] {
            guard let selected = validSelection() else { return true }
            switch keyCode {
            case 126: // Up
                if !isBusy, canMove(from: selected, to: selected - 1) {
                    onMove?(selected, selected - 1)
                }
                return true
            case 125: // Down
                if !isBusy, canMove(from: selected, to: selected + 1) {
                    onMove?(selected, selected + 1)
                }
                return true
            case 123, 124, 1: // Left, Right, S
                if canSwap(at: selected) {
                    onSwap?(selected)
                }
                return true
            default:
                return false
            }
        }

        if modifiers == [.command] {
            if keyCode == 6 { // Z
                if !isBusy, canUndo {
                    onHistory?("undo")
                }
                return true
            }
            return false
        }

        if modifiers == [.command, .shift] {
            if keyCode == 6 { // Shift-Z
                if !isBusy, canRedo {
                    onHistory?("redo")
                }
                return true
            }
            return false
        }

        guard modifiers.isEmpty || modifiers == [.shift] else { return false }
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

    @objc private func undoButtonPressed() {
        guard !isBusy, canUndo else { return }
        onHistory?("undo")
    }

    @objc private func redoButtonPressed() {
        guard !isBusy, canRedo else { return }
        onHistory?("redo")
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
        // Escape also ends the session without an operation; only a mouse release over the other page swaps.
        // `screenPoint` is where the drag image ended up, not the pointer: use the pointer itself.
        let pointer = window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero
        if operation == [], activeDrag != nil, window != nil, NSApp.currentEvent?.type != .keyDown,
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

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard isCurrentLocalDrag(info) else {
            clearDropFeedback()
            stopAutoscrollTimer()
            return []
        }
        let operation = updateDragFeedback(forWindowPoint: info.draggingLocation)
        guard operation != [], let target = currentDropTarget else { return [] }
        switch target {
        case .move(_, _, let gap):
            tableView.setDropRow(gap, dropOperation: .above)
        case .swap(let index, _):
            tableView.setDropRow(index, dropOperation: .on)
        }
        return operation
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        commitDrop(info)
    }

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
            // Left the opposite page: drop the highlight; validateDrop resumes move feedback.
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

    private var pendingWidthNotification = false

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        lastMouseDownPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if sidebarOwner?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged, !pendingWidthNotification {
            pendingWidthNotification = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingWidthNotification = false
                self.sidebarOwner?.tableWidthDidChange()
            }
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
        bounds.insetBy(dx: 6, dy: 1)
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
    private var itemID: UUID?
    private var onActivate: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCell()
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
        NSLayoutConstraint.activate([
            thumbnailView.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            thumbnailView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            thumbnailHeightConstraint,
            labelStack.topAnchor.constraint(equalTo: thumbnailView.bottomAnchor, constant: 4),
            labelStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            labelStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            labelStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -7)
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    func configure(index: Int, item: SheetItem, title: String, subtitle: String?, isCover: Bool,
                   showsPageDivider: Bool, artworkHeight: CGFloat, accessibilityLabel: String,
                   accessibilityHelp: String, onActivate: @escaping () -> Void) {
        itemID = item.id
        self.onActivate = onActivate
        setArtworkHeight(artworkHeight)

        thumbnailView.image = nil
        thumbnailView.loadState = .loading
        thumbnailView.isCover = isCover
        thumbnailView.showsPageDivider = showsPageDivider
        thumbnailView.swapSide = nil
        thumbnailView.isDraggingSource = false

        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = (subtitle ?? "").isEmpty

        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityHelp(accessibilityHelp)
        setAccessibilityIdentifier("sidebar.sheet.\(index)")
        if let subtitle, !subtitle.isEmpty {
            toolTip = "\(title), \(subtitle)\n\(item.url.path)"
        } else {
            toolTip = "\(title)\n\(item.url.path)"
        }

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

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let cardRect = bounds.insetBy(dx: 1, dy: 1)
        guard cardRect.width > 2, cardRect.height > 2 else { return }
        let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 7, yRadius: 7)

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
