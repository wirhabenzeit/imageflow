import AppKit

/// The Inspector's Page Template picker: a dense grid of the layouts a spread can switch to, each tile
/// showing the rendered preview of the spread in that layout. Clicking an allowed tile that is not the
/// current layout asks the host to switch (`onChooseLayout`).
///
/// Like Electron's `.layout-picker`, the grid packs as many columns as fit tiles of at least 64 pt (three at
/// the default 260 pt pane, four when wider) under small one-line labels — and a spread layout spans two of
/// them, twice a page layout's width, because it is semantically a whole spread (Electron's four-column grid,
/// spreads `span 2`). Rows stay aligned: every tile in a row takes the row's tallest height, so the labels
/// line up, and a page-shaped tile beside spread-shaped ones never leaves ragged gaps. In the compact rail
/// (`compact`) it is a single label-less column — page previews at their true half-height shape — and the
/// tooltips name the layouts. The heading that folds it is the Inspector's (`InspectorView`).
///
/// Tiles are reconfigured in place whenever the choice list keeps its IDs, so a state refresh never
/// reloads or flashes; a tile that has painted a choice's preview keeps those pixels while the same
/// choice's next batch decodes. On another sheet the choices, their labels and what a click does are that sheet's at
/// once, while the tiles keep the previews of the last one until its own can replace them all in one step. The tile sizes are recomputed in `layout()`, in the very pass that draws
/// a new inspector width, so a divider drag never wobbles.
@MainActor
public final class LayoutPickerView: NSView, NSCollectionViewDataSource {
    /// Called with the layout definition ID of an allowed tile the user clicked that is not the current one.
    public var onChooseLayout: ((String) -> Void)?

    enum Metrics {
        /// The grid: side insets, the gutter between columns, and the gap between rows.
        static let sectionInset: CGFloat = 0
        static let compactInset: CGFloat = 13
        static let columnSpacing: CGFloat = 4
        static let rowSpacing: CGFloat = 4
        /// The room for the ring around the current layout's preview.
        static let tileInset: CGFloat = 4
        static let labelSpacing: CGFloat = 4
        static let labelHeight: CGFloat = 13
        static let labelFontSize: CGFloat = 10
        /// Columns are as many as fit tiles at least this wide, at most `maximumColumns`.
        static let minimumTileWidth: CGFloat = 64
        static let maximumColumns = 4
    }

    private static let tileItemID = NSUserInterfaceItemIdentifier("Inspector.LayoutTile")

    /// The grid's rows as the span layout packs them: each entry's column span and the row's shared height.
    fileprivate struct GridRow {
        let entries: [(index: Int, span: Int)]
        let height: CGFloat
    }

    /// Everything the span layout places: the packed rows, the insets around them, the unit (one column's
    /// width) and the gutters, computed for one grid width.
    fileprivate struct GridPlan {
        var rows: [GridRow] = []
        var insets = NSEdgeInsets()
        var unit: CGFloat = 0
        var columnSpacing = Metrics.columnSpacing
        var rowSpacing = Metrics.rowSpacing

        /// A tile `span` columns wide: the columns plus the gutters between them.
        func tileWidth(span: Int) -> CGFloat {
            guard span > 1 else { return unit }
            return unit * CGFloat(span) + columnSpacing * CGFloat(span - 1)
        }

        /// The x of a tile that starts at column `slot`.
        func x(slot: Int) -> CGFloat {
            insets.left + CGFloat(slot) * (unit + columnSpacing)
        }
    }

    private let gridLayout = SpanGridLayout()
    private let collectionView = NSCollectionView(frame: .zero)
    private let scrollView = InspectorSectionScrollView(frame: .zero)
    private let emptyLabel = NSTextField(labelWithString: "No layouts for this page")
    private var layoutState = LayoutsState.empty
    /// The preview images painted on the tiles, keyed by layout choice ID.
    private var images: [String: CGImage] = [:]
    /// What the tiles showed on the sheet before, by the same IDs, while the previews of this one are drawn. Nil when they have come, or do not come soon.
    private var earlier: [String: CGImage]?
    private var earlierEnds: DispatchWorkItem?
    /// How long the previews of another sheet stand in.
    static let patience: TimeInterval = 2
    /// The width of one grid column at the current inspector width; recomputed in layout().
    private var tileWidth: CGFloat = 0

