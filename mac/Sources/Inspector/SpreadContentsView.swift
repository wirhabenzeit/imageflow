import AppKit

/// One thing the selected sheet shows, as the document service's inspector state lists it (backend.ts
/// `inspectorContents`): a photo box with its photo's title, a text box with its file, a photo set with its
/// count and item boxes, or an element with its editor; plus the inline texts the layout marks on the page
/// (`kind == "text"`), which the layout preview geometry reports and the host adds before the boxes.
/// `page` names the page a split sheet draws it on. Clicking a row selects that element on the canvas, through
/// the editor bridge (`__imageflowSelect`).
struct SpreadContentItem: Codable, Equatable, Identifiable {
    let id: String
    /// "photo", "markdown", "photoSet" or "element", as the template declares the box.
    let kind: String
    let label: String
    /// What the box shows now: a title, a file name, "Empty", "No text", an editor's label.
    let value: String
    let page: String?
    /// The placed photo or text's source ID, for the row's thumbnail.
    var source: String?
    /// A photo set's items, each a photo box of its own.
    var items: [SpreadContentItem]?
    /// A photo set item beyond the set's `max`, which the page does not draw.
    var overLimit: Bool?
    /// An inline text's edit paths and occurrence on its page, for selecting the marked node on the canvas.
    var edits: [String]? = nil
    var occurrence: Int? = nil

    var isSet: Bool { kind == "photoSet" }
    var isElement: Bool { kind == "element" }
    var isText: Bool { kind == "text" }
}

/// The Inspector's On-this-spread section: the selected sheet's texts and photos with their values, like
/// Electron's `PanelSection` of `.content-item` rows (Inspector.tsx). Clicking a row selects that element on
/// the canvas — the live editor opens the same editor a click on the box itself would. A photo set is one
/// row that folds its item rows open, each selecting like a photo of its own.
///
/// The section folds like the Layout section above it (a disclosure header, the fold state remembered by the
/// host), and in the compact rail it has no header at all: a hairline divider below the layout column, then
/// the items as small icons, each named on hover (Electron's `.inspector-compact .content-list`).
@MainActor
final class SpreadContentsView: NSView {
    /// Called with the clicked item: the host asks the live editor to select it on the canvas.
    var onSelect: ((SpreadContentItem) -> Void)?
    /// Called when the disclosure header folds or unfolds the section, for the host to remember.
    var onCollapsedChange: ((Bool) -> Void)?
    /// The local thumbnail file of a placed photo, or nil; the strip's state knows the paths.
    var thumbnailPath: ((String) -> String?)?

    private enum Metrics {
        /// The header: the disclosure triangle and the title on their line, a hairline under it.
        static let headerHeight: CGFloat = 28
        static let headerInset: CGFloat = 8
        static let titleHeight: CGFloat = 16
        static let sectionInset: CGFloat = 8
        static let rowSpacing: CGFloat = 2
        /// A row: a 30 pt thumbnail column, a label line and a muted value line.
        static let rowHeight: CGFloat = 42
        static let setItemHeight: CGFloat = 38
        /// The compact rail: the divider below the layout column, then centred 36 pt icon cells.
        static let compactDividerInset: CGFloat = 8
        static let cellSize: CGFloat = 36
        static let cellSpacing: CGFloat = 4
    }

    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private let titleLabel = NSTextField(labelWithString: "On this spread")
    private let separator = ContentsSeparatorLine(frame: .zero)
    private let scrollView = InspectorSectionScrollView(frame: .zero)
    private let document = FlippedContainerView()
    private var items: [SpreadContentItem] = []
    private var itemsEmpty = true
    /// Hidden while the selected-photo section replaces the inspector; the section's own empty check still
    /// decides its visibility otherwise.
    var suppressed = false {
        didSet {
            guard suppressed != oldValue else { return }
            updateVisibility()
            invalidateInspectorLayout()
        }
    }
    /// The photo sets whose item rows are unfolded; kept across state refreshes.
    private var openSets: Set<String> = []
    private var rowViews: [SpreadContentRowView] = []
    private var thumbnails: [String: NSImage] = [:]

