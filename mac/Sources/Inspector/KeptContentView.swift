import AppKit

/// One line of a list of content that is set aside.
struct KeptContentRow: Equatable {
    /// A box it can go to, by its place among all of them.
    struct Target: Equatable {
        let index: Int
        let title: String
    }
    let name: String
    /// Where it was.
    let place: String
    /// The photo whose thumbnail shows; nil for a text.
    let photo: String?
    let targets: [Target]
    /// What the menu says instead of the boxes when there are none.
    let noTarget: String
}

/// A section of the Inspector with content that a layout change set aside, like Electron's `KeptContent` (Inspector.tsx): each photo or text with a menu of the
/// boxes it can go to, and Discard. Hidden while there is none, and in the compact rail.
@MainActor
final class KeptContentView: NSView {
    var onPlace: ((_ row: Int, _ target: Int) -> Void)?
    var onDiscard: ((_ row: Int) -> Void)?
    var onCollapsedChange: ((Bool) -> Void)?
    var thumbnailPath: ((String) -> String?)?

    /// The section is not for what the Inspector shows now.
    var suppressed = false { didSet { if suppressed != oldValue { update() } } }
    var collapsed = false { didSet { if collapsed != oldValue { update() } } }
    /// Whether a choice counts: not while one is carried out, after which the list is another.
    var isEnabled = true { didSet { for row in rowViews { row.isEnabled = isEnabled } } }
    private(set) var rows: [KeptContentRow] = []
    var title: String { titleLabel.stringValue }

    private static let headerHeight: CGFloat = 28, rowHeight: CGFloat = 62, inset: CGFloat = 8
    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private let titleLabel = NSTextField(labelWithString: "")
    private let separator = NSBox()
    private var rowViews: [KeptContentRowView] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleCollapsed)))
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.target = self
        disclosure.action = #selector(toggleCollapsed)
        separator.boxType = .separator
        for view in [separator, disclosure, titleLabel] { addSubview(view) }
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    func apply(title: String, rows next: [KeptContentRow]) {
        titleLabel.stringValue = title
        setAccessibilityLabel(title)
        disclosure.setAccessibilityLabel("Show " + title)
        if next != rows {
            rows = next
            for view in rowViews { view.removeFromSuperview() }
            rowViews = next.enumerated().map { index, row in
                let view = KeptContentRowView(row, image: row.photo.flatMap { thumbnailPath?($0) }.flatMap(NSImage.init(contentsOfFile:)))
                view.isEnabled = isEnabled
                view.onPlace = { [weak self] in self?.onPlace?(index, $0) }
                view.onDiscard = { [weak self] in self?.onDiscard?(index) }
                addSubview(view)
                return view
            }
        }
        update()
    }

    func contentHeight(width: CGFloat) -> CGFloat {
        Self.headerHeight + (collapsed ? 0 : Self.inset + CGFloat(rows.count) * Self.rowHeight)
    }

    @objc private func toggleCollapsed() {
        collapsed.toggle()
        onCollapsedChange?(collapsed)
    }
    private func update() {
        isHidden = rows.isEmpty || suppressed
        disclosure.state = collapsed ? .off : .on
        for view in rowViews { view.isHidden = collapsed }
        needsLayout = true
        invalidateInspectorLayout()
    }

    override func layout() {
        super.layout()
        separator.frame = NSRect(x: 0, y: Self.headerHeight - 1, width: bounds.width, height: 1)
        disclosure.frame = NSRect(x: 8, y: 6, width: 16, height: 16)
        titleLabel.frame = NSRect(x: 26, y: 6, width: max(0, bounds.width - 34), height: 16)
        for (index, view) in rowViews.enumerated() {
            view.frame = NSRect(x: 0, y: Self.headerHeight + Self.inset + CGFloat(index) * Self.rowHeight, width: bounds.width, height: Self.rowHeight)
        }
    }
}

@MainActor
private final class KeptContentRowView: NSView {
    var onPlace: ((Int) -> Void)?
    var onDiscard: (() -> Void)?
    var isEnabled = true {
        didSet {
            boxes.isEnabled = isEnabled && !row.targets.isEmpty
            discard.isEnabled = isEnabled
        }
    }
    private let row: KeptContentRow
    private let picture = NSImageView()
    private let name: NSTextField, place: NSTextField
    private let boxes = NSPopUpButton(frame: .zero, pullsDown: true)
    private let discard = NSButton(title: "Discard", target: nil, action: nil)

    init(_ row: KeptContentRow, image: NSImage?) {
        self.row = row
        (name, place) = (NSTextField(labelWithString: row.name), NSTextField(labelWithString: row.place))
        super.init(frame: .zero)
        picture.image = image ?? NSImage(systemSymbolName: row.photo == nil ? "doc.text" : "photo", accessibilityDescription: nil)
        picture.contentTintColor = .tertiaryLabelColor
        picture.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize: 11, weight: .medium)
        place.font = .systemFont(ofSize: 10)
        place.textColor = .secondaryLabelColor
        for label in [name, place] { label.lineBreakMode = .byTruncatingTail }
        name.toolTip = row.name
        // The first item of a menu that pulls down is its title.
        boxes.addItem(withTitle: row.targets.isEmpty ? row.noTarget : "Place in…")
        for target in row.targets {
            // Two boxes may have the same name: `addItem(withTitle:)` would keep one of them.
            let item = NSMenuItem(title: target.title, action: nil, keyEquivalent: "")
            item.tag = target.index
            boxes.menu?.addItem(item)
        }
        boxes.target = self
        boxes.action = #selector(placeChosen)
        boxes.setAccessibilityLabel("Place " + row.name + " in")
        discard.target = self
        discard.action = #selector(discardPressed)
        discard.setAccessibilityLabel("Discard " + row.name)
        for control in [boxes, discard] as [NSControl] {
            control.controlSize = .small
            control.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        discard.bezelStyle = .rounded
        for view in [picture, name, place, boxes, discard] { addSubview(view) }
        isEnabled = true
        boxes.isEnabled = !row.targets.isEmpty
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    @objc private func placeChosen() { if let item = boxes.selectedItem, boxes.indexOfSelectedItem > 0 { onPlace?(item.tag) } }
    @objc private func discardPressed() { onDiscard?() }

    override func layout() {
        super.layout()
        picture.frame = NSRect(x: 10, y: 2, width: 30, height: 30)
        let x: CGFloat = 48, width = max(0, bounds.width - x - 10), end = discard.intrinsicContentSize.width
        name.frame = NSRect(x: x, y: 0, width: width, height: 15)
        place.frame = NSRect(x: x, y: 15, width: width, height: 14)
        boxes.frame = NSRect(x: x - 2, y: 31, width: max(0, width - end - 4), height: 22)
        discard.frame = NSRect(x: bounds.width - 10 - end, y: 31, width: end, height: 22)
    }
}