    /// The compact rail: one label-less column.
    public var compact = false {
        didSet {
            guard compact != oldValue else { return }
            updateEmptyState()
            reload(keepingScroll: true)
        }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityLabel("Layouts")

        emptyLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true

        collectionView.collectionViewLayout = gridLayout
        collectionView.dataSource = self
        // The layout asks for the grid whenever it prepares: the packing follows the width, the compact rail
        // and the choices the picker holds at that very moment.
        gridLayout.plan = { [weak self] width in self?.gridPlan(width: width) ?? GridPlan() }
        // Selection is state, not a click: the accent border marks the current layout, and tiles answer
        // clicks themselves, so the collection view's own selection never applies.
        collectionView.isSelectable = false
        collectionView.focusRingType = .none
        collectionView.backgroundColors = [.clear]
        collectionView.setAccessibilityLabel("Page layouts")
        collectionView.register(LayoutTileItem.self, forItemWithIdentifier: Self.tileItemID)

        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = collectionView

        addSubview(scrollView)
        addSubview(emptyLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var isFlipped: Bool { true }

    // MARK: - Public API

    /// Installs a spread's layout choices. `images` carries the spread's decoded previews when the host
    /// already has them (a cache hit, or a decode that finished); nil leaves whatever is painted on a
    /// matching tile in place while the new batch renders, so nothing flashes.
    public func apply(_ state: LayoutsState, images: [String: CGImage]?) {
        let previousIDs = layoutState.choices.map(\.id)
        let sameTarget = state.spreadId == layoutState.spreadId && state.page == layoutState.page
        layoutState = state
        if let images {
            keepEarlier(nil)
            self.images = images
        } else if !sameTarget {
            let shown = (earlier ?? [:]).merging(self.images) { $1 }
            keepEarlier(shown.isEmpty ? nil : shown)
            self.images = [:]
        }

        let ids = state.choices.map(\.id)
        if ids == previousIDs {
            // The same choices: reconfigure the tiles in place, no reload, so the scroll position and
            // the painted previews are left alone.
            reconfigureVisibleItems()
            updateEmptyState()
            invalidateIntrinsicContentSize()
        } else {
            reload(keepingScroll: false)
        }
    }

    /// Paints a decoded batch onto the tiles, without reloading. A batch that no longer matches the
    /// spread shown (the user switched while it rendered) is ignored.
    public func applyImages(_ images: [String: CGImage], for previewKey: String) {
        guard !previewKey.isEmpty, previewKey == layoutState.previewKey, !images.isEmpty else { return }
        keepEarlier(nil)
        for (id, image) in images {
            self.images[id] = image
        }
        reconfigureVisibleItems()
    }

    private func keepEarlier(_ images: [String: CGImage]?) {
        earlierEnds?.cancel()
        earlierEnds = nil
        earlier = images
        guard images != nil else { return }
        let end = DispatchWorkItem { [weak self] in
            self?.keepEarlier(nil)
            self?.reconfigureVisibleItems()
        }
        earlierEnds = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience, execute: end)
    }

    /// What a tile shows of its choice.
    public enum Look: String {
        case preview
        /// The preview of the same layout on the sheet before.
        case earlier
        /// An empty card: the sheet before had no such layout, and the previews are about to come.
        case empty
        /// A grey one with a symbol: nothing is there to show.
        case placeholder
    }
    private func look(of id: String) -> (look: Look, image: CGImage?) {
        if let image = images[id] { return (.preview, image) }
        guard let earlier else { return (.placeholder, nil) }
        return earlier[id].map { (.earlier, $0) } ?? (.empty, nil)
    }
    /// What the tiles show, by the ID of their choice (checks read it).
    public var looks: [String: Look] { Dictionary(layoutState.choices.map { ($0.id, look(of: $0.id).look) }) { $1 } }

    /// The state last applied.
    public var state: LayoutsState { layoutState }

    /// The grid's column count at the current width (checks read it).
    public var columnCount: Int { grid(width: max(0, scrollView.contentSize.width)).columns }

    /// Whether the tiles show their labels: never in the compact rail.
    public var showsLabels: Bool { !compact }

    /// How many of the spread's choices have a rendered preview available.
    public var renderedTileCount: Int {
        layoutState.choices.reduce(0) { $0 + (images[$1.id] != nil ? 1 : 0) }
    }

    /// A summary of one rendered tile's pixels, for checks: how many quantized colours a 12 × 12 sample finds and
    /// the largest share any one of them takes. A blank failed picture is one colour; a drawn map has many.
    public func tileColorStatistics(for id: String) -> [String: Any]? {
        guard let image = images[id], image.width > 0, image.height > 0 else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        var counts: [Int: Int] = [:]
        var total = 0
        let columns = 12, rows = 12
        for gy in 0..<rows {
            for gx in 0..<columns {
                let x = min(rep.pixelsWide - 1, max(0, gx * rep.pixelsWide / columns + rep.pixelsWide / (columns * 2)))
                let y = min(rep.pixelsHigh - 1, max(0, gy * rep.pixelsHigh / rows + rep.pixelsHigh / (rows * 2)))
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let r = Int((min(max(color.redComponent, 0), 1) * 255).rounded())
                let g = Int((min(max(color.greenComponent, 0), 1) * 255).rounded())
                let b = Int((min(max(color.blueComponent, 0), 1) * 255).rounded())
                let key = ((r / 16) << 8) | ((g / 16) << 4) | (b / 16)
                counts[key, default: 0] += 1
                total += 1
            }
        }
        return ["distinct": counts.count, "maxShare": Double(counts.values.max() ?? 0) / Double(max(1, total)),
                "width": image.width, "height": image.height]
    }

    // MARK: - Layout

    public override func layout() {
        super.layout()
        scrollView.frame = bounds
        emptyLabel.frame = NSRect(x: 0, y: 12, width: bounds.width, height: 16)

        // The collection view's width follows the scroll view; its height follows the grid's content.
        // Both are settled in this very layout pass, the one about to be drawn, so an inspector resize
        // never paints one width's tiles with another's row heights.
        let contentWidth = max(0, scrollView.contentSize.width)
        if abs(collectionView.frame.width - contentWidth) > 0.5 {
            collectionView.setFrameSize(NSSize(width: contentWidth, height: collectionView.frame.height))
        }
        if recomputeTileWidth() {
            gridLayout.invalidateLayout()
        }
        guard !layoutState.choices.isEmpty else { return }
        collectionView.layoutSubtreeIfNeeded()
        let contentHeight = gridLayout.collectionViewContentSize.height
        if contentHeight > 0, abs(collectionView.frame.height - contentHeight) > 0.5 {
            collectionView.setFrameSize(NSSize(width: contentWidth, height: contentHeight))
        }
    }

    private var sectionInset: CGFloat { compact ? Metrics.compactInset : Metrics.sectionInset }

    /// The column count and tile width for a grid `width` wide: as many columns as fit tiles of at least
    /// `minimumTileWidth`, at most four, and a single one in the rail.
    private func grid(width: CGFloat) -> (columns: Int, tileWidth: CGFloat) {
        let inner = max(0, width - sectionInset * 2)
        let fitting = Int((inner + Metrics.columnSpacing) / (Metrics.minimumTileWidth + Metrics.columnSpacing))
        // Electron's grid is always four columns (a spread spans two, a page one); only a very narrow pane
        // falls back to what fits.
        let columns = compact ? 1 : fitting >= 3 ? Metrics.maximumColumns : max(1, fitting)
        let tile = floor((inner - Metrics.columnSpacing * CGFloat(columns - 1)) / CGFloat(columns))
        return (columns, max(24, tile))
    }

    /// The whole grid at `width`: the choices packed into rows — a spread layout taking two columns, twice a
    /// page layout's width, wrapping to the next row when its span no longer fits, the way CSS grid's
    /// auto-placement leaves a gap rather than splitting a tile. Every tile in a row takes the row's tallest
    /// height, so the labels line up and a page-shaped layout beside spread-shaped ones never leaves ragged
    /// gaps; in the compact rail every tile takes the single column at its own true shape.
    private func gridPlan(width: CGFloat) -> GridPlan {
        let (columns, unit) = grid(width: width)
        var plan = GridPlan()
        plan.unit = unit
        plan.insets = NSEdgeInsets(top: sectionInset, left: sectionInset, bottom: sectionInset, right: sectionInset)
        var entries: [(index: Int, span: Int)] = []
        var heights: [CGFloat] = []
        var used = 0
        func closeRow() {
            guard !entries.isEmpty else { return }
            plan.rows.append(GridRow(entries: entries, height: heights.max() ?? 0))
            entries = []
            heights = []
            used = 0
        }
        for (index, choice) in layoutState.choices.enumerated() {
            let span = compact || choice.span != "spread" ? 1 : min(2, columns)
            if used + span > columns { closeRow() }
            entries.append((index, span))
            heights.append(tileHeight(for: choice, tileWidth: plan.tileWidth(span: span)))
            used += span
        }
        closeRow()
        return plan
    }

    /// The tile width for the width the inspector has now. Returns whether it changed.
    private func recomputeTileWidth() -> Bool {
        let width = grid(width: max(0, scrollView.contentSize.width)).tileWidth
        guard abs(width - tileWidth) > 0.5 else { return false }
        tileWidth = width
        return true
    }

    /// The height of one tile: the preview keeps the choice's aspect ratio across the card's inner width,
    /// and the card adds its own padding and, outside the rail, the label row.
    private func tileHeight(for choice: LayoutChoice, tileWidth: CGFloat) -> CGFloat {
        let ratio = choice.aspectRatio.isFinite && choice.aspectRatio > 0 ? choice.aspectRatio : 1
        let previewWidth = max(1, tileWidth - Metrics.tileInset * 2)
        let label = compact ? 0 : Metrics.labelSpacing + Metrics.labelHeight
        return (Metrics.tileInset * 2 + previewWidth / ratio + label).rounded(.up)
    }

    /// The height that all rows of the grid need at `width`.
    public func contentHeight(width: CGFloat) -> CGFloat {
        guard !layoutState.choices.isEmpty else { return 40 }
        let plan = gridPlan(width: width)
        var height = plan.insets.top + plan.insets.bottom
        for (position, row) in plan.rows.enumerated() {
            height += row.height
            if position < plan.rows.count - 1 { height += plan.rowSpacing }
        }
        return max(0, height)
    }

    /// Every tile's place in the grid as the span layout lays it out, for checks: the choice's ID, its span,
    /// its row, and its frame in the collection's coordinates.
    public func tileFrames() -> [[String: Any]] {
        let plan = gridPlan(width: max(0, scrollView.contentSize.width))
        var frames: [[String: Any]] = []
        var y = plan.insets.top
        for (rowIndex, row) in plan.rows.enumerated() {
            var slot = 0
            for entry in row.entries {
                let width = plan.tileWidth(span: entry.span)
                guard let choice = choice(at: entry.index) else { continue }
                frames.append([
                    "id": choice.id, "span": entry.span, "row": rowIndex,
                    "x": plan.x(slot: slot), "y": y, "width": width, "height": row.height,
                ])
                slot += entry.span
            }
            y += row.height + plan.rowSpacing
        }
        return frames
    }

    // MARK: - Items

    private func choice(at index: Int) -> LayoutChoice? {
        layoutState.choices.indices.contains(index) ? layoutState.choices[index] : nil
    }

    /// Refreshes the visible tiles in place: same IDs means no reload, so nothing flashes and the scroll
    /// position is not touched.
    private func reconfigureVisibleItems() {
        for item in collectionView.visibleItems() {
            guard let indexPath = collectionView.indexPath(for: item) else { continue }
            configure(item: item, at: indexPath.item)
        }
    }

    private func configure(item: NSCollectionViewItem, at index: Int) {
        guard let tile = item as? LayoutTileItem, let choice = choice(at: index) else { return }
        configure(tile, choice)
    }

    private func configure(_ tile: LayoutTileItem, _ choice: LayoutChoice) {
        let (look, image) = look(of: choice.id)
        tile.configure(choice: choice, isCurrent: choice.id == layoutState.current, image: image, isEmpty: look == .empty, compact: compact)
    }

    private func reload(keepingScroll: Bool) {
        let clipView = scrollView.contentView
        let origin = clipView.bounds.origin
        collectionView.reloadData()
        collectionView.layoutSubtreeIfNeeded()
        let contentHeight = gridLayout.collectionViewContentSize.height
        if contentHeight > 0, abs(collectionView.frame.height - contentHeight) > 0.5 {
            collectionView.setFrameSize(NSSize(width: collectionView.frame.width, height: contentHeight))
        }
        // Keep the same content under the viewport's top edge, clamped when the grid shrank; a fresh
        // choice list starts at the top.
        let maxY = max(0, collectionView.frame.height - clipView.bounds.height)
        clipView.scroll(to: NSPoint(x: 0, y: keepingScroll ? min(max(0, origin.y), maxY) : 0))
        scrollView.reflectScrolledClipView(clipView)
        updateEmptyState()
        // The Inspector asks for the height of the new rows.
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private func updateEmptyState() {
        emptyLabel.isHidden = compact || !(layoutState.choices.isEmpty && !layoutState.spreadId.isEmpty)
    }

    // MARK: - Collection data source

    public func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        layoutState.choices.count
    }

    public func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        guard let choice = choice(at: indexPath.item) else { return NSCollectionViewItem() }
        let item = (collectionView.makeItem(withIdentifier: Self.tileItemID, for: indexPath) as? LayoutTileItem)
            ?? LayoutTileItem()
        item.onChoose = { [weak self] id in self?.onChooseLayout?(id) }
        configure(item, choice)
        return item
    }
}