    /// The compact rail: no header, a divider, the items as icons.
    var compact = false {
        didSet {
            guard compact != oldValue else { return }
            updateChrome()
            rebuildRows()
        }
    }

    /// Whether the disclosure header has folded the list away. Never in the compact rail, which has no header.
    var collapsed = false {
        didSet {
            guard collapsed != oldValue else { return }
            updateChrome()
            invalidateInspectorLayout()
        }
    }

    private var showsList: Bool { compact || !collapsed }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityLabel("Spread contents")

        titleLabel.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        titleLabel.textColor = .labelColor
        // The title folds the section too, like a Finder sidebar heading.
        titleLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleCollapsed)))

        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.state = .on
        disclosure.target = self
        disclosure.action = #selector(toggleCollapsed)
        disclosure.setAccessibilityLabel("Show spread contents")

        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = document

        addSubview(separator)
        addSubview(disclosure)
        addSubview(titleLabel)
        addSubview(scrollView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    // MARK: - Public API

    /// Installs a state reply's contents: rows whose items keep their IDs only refresh in place (values,
    /// thumbnails, open sets), so a revision refresh never flashes or loses the scroll position. A sheet
    /// with nothing to list hides the section entirely, like Electron's guard on the whole PanelSection.
    func apply(_ state: InspectorState, inlineTexts: [SpreadContentItem] = []) {
        let next = inlineTexts + (state.contents ?? [])
        let sameItems = next.map(\.id) == items.map(\.id) && next.allSatisfy { item in
            item.items?.map(\.id) == items.first { $0.id == item.id }?.items?.map(\.id)
        }
        items = next
        let nextTitle = state.contentsTitle ?? "On this spread"
        if titleLabel.stringValue != nextTitle { titleLabel.stringValue = nextTitle }
        if sameItems {
            for row in rowViews { if let item = updated(row.item) { row.update(item: item) } }
        } else {
            rebuildRows()
        }
        itemsEmpty = next.isEmpty
        let wasHidden = isHidden
        updateVisibility()
        updateChrome()
        if wasHidden != isHidden || !sameItems { invalidateInspectorLayout() }
        needsLayout = true
    }

    private func updateVisibility() {
        isHidden = itemsEmpty || suppressed
    }

    /// The items last applied (checks read them back).
    var contentItems: [SpreadContentItem] { items }

    /// The section title last applied (checks read it back).
    var titleLabelText: String { titleLabel.stringValue }

    /// The height the whole section needs at `width`: the header and the rows it shows, or the compact rail's
    /// divider and icon rows. The pane caps the section at this, scrolling whatever does not fit.
    func contentHeight(width: CGFloat) -> CGFloat {
        guard !items.isEmpty else { return compact ? 0 : Metrics.headerHeight }
        guard showsList else { return Metrics.headerHeight }
        if compact { return compactContentHeight(width: width) }
        var height = Metrics.sectionInset + Metrics.rowSpacing
        for item in items {
            height += item.isSet && openSets.contains(item.id)
                ? Metrics.rowHeight + Metrics.rowSpacing + CGFloat(item.items?.count ?? 0) * (Metrics.setItemHeight + Metrics.rowSpacing)
                : Metrics.rowHeight + Metrics.rowSpacing
        }
        return Metrics.headerHeight + height + Metrics.sectionInset
    }

    // MARK: - Chrome and folding

    @objc private func toggleCollapsed() {
        guard !compact else { return }
        collapsed.toggle()
        onCollapsedChange?(collapsed)
    }

    private func updateChrome() {
        disclosure.state = collapsed ? .off : .on
        disclosure.isHidden = compact
        titleLabel.isHidden = compact
        scrollView.isHidden = !showsList
        needsLayout = true
    }

    /// The same item as the state last applied it, so a refresh keeps a row's identity while its value
    /// catches up; a set's item rows resolve through their set.
    private func updated(_ item: SpreadContentItem?) -> SpreadContentItem? {
        guard let item else { return nil }
        for candidate in items {
            if candidate.id == item.id { return candidate }
            if let member = candidate.items?.first(where: { $0.id == item.id }) { return member }
        }
        return item
    }

    // MARK: - Rows

    private func rebuildRows() {
        for row in rowViews { row.removeFromSuperview() }
        rowViews = []
        for item in items {
            let row = makeRow(item: item, indented: false)
            rowViews.append(row)
            if item.isSet, openSets.contains(item.id) {
                for member in item.items ?? [] { rowViews.append(makeRow(item: member, indented: true)) }
            }
        }
        needsLayout = true
    }

    private func makeRow(item: SpreadContentItem, indented: Bool) -> SpreadContentRowView {
        let row = SpreadContentRowView(item: item, cell: compact, indented: indented) { [weak self] source in
            self?.thumbnail(source: source)
        }
        row.onSelect = { [weak self, weak row] in
            guard let self, let row, let item = row.item else { return }
            if row.isCell {
                // In the rail every icon selects, a set's own icon included: its first item is what it shows.
                if item.isSet, let first = item.items?.first { self.onSelect?(first) } else { self.onSelect?(item) }
            } else if item.isSet {
                if self.openSets.contains(item.id) { self.openSets.remove(item.id) } else { self.openSets.insert(item.id) }
                self.rebuildRows()
                self.invalidateInspectorLayout()
            } else {
                self.onSelect?(item)
            }
        }
        document.addSubview(row)
        return row
    }

    /// The placed photo's thumbnail, decoded once per source and shared by every row and cell.
    private func thumbnail(source: String) -> NSImage? {
        if let cached = thumbnails[source] { return cached }
        guard let path = thumbnailPath?(source), let image = NSImage(contentsOfFile: path) else { return nil }
        thumbnails[source] = image
        return image
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let width = bounds.width
        if compact {
            disclosure.frame = .zero
            titleLabel.frame = .zero
            // The divider sits below the layout column's tiles, inset from the rail's edges.
            separator.frame = NSRect(x: Metrics.compactDividerInset, y: Metrics.compactDividerInset,
                                     width: max(0, width - Metrics.compactDividerInset * 2), height: 1)
            let scrollTop = Metrics.compactDividerInset + 1
            scrollView.frame = NSRect(x: 0, y: scrollTop, width: width, height: max(0, bounds.height - scrollTop))
            layoutCells(width: width)
        } else {
            let disclosureSize: CGFloat = 16
            disclosure.frame = NSRect(x: Metrics.headerInset, y: (Metrics.headerHeight - disclosureSize) / 2,
                                      width: disclosureSize, height: disclosureSize)
            let titleX = Metrics.headerInset + disclosureSize + 2
            titleLabel.frame = NSRect(x: titleX, y: (Metrics.headerHeight - Metrics.titleHeight) / 2,
                                      width: max(0, min(ceil(titleLabel.intrinsicContentSize.width) + 4, width - titleX - 8)),
                                      height: Metrics.titleHeight)
            separator.frame = NSRect(x: 0, y: Metrics.headerHeight - 1, width: width, height: 1)
            scrollView.frame = NSRect(x: 0, y: Metrics.headerHeight, width: width,
                                      height: max(0, bounds.height - Metrics.headerHeight))
            layoutRows(width: max(0, scrollView.contentSize.width))
        }
    }

    /// The list's rows under the header, in reading order; the document grows to hold them.
    private func layoutRows(width: CGFloat) {
        guard !compact else { return }
        var y = Metrics.sectionInset
        for row in rowViews {
            let height = row.isIndented ? Metrics.setItemHeight : Metrics.rowHeight
            row.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height + Metrics.rowSpacing
        }
        let documentHeight = max(y, scrollView.contentView.bounds.height)
        if abs(document.frame.height - documentHeight) > 0.5 || abs(document.frame.width - width) > 0.5 {
            document.setFrameSize(NSSize(width: width, height: documentHeight))
        }
    }

    /// The compact rail's icons: as many cells as fit, centred, wrapping to further rows.
    private func layoutCells(width: CGFloat) {
        let inner = max(0, width - Metrics.compactDividerInset * 2)
        let across = max(1, Int((inner + Metrics.cellSpacing) / (Metrics.cellSize + Metrics.cellSpacing)))
        let used = CGFloat(across) * Metrics.cellSize + CGFloat(across - 1) * Metrics.cellSpacing
        let lead = Metrics.compactDividerInset + (inner - used) / 2
        let top = Metrics.sectionInset
        for (index, row) in rowViews.enumerated() {
            let column = CGFloat(index % across)
            let line = CGFloat(index / across)
            row.frame = NSRect(x: lead + column * (Metrics.cellSize + Metrics.cellSpacing),
                               y: top + line * (Metrics.cellSize + Metrics.cellSpacing),
                               width: Metrics.cellSize, height: Metrics.cellSize)
        }
        let lines = (max(1, rowViews.count) + across - 1) / across
        let documentHeight = max(top + CGFloat(lines) * Metrics.cellSize + CGFloat(lines - 1) * Metrics.cellSpacing + Metrics.sectionInset, scrollView.contentView.bounds.height)
        if abs(document.frame.height - documentHeight) > 0.5 || abs(document.frame.width - width) > 0.5 {
            document.setFrameSize(NSSize(width: width, height: documentHeight))
        }
    }

    private func compactContentHeight(width: CGFloat) -> CGFloat {
        let inner = max(0, width - Metrics.compactDividerInset * 2)
        let across = max(1, Int((inner + Metrics.cellSpacing) / (Metrics.cellSize + Metrics.cellSpacing)))
        let lines = (max(1, items.count) + across - 1) / across
        return Metrics.compactDividerInset + 1 + Metrics.sectionInset + CGFloat(lines) * Metrics.cellSize
            + CGFloat(lines - 1) * Metrics.cellSpacing + Metrics.sectionInset
    }
}

