import AppKit
import ImageFlowUI
import QuartzCore
import SwiftUI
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
public final class SidebarThumbnailStore {
    /// Tiles configured without decoded artwork, cumulative (tests check it does not grow when previews are replaced).
    public var blankedTiles = 0
    public static let shared = SidebarThumbnailStore()

    private let decodeQueue = DispatchQueue(
        label: "ch.wirhabenzeit.imageflow.sidebar.thumbnails",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let maxEntries: Int
    private let maxCost: Int

    private var images: [UUID: CGImage] = [:]
    private var costs: [UUID: Int] = [:]
    private var recency: [UUID] = []
    private var totalCost = 0
    private var inFlight = Set<UUID>()
    private var waiters: [UUID: [(CGImage?) -> Void]] = [:]
    private var failed = Set<UUID>()
    private var memoryPressure: MemoryPressureWatch?

    init(maxEntries: Int = 128, maxCost: Int = 48 * 1024 * 1024) {
        (self.maxEntries, self.maxCost) = (max(1, maxEntries), maxCost)
        memoryPressure = MemoryPressureWatch { [weak self] in self?.relieve($0) }
    }

    /// Gives memory back: the older half of what the store may hold on a warning, and everything when it is critical. A tile keeps the picture it shows.
    func relieve(_ pressure: DispatchSource.MemoryPressureEvent) {
        if pressure.contains(.critical) { clear() } else { trim(entries: maxEntries / 2, cost: maxCost / 2) }
    }

    public func evict(itemIDs: Set<UUID>) {
        guard !itemIDs.isEmpty else { return }
        for id in itemIDs {
            images.removeValue(forKey: id)
            if let cost = costs.removeValue(forKey: id) { totalCost -= cost }
            failed.remove(id)
        }
        recency.removeAll { itemIDs.contains($0) }
    }

    public func clear() {
        images.removeAll()
        costs.removeAll()
        recency.removeAll()
        failed.removeAll()
        totalCost = 0
    }

    public func cachedImage(for id: UUID) -> CGImage? {
        guard let image = images[id] else { return nil }
        touch(id)
        return image
    }

    func hasFailed(_ id: UUID) -> Bool {
        failed.contains(id)
    }

    /// Decodes a replacement before it is shown, so a tile never drops its old artwork for a loading state.
    public func prepare(_ item: SheetItem) async {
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
    public func exchange(_ item: SheetItem, for standIn: SheetItem) {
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
        trim(entries: maxEntries, cost: maxCost)
    }

    /// Drops the least recently used until no more than this is left, but never the last one.
    private func trim(entries: Int, cost: Int) {
        while (recency.count > entries || totalCost > cost), recency.count > 1 {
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
/// The view owns only its list, its header, the Book settings section and the quick-action row. The header is
/// SwiftUI in a hosting view of its own, and the list lies below it, straight in this view. Splitting,
/// hiding and document mutations belong to the parent, which receives callbacks and supplies fresh state
/// through `update`.
@MainActor
public final class ThumbnailSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    public var onSelect: ((Int) -> Void)?
    /// Source and final destination sheet indices, including the cover.
    public var onMove: ((Int, Int) -> Void)?
    /// Index of the sheet whose facing pages should be swapped.
    public var onSwap: ((Int) -> Void)?
    /// Receives "undo" or "redo".
    public var onHistory: ((String) -> Void)?
    /// Receives "add", "duplicate" or "delete" for the selected sheet: the quick-action row, the right-click
    /// menu and the Delete key all route here, as Electron's SpreadBar and spread menu do.
    public var onAction: ((String, Int) -> Void)?
    /// A layout chosen in a sheet's Change Layout menu: the sheet's index and the layout's ID. The menu lists the
    /// same choices as Electron's spread menu and applies one as the inspector's picker does.
    public var onChangeLayout: ((Int, String) -> Void)?
    /// Check This Spread, in the menu of a sheet with findings.
    public var onCheck: ((String) -> Void)?
    /// What a selection of several spreads can do, by their IDs. Without it one sheet is selected at a time.
    public var groupActions: ((Set<String>) -> SidebarSheetActions)? {
        didSet { if tableView.allowsMultipleSelection != (groupActions != nil) { tableView.allowsMultipleSelection = groupActions != nil } }
    }
    /// "duplicate", "delete", "up", "down", "start" or "end" for the selected spreads, in the book's order.
    public var onGroupAction: ((String, [String]) -> Void)?
    /// The copies of several spreads become the selection once they are listed.
    public var selectsNewRows = false
    /// Those copies, until the window shows one of them.
    private var newRows: [String] = []
    /// The IDs of the selected rows, in the book's order.
    public var selectedIDs: [String] { tableView.selectedRowIndexes.compactMap { modelIDs.indices.contains($0) ? modelIDs[$0] : nil } }
    public var isGroup: Bool { tableView.selectedRowIndexes.count > 1 }
    /// "Delete Spread", or with several selected "Delete 12 Spreads", as the Electron app names them.
    public func spreadTitle(_ verb: String) -> String { isGroup ? "\(verb) \(selectedIDs.count) Spreads" : "\(verb) Spread" }
    /// A sheet chosen on the canvas is meant alone: of several selected spreads, the one on show stays.
    public func selectShownOnly() {
        guard isGroup else { return }
        newRows = []
        selectRowFromKeyboard(lastSyncedSelection)
    }
    /// The sheets the Book check found something on, by their IDs: a dot by their pages.
    public var marks: [String: BookCheckRow.Level] = [:] {
        didSet {
            guard oldValue != marks else { return }
            for row in 0..<tableView.numberOfRows {
                if let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarTileCell { cell.mark = mark(of: row) }
            }
        }
    }
    private func mark(of row: Int) -> BookCheckRow.Level? { modelIDs.indices.contains(row) ? marks[modelIDs[row]] : nil }

    private static let tileCellID = NSUserInterfaceItemIdentifier("ThumbnailSidebar.TileCell")

    public let header = SidebarHeaderModel()
    /// The book's own settings (the controller wires its commits).
    public let bookSettings = BookSettings()
    /// The book has no spreads, and New Spread adds its first.
    public var canStartBook = false { didSet { if canStartBook != oldValue { updateActions(selection: tableView.selectedRow) } } }
    /// The book, its settings and the quick actions.
    private lazy var headerHost = NSHostingController(rootView: SidebarHeaderHost(header: header, settings: bookSettings) { [weak self] unfolded in
        if let unfolded { self?.unfolded = unfolded }
        self?.needsLayout = true
    })
    /// How tall the header is, or will be once the Book settings are open or closed, and whether they are open in it.
    private var headerHeight: CGFloat = 0
    private var showedSettings = false
    /// How much of the Book settings is unfolded, from 0 to 1, and how much taller they make the header, while they are on their way.
    private var unfolded: CGFloat = 0
    private var unfolding: CGFloat = 0
    /// The sheets, with what is drawn over them.
    private let listArea = SidebarListArea(frame: .zero)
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
    private var canUndo = false
    private var canRedo = false

    private var isSyncingSelection = false
    private var lastSyncedSelection = -1
    private var dragRevision = 0
    private var lastLayoutWidth: CGFloat = 0
    /// The compact rail (`PanelMode.compact`): thumbnails only, fitted to the rail's width, without the header,
    /// the Book settings section, the action row and the labels. Selection, keyboard navigation, drag reorder
    /// and swaps work the same; the tooltip and the accessibility label still name each sheet.
    public var compact = false {
        didSet {
            guard compact != oldValue else { return }
            header.isCompact = compact
            // The rows are put back in the room the list has now.
            needsLayout = true
            layoutSubtreeIfNeeded()
            let selection = validSelection() ?? -1
            reloadTablePreservingScroll(desiredSelection: selection, previousSelection: selection)
            if selection >= 0 { tableView.scrollRowToVisible(selection) }
        }
    }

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
    public var onDragging: ((Bool) -> Void)?
    private var draggingSession: NSDraggingSession?
    private var currentDropTarget: SidebarDropTarget?
    private var dragPointerWindow: NSPoint?
    private var autoscrollLink: CADisplayLink?
    private var lastAutoscrollTime: TimeInterval = 0
    private weak var highlightedSwapCell: SidebarTileCell?
    private weak var draggingSourceCell: SidebarTileCell?

    // MARK: - Lifecycle

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureView()
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configureView() {
        header.perform = { [weak self] action in
            guard let self else { return }
            switch action {
            case .add: self.runAction("add")
            case .duplicate: self.runAction("duplicate")
            case .delete: self.runAction("delete")
            case .up: self.moveSelection(by: -1)
            case .down: self.moveSelection(by: 1)
            }
        }

        configureTable()
        scrollView.sidebarOwner = self
        emptyLabel.font = .preferredFont(forTextStyle: .body)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.maximumNumberOfLines = 2
        emptyLabel.isHidden = true
        insertionIndicator.isHidden = true
        for view in [scrollView, emptyLabel, insertionIndicator] { listArea.addSubview(view) }
        listArea.onLayout = { [weak self] in self?.placeList() }

        // `layout` asks for its height and places it.
        headerHost.sizingOptions = []
        // The pane has placed the sidebar below the toolbar already.
        headerHost.safeAreaRegions = []
        addSubview(headerHost.view)
        addSubview(listArea)

        updateHeader()
        updateActions(selection: -1)
        updateEmptyState()
    }

    private func configureTable() {
        tableView.sidebarOwner = self
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(tileClicked)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .regular
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.allowsColumnSelection = false
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.gridStyleMask = []
        tableView.rowHeight = 154
        tableView.focusRingType = .none
        tableView.refusesFirstResponder = false
        tableView.autoresizingMask = [.width]
        tableView.style = .inset
        // Not a drop destination: as one, NSTableView autoscrolls on every drag update (private
        // _autoscrollForDraggingInfo) and never reports drops over the dragged row, where page swaps happen.
        // SidebarScrollView receives the drags and forwards them to ThumbnailSidebar instead.
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.setDraggingSourceOperationMask([], forLocal: false)
        tableView.draggingDestinationFeedbackStyle = .none
        tableView.setAccessibilityLabel("Sheets")
        tableView.setAccessibilityHelp("Use arrow keys to select a sheet. Option-Command-Up or Down moves it. Option-Command-Left, Right or S swaps its pages. Command-Z undoes; Shift-Command-Z redoes.")

        column.title = "Sheets"
        // The rail is narrow; a wider minimum would scroll the column sideways there.
        column.minWidth = 40
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
    }

    public override func layout() {
        super.layout()
        // Asked for here, so that the header and the list have their places in the same pass as the sidebar has its size.
        let height = compact ? 0 : headerHost.sizeThatFits(in: NSSize(width: bounds.width, height: 0)).height.rounded(.up), isOpen = bookSettings.isOpen
        if height != headerHeight {
            unfolding = headerHeight > 0 && height > 0 && isOpen != showedSettings ? abs(height - headerHeight) : 0
            (headerHeight, showedSettings) = (height, isOpen)
        }
        if unfolded == (isOpen ? 1 : 0) { unfolding = 0 }
        // The list moves with the Book settings that unfold above it, and otherwise at once.
        let above = (height + unfolding * (isOpen ? unfolded - 1 : unfolded)).rounded()
        headerHost.view.isHidden = compact
        headerHost.view.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
        listArea.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - above))
    }

    private func placeList() {
        scrollView.frame = listArea.bounds
        let words = emptyLabel.sizeThatFits(NSSize(width: max(0, listArea.bounds.width - 32), height: 100))
        emptyLabel.frame = NSRect(x: 16, y: (listArea.bounds.height - words.height) / 2, width: max(0, listArea.bounds.width - 32), height: words.height)
        if case .move(_, _, let gap)? = currentDropTarget { positionInsertionIndicator(forGap: gap) }
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            invalidateDragFeedback(clearActive: true)
            draggingSession = nil
            pendingDrag = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    // MARK: - Public API

    public func update(items: [SheetItem], state: SidebarState, selection: Int) {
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

        if rowsChanged {
            dragRevision &+= 1
            if activeDrag != nil {
                invalidateDragFeedback(clearActive: true)
            }
        }

        let previousIDs = modelIDs
        let group = isGroup ? selectedIDs : []
        if selectsNewRows, rowsChanged, ids != previousIDs {
            selectsNewRows = false
            let old = Set(previousIDs)
            newRows = ids.filter { !old.contains($0) }
        }
        self.items = items
        self.modelIDs = ids
        self.modelItemIDs = newItemIDs
        self.modelMovable = movable
        self.modelSwappable = swappable
        self.modelLabels = labels
        self.modelActions = actions
        self.modelLayouts = layouts
        self.modelBook = book
        self.canUndo = state.canUndo
        self.canRedo = state.canRedo

        updateHeader()

        let desiredSelection = items.indices.contains(selection) ? selection : -1
        // A pure move animation needs both orders to be permutations of each other: same length, same set and no
        // duplicates. Duplicate row IDs would make `firstIndex(of:)` chase the wrong row, so reload instead.
        let sameRowCount = ids.count == previousIDs.count
        let bothUnique = Set(ids).count == ids.count && Set(previousIDs).count == previousIDs.count
        if rowsChanged && ids != previousIDs && sameRowCount && bothUnique && Set(ids) == Set(previousIDs)
            && tableView.numberOfRows == ids.count && group.isEmpty {
            // Rows that move together are not slid into place: the table can leave one of them where another now is.
            animateRowMoves(from: previousIDs, to: ids, desiredSelection: desiredSelection)
        } else if rowsChanged {
            reloadTablePreservingScroll(desiredSelection: desiredSelection, previousSelection: lastSyncedSelection)
        } else {
            if !artworkChanged.isEmpty {
                tableView.reloadData(forRowIndexes: artworkChanged, columnIndexes: IndexSet(integer: 0))
            }
            syncSelection(desiredSelection)
        }
        if restoreGroup(newRows, desired: desiredSelection) { newRows = [] } else { restoreGroup(group, desired: desiredSelection) }
        lastSyncedSelection = desiredSelection
        updateActions(selection: desiredSelection)
        updateEmptyState()
    }

    /// For checks: a click on a row with ⌘ or ⇧ makes the selection the table would make, asking as the table asks. The table's own
    /// tracking of the mouse takes no events that a check makes while the screen is locked.
    public func click(row: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard items.indices.contains(row) else { return false }
        var rows = IndexSet(integer: row)
        let selected = tableView.selectedRowIndexes, anchor = tableView.selectedRow
        if tableView.allowsMultipleSelection, modifiers.contains(.command) {
            rows = selected
            if rows.contains(row) { rows.remove(row) } else { rows.insert(row) }
        } else if tableView.allowsMultipleSelection, modifiers.contains(.shift), anchor >= 0 {
            rows = selected.union(IndexSet(integersIn: min(anchor, row)...max(anchor, row)))
        }
        rows = self.tableView(tableView, selectionIndexesForProposedSelection: rows)
        // The clicked row last, as it is the one that counts as selected.
        if rows.contains(row), rows.count > 1 {
            isSyncingSelection = true
            tableView.selectRowIndexes(rows.subtracting(IndexSet(integer: row)), byExtendingSelection: false)
            isSyncingSelection = false
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true)
        } else {
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
            selectedAgain(row, before: selected)
        }
        return true
    }
    public func press(code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        focusList()
        guard let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                                        isARepeat: false, keyCode: code) else { return }
        // ⌘A is the Edit menu's.
        if modifiers.contains(.command), characters == "a" { tableView.selectAll(nil) } else { tableView.keyDown(with: event) }
    }

    /// Whether row `index` is currently visible (or within a small scroll margin) in the sidebar table,
    /// so preview passes only pre-decode thumbnails that are about to be painted instead of every sheet in a long book.
    public func needsPreparedThumbnail(at index: Int) -> Bool {
        guard !isHidden else { return false }
        let count = tableView.numberOfRows
        guard count > 0, index >= 0, index < count else { return index < 8 }
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return index < 8 }
        let margin = 3
        let low = max(0, visible.location - margin)
        let high = min(count - 1, visible.location + visible.length - 1 + margin)
        return index >= low && index <= high
    }