// MARK: - Span grid layout

/// The picker's grid: tiles one or two columns wide — a spread layout spans two, twice a page layout's width
/// — flowing into rows that each take their tallest tile's height, so the labels line up. NSCollectionView's
/// own flow layout cannot place a tile across columns, so this layout asks the picker for its `GridPlan`
/// (the packing for the width it is about to lay out) and turns its rows into frames. The plan follows every
/// width change, so a divider drag never paints one width's tiles at another's positions.
@MainActor
private final class SpanGridLayout: NSCollectionViewLayout {
    /// The picker's packing for whatever width the grid is laid out at.
    var plan: ((CGFloat) -> LayoutPickerView.GridPlan)?

    private var current = LayoutPickerView.GridPlan()
    private var frames: [Int: NSRect] = [:]
    private var contentSize: NSSize = .zero
    private var layoutWidth: CGFloat = 0

    override func prepare() {
        super.prepare()
        let width = collectionView?.enclosingScrollView?.contentSize.width
            ?? collectionView?.bounds.width ?? 0
        layoutWidth = width
        let next = plan?(width) ?? LayoutPickerView.GridPlan()
        current = next
        frames = [:]
        var y = next.insets.top
        for row in next.rows {
            var slot = 0
            for entry in row.entries {
                frames[entry.index] = NSRect(x: next.x(slot: slot), y: y,
                                              width: next.tileWidth(span: entry.span), height: row.height)
                slot += entry.span
            }
            y += row.height + next.rowSpacing
        }
        contentSize = NSSize(width: max(width, collectionView?.bounds.width ?? 0),
                             height: max(0, y - next.rowSpacing + next.insets.bottom))
    }