// MARK: - Rows

/// One content row: a thumbnail or kind glyph, the label and the value it shows, and the pencil a
/// click-to-edit list ends with; a set ends with the chevron that folds its items instead. As a compact-rail
/// cell it draws just the glyph, centred, with the label and value on hover. The row answers clicks itself.
@MainActor
private final class SpreadContentRowView: NSView {
    private(set) var item: SpreadContentItem?
    private(set) var isCell = false
    private(set) var isIndented = false
    var onSelect: (() -> Void)?
    private let thumbnail: (String) -> NSImage?
    private var hovered = false {
        didSet { if oldValue != hovered { needsDisplay = true } }
    }
    private var pressed = false {
        didSet { if oldValue != pressed { needsDisplay = true } }
    }

    init(item: SpreadContentItem, cell: Bool, indented: Bool, thumbnail: @escaping (String) -> NSImage?) {
        self.item = item
        self.isCell = cell
        self.isIndented = indented
        self.thumbnail = thumbnail
        super.init(frame: .zero)
        update(item: item)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func update(item: SpreadContentItem) {
        let previous = self.item
        self.item = item
        toolTip = "\(item.label)\(item.value.isEmpty ? "" : " · \(item.value)")"
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.isSet && !isCell ? "\(item.label), \(item.items?.count ?? 0) photos" : "Edit \(item.label)")
        if previous?.label != item.label || previous?.value != item.value || previous?.source != item.source {
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // One area that follows the row wherever the list lays it out.
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) {
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        let wasPressed = pressed
        pressed = false
        guard wasPressed else { return }
        let point = convert(event.locationInWindow, from: nil)
        if NSMouseInRect(point, bounds, isFlipped) { onSelect?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item, bounds.width > 4, bounds.height > 4 else { return }
        if pressed {
            NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        } else if hovered {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
        }
        if isCell {
            drawCell(item)
            return
        }
        drawRow(item)
    }

    /// The compact rail's icon: the placed photo's thumbnail or the kind's glyph, centred in the cell.
    private func drawCell(_ item: SpreadContentItem) {
        let glyph = NSRect(x: bounds.midX - 15, y: bounds.midY - 12, width: 30, height: 24)
        if item.isText {
            drawTextTile(in: glyph)
            return
        }
        let placed = item.isSet ? item.items?.first?.source : item.source
        if let source = placed, let image = thumbnail(source) {
            drawFitted(image, in: glyph)
        } else if let symbol = Self.symbol(for: item, filled: placed != nil) {
            drawSymbol(symbol, color: item.overLimit == true ? .systemOrange : .tertiaryLabelColor, in: glyph)
        }
    }

    /// The list's row: the thumbnail column, the label with its value under it, and the trailing mark for a set.
    private func drawRow(_ item: SpreadContentItem) {
        let inset: CGFloat = isIndented ? 10 + 18 : 10
        let glyph = NSRect(x: inset, y: (bounds.height - 24) / 2, width: 30, height: 24)
        if item.isText {
            drawTextTile(in: glyph)
        } else {
            let placed = item.source.flatMap { thumbnail($0) }
            if let placed {
                drawFitted(placed, in: glyph)
            } else if let symbol = Self.symbol(for: item, filled: true) {
                drawSymbol(symbol, color: item.overLimit == true ? .systemOrange : .tertiaryLabelColor, in: glyph)
            }
        }

        let textX = inset + 38
        let textWidth = max(0, bounds.width - textX - (item.isSet ? 26 : 10))
        let label = NSAttributedString(string: item.label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor,
        ])
        let valueColor: NSColor = item.overLimit == true ? .systemOrange : .secondaryLabelColor
        let value = NSAttributedString(string: item.value, attributes: [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: valueColor,
        ])
        let labelHeight = label.size().height
        let valueHeight = item.value.isEmpty ? 0 : value.size().height + 1
        let labelY = (bounds.height - labelHeight - valueHeight) / 2
        label.draw(in: NSRect(x: textX, y: labelY, width: textWidth, height: labelHeight + 2))
        if !item.value.isEmpty {
            value.draw(in: NSRect(x: textX, y: labelY + labelHeight + 1, width: textWidth, height: value.size().height + 2))
        }

        // A set ends with the chevron that folds its items. Other rows need no trailing mark: clicking the row
        // already opens its editor on the canvas, and a decorative pencil only added noise.
        if item.isSet {
            let markSize: CGFloat = 12
            let mark = NSRect(x: bounds.width - markSize - 8, y: (bounds.height - markSize) / 2, width: markSize, height: markSize)
            let markName = item.items?.isEmpty == false ? "chevron.down" : "chevron.right"
            if let markImage = NSImage(systemSymbolName: markName, accessibilityDescription: nil) {
                drawSymbol(markImage, color: hovered ? .secondaryLabelColor : .tertiaryLabelColor, in: mark)
            }
        }
    }

    /// An inline text's "Aa" placeholder tile, like Electron's `content-kind` mark.
    private func drawTextTile(in rect: NSRect) {
        NSColor.quaternaryLabelColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        let text = NSAttributedString(string: "Aa", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    /// The glyph a kind shows: the photo, text, set and element marks, as the editor's own list marks them
    /// (Inspector.tsx's `picture`, `document` and `cog` icons).
    private static func symbol(for item: SpreadContentItem, filled: Bool) -> NSImage? {
        let name: String
        switch item.kind {
        case "photo": name = filled ? "photo" : "photo.badge.plus"
        case "markdown": name = "doc.text"
        case "photoSet": name = "photo.on.rectangle.angled"
        default: name = "gearshape"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    private func drawFitted(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let fitted = NSRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2,
                            width: size.width * scale, height: size.height * scale)
        image.draw(in: fitted, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
    }

    private func drawSymbol(_ symbol: NSImage, color: NSColor, in rect: NSRect) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = symbol.withSymbolConfiguration(configuration) else { return }
        drawFitted(image, in: rect)
    }
}

/// The section's hairline: under the header when expanded, the divider above the icons in the rail.
private final class ContentsSeparatorLine: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ rect: NSRect) {
        NSColor.separatorColor.setFill()
        bounds.fill()
    }
}

/// The rows' container, flipped so the list grows downwards from the header.
@MainActor
private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
}