    public func focusList() {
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
        header.title = modelBook?.title ?? ""
        header.counts = modelBook.map { "\($0.pages) pages · \($0.spreads) spreads" } ?? (items.isEmpty ? "" : "\(items.count) sheets")
    }

    /// What can be done with the selected sheet, while the book takes edits.
    private func updateActions(selection: Int) {
        var actions = modelActions.indices.contains(selection) ? actions(for: selection) : SidebarSheetActions.none
        if canStartBook {
            actions = SidebarSheetActions(add: true, duplicate: actions.duplicate, delete: actions.delete, up: actions.up, down: actions.down, start: actions.start, end: actions.end)
        }
        header.actions = actions.availability
    }

    private func updateEmptyState() {
        emptyLabel.stringValue = items.isEmpty ? "No sheets" : ""
        emptyLabel.isHidden = !items.isEmpty
    }

    /// A reorder or undo of one: slide the existing rows to their new places, then refresh the moved range
    /// (titles, captured row indices, artwork) once the rows have settled.
    private func animateRowMoves(from previous: [String], to next: [String], desiredSelection: Int) {
        var working = previous
        var touched = IndexSet()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // The table says that the selection changed also while its rows are on their way, when an index names no sheet.
        isSyncingSelection = true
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

    /// What can be done with the sheet at `row`, or with the selection it is part of.
    private func actions(for row: Int) -> SidebarSheetActions {
        let own = modelActions.indices.contains(row) ? modelActions[row] : SidebarSheetActions.none
        guard isGroup, tableView.selectedRowIndexes.contains(row), let group = groupActions?(Set(selectedIDs)) else { return own }
        // A new spread goes behind the one sheet that is shown.
        return SidebarSheetActions(add: own.add, duplicate: group.duplicate, delete: group.delete, up: group.up, down: group.down, start: group.start, end: group.end)
    }

    /// The spreads that were selected together stay so, while the shown sheet is one of them.
    @discardableResult
    private func restoreGroup(_ ids: [String], desired: Int) -> Bool {
        guard ids.count > 1, tableView.allowsMultipleSelection, modelIDs.indices.contains(desired), ids.contains(modelIDs[desired]) else { return false }
        let rows = IndexSet(ids.compactMap(modelIDs.firstIndex(of:)))
        guard rows.count > 1 else { return false }
        guard rows != tableView.selectedRowIndexes else { return true }
        isSyncingSelection = true
        // The shown sheet is the one the selection was last added to.
        tableView.selectRowIndexes(rows.subtracting(IndexSet(integer: desired)), byExtendingSelection: false)
        tableView.selectRowIndexes(IndexSet(integer: desired), byExtendingSelection: true)
        isSyncingSelection = false
        updateActions(selection: desired)
        return true
    }

    private func syncSelection(_ desiredSelection: Int) {
        // A sheet of the selection that is shown leaves the selection as it is.
        guard isGroup ? !tableView.selectedRowIndexes.contains(desiredSelection) : tableView.selectedRow != desiredSelection else { return }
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
        if tableView.selectedRowIndexes != IndexSet(integer: index) {
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            isSyncingSelection = false
        }
        tableView.scrollRowToVisible(index)
        updateActions(selection: index)
        onSelect?(index)
    }

    private func activateTile(at index: Int, itemID: UUID) {
        guard items.indices.contains(index), items[index].id == itemID else { return }
        tableView.scrollRowToVisible(index)
        if tableView.selectedRowIndexes != IndexSet(integer: index) {
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            isSyncingSelection = false
        }
        onSelect?(index)
    }

    /// The table reports a selection that changes. A click on the tile that is selected already means its sheet too, which may be out of view.
    @objc private func tileClicked() { selectedAgain(tableView.clickedRow, before: tableView.selectedBeforeClick) }
    private func selectedAgain(_ row: Int, before: IndexSet) {
        if items.indices.contains(row), before == IndexSet(integer: row), tableView.selectedRowIndexes == before { onSelect?(row) }
    }

    /// Whether the keys go to the list while the one tile that is selected is scrolled out of it.
    public var hasKeysForUnseenTile: Bool {
        window?.firstResponder === tableView && !isGroup && tableView.selectedRow >= 0 && !tableView.rows(in: tableView.visibleRect).contains(tableView.selectedRow)
    }
    public func showSelectedTile() { tableView.scrollRowToVisible(tableView.selectedRow) }

    // MARK: - Geometry

    /// The picture of a sheet at the width of the column, or less for one that is taller than wide.
    private func artworkSize(for index: Int) -> NSSize {
        let candidate = items.indices.contains(index) ? items[index].aspectRatio : 4 / 3
        let ratio = candidate.isFinite && candidate > 0 ? min(max(candidate, 0.45), 3.2) : 4 / 3
        let width = max(24, cellWidth)
        let height = min((width / ratio).rounded(), width)
        return NSSize(width: ratio < 1 ? (height * ratio).rounded() : width, height: height)
    }
    /// The selection is as wide as the column, and the list keeps 6 points in it at each side of a cell. (`frameOfCell` cannot be asked while the rows get their heights.)
    private var cellWidth: CGFloat { tableView.rect(ofColumn: 0).width - 12 }

    /// The picture with what is around it and, expanded, the line of words below.
    private func rowHeight(for index: Int) -> CGFloat { artworkSize(for: index).height + (compact ? 12 : 34) }

    /// Where the picture of the first sheet is in the window, for checks.
    public var firstTile: NSRect { items.isEmpty ? .zero : tableView.convert(artworkRect(forRow: 0), to: nil) }

    /// A row's artwork in global top-left screen points, scrolled into view first (UI tests post real drags at it).
    public func artworkScreenRect(row: Int) -> [Double]? {
        guard items.indices.contains(row), let window else { return nil }
        tableView.scrollRowToVisible(row)
        layoutSubtreeIfNeeded()
        let rect = window.convertToScreen(tableView.convert(artworkRect(forRow: row), to: nil))
        let height = NSScreen.screens.first?.frame.height ?? 0
        return [rect.minX, height - rect.maxY, rect.width, rect.height].map(Double.init)
    }

    private func artworkRect(forRow row: Int) -> NSRect {
        guard items.indices.contains(row) else { return .zero }
        let cell = tableView.frameOfCell(atColumn: 0, row: row), size = artworkSize(for: row)
        return NSRect(x: cell.midX - size.width / 2, y: cell.minY + SidebarTileCell.top, width: size.width, height: size.height)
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

        let pointInSelf = listArea.convert(NSPoint(x: 0, y: lineY), from: tableView)
        let scrollRectInSelf = scrollView.frame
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
                cellForRow(row)?.setArtworkSize(artworkSize(for: row))
            }
        }
        // A highlight keeps its old shape until it is drawn again, which a new height alone does not cause.
        tableView.enumerateAvailableRowViews { row, _ in row.subviews.forEach { $0.needsDisplay = true } }
        tableView.layoutSubtreeIfNeeded()
        restore(scrollAnchor: anchor)
        if case .move(_, _, let gap)? = currentDropTarget {
            positionInsertionIndicator(forGap: gap)
        }
    }

    // MARK: - Table data source and delegate

    public func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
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

    public func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rowHeight(for: row)
    }

    /// The cover is no spread: it is selected alone.
    public func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        proposed.count > 1 ? proposed.filteredIndexSet { !isCover(at: $0) } : proposed
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncingSelection else { return }
        newRows = []
        // Select All goes past the question above.
        if isGroup, let cover = tableView.selectedRowIndexes.first(where: isCover(at:)) { return tableView.deselectRow(cover) }
        var row = tableView.selectedRow
        if tableView.selectedRowIndexes.isEmpty, items.indices.contains(lastSyncedSelection) { return syncSelection(lastSyncedSelection) }
        // After Select All the shown sheet stays.
        if isGroup, tableView.selectedRowIndexes.contains(lastSyncedSelection), tableView.selectedRowIndexes.count >= items.count - 1 { row = lastSyncedSelection }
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
        if isSwappable(at: row) && !cover {
            hints.append("Drag a page half onto the opposite half to swap pages.")
        }
        if isMovable(at: row) && !cover {
            hints.append("Drag to reorder.")
        }
        let accessibilityHelp = hints.isEmpty ? "Sheet \(row + 1) of \(items.count)." : hints.joined(separator: " ")

        cell.mark = mark(of: row)
        cell.configure(
            index: row,
            item: item,
            title: title,
            subtitle: subtitle,
            showsPageDivider: isSwappable(at: row) && !cover,
            artworkSize: artworkSize(for: row),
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
                if canUndo {
                    onHistory?("undo")
                }
                return true
            }
            return false
        }

        if modifiers == [.command, .shift] {
            if letter == "z" {
                if canRedo {
                    onHistory?("redo")
                }
                return true
            }
            return false
        }

        guard modifiers.isEmpty || modifiers == [.shift] else { return false }
        // With Shift the list extends its selection.
        if modifiers == [.shift], tableView.allowsMultipleSelection { return false }
        // Delete, as the Electron list's Backspace does, and forward Delete.
        if modifiers.isEmpty, keyCode == 51 || keyCode == 117 {
            if isGroup {
                runAction("delete")
                return true
            }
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
        items.indices.contains(index) && isSwappable(at: index) && !isCover(at: index)
    }

    private func canDelete(at index: Int) -> Bool {
        modelActions.indices.contains(index) && modelActions[index].delete && !isCover(at: index)
    }

    private func canMove(from source: Int, to destination: Int) -> Bool {
        guard items.indices.contains(source), items.indices.contains(destination),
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
    public func runAction(_ op: String) {
        if op == "add", canStartBook { onAction?(op, 0); return }
        guard let selected = validSelection() else { return }
        let acts = actions(for: selected)
        let allowed: Bool
        switch op {
        case "add": allowed = acts.add
        case "duplicate": allowed = acts.duplicate
        case "delete": allowed = acts.delete
        case "up": allowed = acts.up
        case "down": allowed = acts.down
        case "start": allowed = acts.start
        case "end": allowed = acts.end
        default: allowed = false
        }
        guard allowed else { return }
        if isGroup, op != "add" { onGroupAction?(op, selectedIDs) } else { onAction?(op, selected) }
    }

    /// Moves the selected sheet one row, the ⌥⌘↑/↓ path the Move Up and Move Down buttons share.
    public func moveSelection(by direction: Int) {
        guard let selected = validSelection() else { return }
        if isGroup {
            let op = direction < 0 ? "up" : "down", acts = actions(for: selected)
            if direction < 0 ? acts.up : acts.down { onGroupAction?(op, selectedIDs) } else { NSSound.beep() }
            return
        }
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
    @objc private func upButtonPressed() { moveSelection(by: -1) }
    @objc private func downButtonPressed() { moveSelection(by: 1) }

    @objc private func startMenuPressed() { runAction("start") }
    @objc private func endMenuPressed() { runAction("end") }

    @objc private func changeLayoutChosen(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? [String: Any], let row = choice["row"] as? Int,
              let definition = choice["id"] as? String, items.indices.contains(row), !isCover(at: row) else { return }
        onChangeLayout?(row, definition)
    }


    // MARK: - Context menu

    /// The sheet's right-click menu, Electron's spread menu in its order: new and duplicate, the moves (up, down,
    /// to the start, to the end) with the page swap, Change Layout with the layouts the sheet can take (the current
    /// one checked), and delete.
    public func contextMenu(forRow row: Int) -> NSMenu? {
        guard items.indices.contains(row), !isCover(at: row) else { return nil }
        // A right click selects the row first, as a left click does, so the menu always acts on the sheet
        // under the pointer.
        if !tableView.selectedRowIndexes.contains(row) {
            selectRowFromKeyboard(row)
        } else if tableView.selectedRow != row {
            // Within a selection the sheet under the pointer is shown, and the selection stays.
            isSyncingSelection = true
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true)
            isSyncingSelection = false
            onSelect?(row)
        }
        let acts = actions(for: row)
        let menu = NSMenu(title: "Spread")
        menu.autoenablesItems = false
        func item(_ title: String, action: Selector, enabled: Bool, keyEquivalent: String = "") {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: keyEquivalent)
            entry.target = self
            entry.isEnabled = enabled
        }
        item("New Spread", action: #selector(addButtonPressed), enabled: acts.add)
        item(spreadTitle("Duplicate"), action: #selector(duplicateButtonPressed), enabled: acts.duplicate)
        menu.addItem(.separator())
        item("Move Up", action: #selector(upButtonPressed), enabled: acts.up)
        item("Move Down", action: #selector(downButtonPressed), enabled: acts.down)
        item("Move to Start", action: #selector(startMenuPressed), enabled: acts.start)
        item("Move to End", action: #selector(endMenuPressed), enabled: acts.end)
        if canSwap(at: row), !isGroup {
            item("Swap Pages", action: #selector(swapPagesPressed), enabled: true)
        }
        let layouts = modelLayouts.indices.contains(row) ? modelLayouts[row] : SidebarSheetLayouts.none
        if layouts.choices.count > 1, !isGroup {
            menu.addItem(.separator())
            let parent = menu.addItem(withTitle: "Change Layout", action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: "Change Layout")
            submenu.autoenablesItems = false
            for choice in layouts.choices {
                let entry = submenu.addItem(withTitle: choice.label, action: #selector(changeLayoutChosen(_:)), keyEquivalent: "")
                entry.target = self
                entry.state = choice.id == layouts.current ? .on : .off
                entry.representedObject = ["row": row, "id": choice.id] as [String: Any]
            }
            parent.submenu = submenu
        }
        if mark(of: row) != nil {
            menu.addItem(.separator())
            item("Check This Spread", action: #selector(checkSpreadPressed), enabled: true)
        }
        menu.addItem(.separator())
        item(spreadTitle("Delete"), action: #selector(deleteButtonPressed), enabled: acts.delete)
        return menu
    }

    @objc private func checkSpreadPressed() {
        guard let selected = validSelection(), modelIDs.indices.contains(selected) else { return }
        onCheck?(modelIDs[selected])
    }

    @objc private func swapPagesPressed() {
        guard let selected = validSelection(), canSwap(at: selected) else { return }
        onSwap?(selected)
    }

    // MARK: - Drag source

    private func makeDragContext(forRow row: Int) -> DragContext? {
        // Several selected spreads are not dragged together, as in the Electron app.
        guard items.indices.contains(row), !(isGroup && tableView.selectedRowIndexes.contains(row)) else { return nil }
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

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let context = makeDragContext(forRow: row) else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(context.token.uuidString, forType: sidebarSheetPasteboardType)
        pendingDrag = context
        return pasteboardItem
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        guard let pending = pendingDrag, pending.revision == dragRevision,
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

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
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
        guard let drag = activeDrag, drag.revision == dragRevision,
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
        guard let drag = activeDrag, drag.revision == dragRevision,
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
        guard let drag = activeDrag, drag.revision == dragRevision,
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
        guard autoscrollLink == nil else { return }
        lastAutoscrollTime = ProcessInfo.processInfo.systemUptime
        let proxy = DisplayLinkTarget { [weak self] link in
            guard let self else { return link.invalidate() }
            self.autoscrollTick()
        }
        let link = displayLink(target: proxy, selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        autoscrollLink = link
    }

    private func stopAutoscrollTimer() {
        autoscrollLink?.invalidate()
        autoscrollLink = nil
    }

    private func autoscrollTick() {
        guard let drag = activeDrag, drag.revision == dragRevision, let window = window else {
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
    var selectedBeforeClick = IndexSet()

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
        selectedBeforeClick = selectedRowIndexes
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

/// Holds the list; what is over it is placed again whenever it has another size.
private final class SidebarListArea: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

// MARK: - Cell and thumbnail drawing

@MainActor
private final class SidebarTileCell: NSTableCellView {
    /// What is above the picture.
    static let top: CGFloat = 6

    private let thumbnailView = SidebarThumbnailView(frame: .zero)
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let labelStack = NSStackView()
    private var artworkSize: NSSize = .zero
    private var itemID: UUID?
    private var onActivate: (() -> Void)?
    private let dot = NSImageView()
    private var isCompact = false
    private var spoken = ""
    var mark: BookCheckRow.Level? { didSet { if oldValue != mark { showMark() } } }

    /// Before the pages, or on the picture where the rail has no words.
    private func showMark() {
        dot.isHidden = mark == nil || isCompact
        dot.contentTintColor = mark == .error ? .systemRed : .systemOrange
        thumbnailView.mark = isCompact ? mark : nil
        let found = mark.map { $0 == .error ? ", has errors" : ", has warnings" } ?? ""
        setAccessibilityLabel(spoken + found)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureCell()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The system turns the words light on the selection of the list that has the keys.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { for label in [titleLabel, subtitleLabel] { label.cell?.backgroundStyle = backgroundStyle } }
    }

    private func configureCell() {
        addSubview(thumbnailView)
        titleLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        subtitleLabel.font = .preferredFont(forTextStyle: .subheadline)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for label in [titleLabel, subtitleLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.usesSingleLineMode = true
            labelStack.addArrangedSubview(label)
        }
        dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 7, weight: .regular))
        dot.setContentHuggingPriority(.required, for: .horizontal)
        dot.isHidden = true
        labelStack.insertArrangedSubview(dot, at: 0)
        labelStack.orientation = .horizontal
        labelStack.alignment = .firstBaseline
        labelStack.spacing = 5
        addSubview(labelStack)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    override func layout() {
        super.layout()
        thumbnailView.frame = NSRect(x: ((bounds.width - artworkSize.width) / 2).rounded(), y: bounds.height - Self.top - artworkSize.height,
                                     width: artworkSize.width, height: artworkSize.height)
        labelStack.frame = NSRect(x: 0, y: thumbnailView.frame.minY - 20, width: bounds.width, height: 15)
    }

    func configure(index: Int, item: SheetItem, title: String, subtitle: String?,
                   showsPageDivider: Bool, artworkSize: NSSize, compact: Bool, accessibilityLabel: String,
                   accessibilityHelp: String, onActivate: @escaping () -> Void) {
        itemID = item.id
        self.onActivate = onActivate
        setArtworkSize(artworkSize)
        labelStack.isHidden = compact

        thumbnailView.image = nil
        thumbnailView.loadState = .loading
        thumbnailView.showsPageDivider = showsPageDivider
        thumbnailView.swapSide = nil
        thumbnailView.isDraggingSource = false

        titleLabel.stringValue = title
        titleLabel.isHidden = title.isEmpty
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = (subtitle ?? "").isEmpty

        (isCompact, spoken) = (compact, accessibilityLabel)
        showMark()
        setAccessibilityHelp(accessibilityHelp)
        setAccessibilityIdentifier("sidebar.sheet.\(index)")
        // The rail has no labels: there the tooltip names the sheet.
        toolTip = compact ? accessibilityLabel : nil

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

    func setArtworkSize(_ size: NSSize) {
        guard artworkSize != size else { return }
        artworkSize = size
        needsLayout = true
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
    var showsPageDivider = false {
        didSet { if oldValue != showsPageDivider { needsDisplay = true } }
    }
    var swapSide: SidebarPageSide? {
        didSet { if oldValue != swapSide { needsDisplay = true } }
    }
    var mark: BookCheckRow.Level? {
        didSet { if oldValue != mark { needsDisplay = true } }
    }
    var isDraggingSource = false {
        didSet { if oldValue != isDraggingSource { needsDisplay = true } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = false
        shadow = NSShadow()
        // The shadow's colour is a third of black by itself.
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 1.5
        layer?.shadowOffset = CGSize(width: 0, height: -0.5)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        layer?.shadowPath = CGPath(rect: bounds, transform: nil)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The sheet itself, edge to edge, in a hairline.
    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bounds).addClip()

        if let image {
            NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
                .draw(in: bounds, from: .zero, operation: .sourceOver, fraction: isDraggingSource ? 0.5 : 1.0,
                      respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        } else {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
            NSColor.quaternarySystemFill.setFill()
            bounds.fill(using: .sourceOver)
            if let icon = NSImage(systemSymbolName: loadState == .failed ? "exclamationmark.triangle" : "photo.on.rectangle.angled", accessibilityDescription: nil) {
                let size = min(24, bounds.height * 0.4)
                drawSymbol(icon, pointSize: size, weight: .regular, color: .tertiaryLabelColor, in: bounds.insetBy(dx: (bounds.width - 2 * size) / 2, dy: (bounds.height - 2 * size) / 2))
            }
        }

        if showsPageDivider {
            NSColor.black.withAlphaComponent(0.12).setFill()
            NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill(using: .sourceOver)
        }

        if let swapSide {
            let half = NSRect(x: swapSide == .left ? 0 : bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height)
            NSColor.controlAccentColor.withAlphaComponent(0.20).setFill()
            half.fill(using: .sourceOver)
            let border = NSBezierPath(rect: half.insetBy(dx: 1.25, dy: 1.25))
            border.lineWidth = 2.5
            NSColor.controlAccentColor.setStroke()
            border.stroke()

            let diameter = min(24, half.height * 0.7)
            let circle = NSRect(x: half.midX - diameter / 2, y: half.midY - diameter / 2, width: diameter, height: diameter)
            NSColor.controlBackgroundColor.withAlphaComponent(0.95).setFill()
            NSBezierPath(ovalIn: circle).fill()
            if let icon = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil) {
                drawSymbol(icon, pointSize: 11, weight: .semibold, color: .controlAccentColor, in: circle.insetBy(dx: 4, dy: 4))
            }
        }

        if let mark {
            let circle = NSBezierPath(ovalIn: NSRect(x: bounds.maxX - 10, y: 3, width: 7, height: 7))
            (mark == .error ? NSColor.systemRed : .systemOrange).setFill()
            circle.fill()
            NSColor.white.withAlphaComponent(0.8).setStroke()
            circle.stroke(width: 1)
        }

        // A page may be as light, or as dark, as what is behind it.
        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: bounds.insetBy(dx: 0.25, dy: 0.25)).stroke(width: 0.5)
        NSGraphicsContext.restoreGraphicsState()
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

private extension NSBezierPath {
    func stroke(width: CGFloat) {
        lineWidth = width
        stroke()
    }
}

/// The header at the top of its host, however tall that is. It tells when it needs another height, and with each frame of the animation how much of the Book settings is unfolded.
private struct SidebarHeaderHost: View {
    let header: SidebarHeaderModel
    let settings: BookSettings
    let changes: (_ unfolded: CGFloat?) -> Void

    var body: some View {
        SidebarHeaderView(header: header, settings: settings)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in changes(nil) }
            .frame(maxHeight: .infinity, alignment: .top)
            .modifier(Unfolding(part: settings.isOpen ? 1 : 0, changes: changes))
            // Plain colours, as those of the labels in the list.
            .environment(\.backgroundMaterial, nil)
    }
}

/// Goes along with the animation that opens or closes the Book settings; without one it is there at once.
private struct Unfolding: ViewModifier, Animatable {
    var part: CGFloat
    let changes: (CGFloat?) -> Void
    var animatableData: CGFloat { get { part } set { part = newValue } }

    func body(content: Content) -> some View { content.onChange(of: part, initial: true) { _, part in changes(part) } }
}