    override var collectionViewContentSize: NSSize { contentSize }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        frames.compactMap { index, frame in
            guard frame.intersects(rect) else { return nil }
            return attributes(index: index, frame: frame)
        }
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard let frame = frames[indexPath.item] else { return nil }
        return attributes(index: indexPath.item, frame: frame)
    }

    private func attributes(index: Int, frame: NSRect) -> NSCollectionViewLayoutAttributes {
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
        attributes.frame = frame
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        // The rows are placed by the width: recompute whenever it moves; the height follows the content.
        abs(newBounds.width - layoutWidth) > 0.5
    }
}

// MARK: - Tiles

/// One layout choice: the rendered preview and the choice's label. The tile
/// answers clicks itself — the collection view is never selectable — and reports the choice through
/// `onChoose` when an allowed, non-current tile is clicked.
@MainActor
private final class LayoutTileItem: NSCollectionViewItem {
    private let card = LayoutCardView(frame: .zero)
    private let preview = LayoutPreviewView(frame: .zero)
    private let label = NSTextField(labelWithString: "")
    /// The preview ends above the label, or at the card's inset in the rail, which has no labels.
    private var previewAboveLabel: NSLayoutConstraint!
    private var previewToBottom: NSLayoutConstraint!
    /// The choice the tile's painted pixels show; `onChoose` reports it on a click.
    private(set) var choiceID: String?
    var onChoose: ((String) -> Void)?

    override func loadView() {
        view = card
        card.click = { [weak self] in
            guard let self, let id = self.choiceID, self.card.clickEnabled else { return }
            self.onChoose?(id)
        }

        preview.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(preview)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: LayoutPickerView.Metrics.labelFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.alignment = .center
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        card.addSubview(label)

        let inset = LayoutPickerView.Metrics.tileInset
        let previewTop = preview.topAnchor.constraint(equalTo: card.topAnchor, constant: inset)
        let previewLeading = preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: inset)
        let previewTrailing = preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -inset)
        previewAboveLabel = preview.bottomAnchor.constraint(equalTo: label.topAnchor,
                                                            constant: -LayoutPickerView.Metrics.labelSpacing)
        previewToBottom = preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset)
        let labelBottom = label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -inset)
        NSLayoutConstraint.activate([
            previewTop,
            previewLeading,
            previewTrailing,
            previewAboveLabel,
            label.heightAnchor.constraint(equalToConstant: LayoutPickerView.Metrics.labelHeight),
            labelBottom,
            label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 1),
            label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -1),
        ])
    }

    func configure(choice: LayoutChoice, isCurrent: Bool, image: CGImage?, isEmpty: Bool, compact: Bool) {
        label.isHidden = compact
        if previewAboveLabel.isActive == compact {
            previewAboveLabel.isActive = !compact
            previewToBottom.isActive = compact
        }
        choiceID = choice.id
        card.isSelected = isCurrent
        card.clickEnabled = choice.allowed && !isCurrent

        label.stringValue = choice.label
        label.textColor = !choice.allowed ? .tertiaryLabelColor : isCurrent ? .labelColor : .secondaryLabelColor
        // Labels truncate to one line, and the rail has none: the tooltip always names the layout.
        view.toolTip = choice.consequence.isEmpty ? choice.label : choice.label + "\n" + choice.consequence
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(choice.label + (isCurrent ? ", current layout" : choice.allowed ? "" : ", not available"))

        preview.image = image
        preview.isEmpty = isEmpty
        card.picture = { [weak preview] in preview.map { $0.convert($0.pictureRect, to: $0.superview) } ?? .zero }
        preview.imageFraction = choice.allowed ? 1 : 0.45
    }
}

/// A tile, with the ring of the accent colour around the preview of the current layout.
private final class LayoutCardView: NSView {
    /// Where the preview is.
    var picture: () -> NSRect = { .zero }
    var isSelected = false {
        didSet { if oldValue != isSelected { needsDisplay = true } }
    }
    /// Whether a click reports a choice at all: allowed, and not the current layout.
    var clickEnabled = false {
        didSet { if oldValue != clickEnabled { needsDisplay = true } }
    }
    var isPressed = false {
        didSet { if oldValue != isPressed { needsDisplay = true } }
    }
    /// Called on a click inside the card (mouse down and up within its bounds).
    var click: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard clickEnabled else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let pressed = isPressed
        isPressed = false
        guard pressed, clickEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if NSMouseInRect(point, bounds, isFlipped) { click?() }
    }

    override func layout() {
        super.layout()
        if isSelected || isPressed { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected || isPressed else { return }
        let ring = NSBezierPath(roundedRect: picture().insetBy(dx: -2.5, dy: -2.5), xRadius: 5, yRadius: 5)
        if isPressed {
            NSColor.quaternaryLabelColor.setFill()
            ring.fill()
        }
        if isSelected {
            NSColor.controlAccentColor.setStroke()
            ring.lineWidth = 2
            ring.stroke()
        }
    }
}

/// The rendered preview of one layout, composited by a GPU `CALayer` aspect-fitted so a stale or missing ratio
/// never distorts the artwork, over a quiet placeholder while the batch renders.
private final class LayoutPreviewView: NSView {
    private let imageLayer = CALayer()
    private static let noActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
        "contents": NSNull(), "opacity": NSNull(), "hidden": NSNull(),
        "borderColor": NSNull(),
    ]

    var image: CGImage? {
        didSet {
            guard oldValue !== image else { return }
            syncLayer()
            needsDisplay = image == nil && !isEmpty
        }
    }
    /// Nothing is drawn, instead of the placeholder.
    var isEmpty = false {
        didSet {
            guard oldValue != isEmpty else { return }
            syncLayer()
            needsDisplay = image == nil
        }
    }
    /// How opaque the artwork draws: dimmed choices paint at a fraction.
    var imageFraction: CGFloat = 1 {
        didSet {
            guard oldValue != imageFraction else { return }
            imageLayer.opacity = Float(imageFraction)
        }
    }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        imageLayer.actions = Self.noActions
        imageLayer.contentsGravity = .resize
        imageLayer.cornerRadius = 3
        imageLayer.masksToBounds = true
        imageLayer.borderWidth = 0.5
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.isHidden = true
        layer?.addSublayer(imageLayer)
        updateBorderColor()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
        if image == nil { needsDisplay = true }
    }

    override func layout() {
        super.layout()
        syncLayer()
    }

    private func updateBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            imageLayer.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private func syncLayer() {
        if let image {
            imageLayer.frame = pictureRect
            imageLayer.contents = image
            imageLayer.opacity = Float(imageFraction)
            imageLayer.isHidden = false
        } else {
            imageLayer.isHidden = true
            imageLayer.contents = nil
        }
    }

    /// Where the layout is drawn in here.
    var pictureRect: NSRect { image.map { aspectFitRect(for: NSSize(width: $0.width, height: $0.height), in: bounds) } ?? bounds }

    override func draw(_ rect: NSRect) {
        if image == nil, isEmpty { return }
        if let image {
            // On-screen images are composited by `imageLayer`; only off-screen bitmap captures paint here.
            guard NSGraphicsContext.current?.isDrawingToScreen == false else { return }
            let place = pictureRect, shape = NSBezierPath(roundedRect: place, xRadius: 3, yRadius: 3)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            NSImage(cgImage: image, size: place.size).draw(in: place, from: .zero, operation: .sourceOver, fraction: imageFraction, respectFlipped: true,
                                                           hints: [.interpolation: NSImageInterpolation.high])
            NSColor.separatorColor.setStroke()
            shape.lineWidth = 1
            shape.stroke()
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        let place = pictureRect, shape = NSBezierPath(roundedRect: place, xRadius: 3, yRadius: 3)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor.quaternarySystemFill.setFill()
        place.fill(using: .sourceOver)
        if let symbol = NSImage(systemSymbolName: "square.grid.2x2", accessibilityDescription: nil) {
            drawSymbol(symbol, color: .tertiaryLabelColor, in: NSRect(x: bounds.midX - 10, y: bounds.midY - 10, width: 20, height: 20))
        }
        // Inside the clip half of the line shows: a hairline.
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSymbol(_ symbol: NSImage, color: NSColor, in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = symbol.withSymbolConfiguration(configuration) else { return }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        image.draw(in: aspectFitRect(for: size, in: rect), from: .zero, operation: .sourceOver,
                   fraction: 1, respectFlipped: true, hints: nil)
    }

    /// The largest rect of `rect` that keeps `size`'s aspect ratio, centered in it.
    private func aspectFitRect(for size: NSSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return NSRect(x: (rect.width - width) / 2, y: (rect.height - height) / 2, width: width, height: height)
    }
}
