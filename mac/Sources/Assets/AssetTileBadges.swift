import AppKit
import ImageFlowUI
import UniformTypeIdentifiers

// The tile chrome the strip's three tile kinds share (C-1): no card, a rounded shape, the selection ring,
// and the badges a photo carries — where it comes from (C-2), how often the book uses it, when it was
// taken (C-11) and the marks a person curates by. The Electron counterparts are `.source-item`,
// `.badge`, `.source-origin-tile`, `.source-marks-tile` and `.photo-capture-time` (src/styles.css).

/// The corner radius of every strip tile, the Electron tile's 6 px.
enum AssetTileShape {
    static let cornerRadius: CGFloat = 6
}

/// The book's serif face the text cards preview in (the Electron `.source-excerpt`'s Georgia), with a
/// system-serif fallback where this Mac lacks it.
let assetSerifFont = NSFont(name: "Georgia", size: 10.5)
    ?? NSFont(name: "Times New Roman", size: 10.5)
    ?? NSFont.systemFont(ofSize: 10.5)

/// "Page 3" for a placed asset, "Not placed" (muted) otherwise.
func assetUsageText(usage: String, unused: Bool) -> (text: String, placed: Bool) {
    let placed = !unused && !usage.isEmpty
    return (placed ? usage : "Not placed", placed)
}

/// The selection hook shared by the strip's tiles: the ring draws without AppKit's default emphasis.
@MainActor
protocol AssetTile: NSCollectionViewItem {
    func setCardSelected(_ selected: Bool)
}

/// The ring of a selected tile, as Photos has it: 3 pt in the accent colour along the tile's edge, grey in a window that is not in
/// use, and a line of the panel's own colour inside it, which parts it from a picture of the same colour. It lies over the picture,
/// which fills the tile, and under the badges.
@MainActor
final class AssetSelectionRing: NSView {
    static let width: CGFloat = 3, gap: CGFloat = 1
    /// Whether the window is the one in use.
    private(set) var isEmphasized = false
    private var watched: [any NSObjectProtocol] = []

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watched.forEach(NotificationCenter.default.removeObserver)
        watched = window.map { window in
            [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }
            }
        } ?? []
        refresh()
    }

    private func refresh() {
        isEmphasized = window?.isMainWindow == true
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        func stroke(_ color: NSColor, _ width: CGFloat, from edge: CGFloat) {
            let inset = edge + width / 2, radius = max(0, AssetTileShape.cornerRadius - inset)
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
            color.setStroke()
            path.lineWidth = width
            path.stroke()
        }
        guard bounds.width > 12, bounds.height > 12 else { return }
        stroke(.windowBackgroundColor, Self.gap, from: Self.width)
        stroke(isEmphasized ? .controlAccentColor : .systemGray, Self.width, from: 0)
    }
}

/// A tile's own background: the rounded shape behind the picture with a hairline, and the ring while it is selected.
/// Nothing else — the photo fills it edge to edge.
@MainActor
final class AssetTileView: NSView {
    var isSelected = false {
        didSet {
            guard oldValue != isSelected else { return }
            ring.isHidden = !isSelected
            needsDisplay = true
        }
    }
    let ring = AssetSelectionRing(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        ring.isHidden = true
        ring.frame = bounds
        ring.autoresizingMask = [.width, .height]
        addSubview(ring)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Places what is on the tile, for one whose content depends on its height.
    var onLayout: ((NSRect) -> Void)?

    override func layout() {
        super.layout()
        onLayout?(bounds)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        guard rect.width > 1, rect.height > 1 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: AssetTileShape.cornerRadius, yRadius: AssetTileShape.cornerRadius)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        if isSelected {
            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            path.fill()
        } else {
            NSColor.labelColor.withAlphaComponent(0.14).setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// A small pill of text over a photo, as the Electron strip's dark `#000b` chips read: the capture time
/// and the curation marks.
@MainActor
final class AssetPhotoChip: NSView {
    private let label = NSTextField(labelWithString: "")
    /// What the chip is about, for checks.
    var name = "time"
    /// The text the chip shows, empty while hidden (checks read it).
    var shownText: String { isHidden ? "" : label.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 15),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The chip's text, or nil to hide it. The width follows the text up to `maxWidth`.
    func configure(text: String?, maxWidth: CGFloat) {
        guard let text else {
            isHidden = true
            return
        }
        label.stringValue = text
        isHidden = false
        let width = min(maxWidth, ceil(label.intrinsicContentSize.width) + 10)
        setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.deactivate(widthConstraints)
        widthConstraints = [widthAnchor.constraint(equalToConstant: width)]
        NSLayoutConstraint.activate(widthConstraints)
    }

    private var widthConstraints: [NSLayoutConstraint] = []

    override func draw(_ rect: NSRect) {
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

/// The curation marks a photo carries, one dark chip at its bottom right: the mark's symbol in white with
/// the colour label's swatch beside it (Electron's `.source-marks-tile`).
@MainActor
final class AssetMarkChip: NSView {
    private let symbolView = NSImageView()
    private let colorDot = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for subview in [symbolView, colorDot] {
            subview.setAccessibilityElement(false)
            subview.translatesAutoresizingMaskIntoConstraints = false
            subview.isHidden = true
            addSubview(subview)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 15),
            symbolView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            symbolView.centerYAnchor.constraint(equalTo: centerYAnchor),
            colorDot.leadingAnchor.constraint(equalTo: symbolView.trailingAnchor, constant: 3),
            colorDot.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            colorDot.centerYAnchor.constraint(equalTo: centerYAnchor),
            colorDot.widthAnchor.constraint(equalToConstant: 8),
            colorDot.heightAnchor.constraint(equalToConstant: 8)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The mark's SF symbol name and the colour label's dot, either optional; both nil hides the chip.
    func configure(symbol: String?, color: NSColor?) {
        if let symbol {
            let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .bold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [NSColor.white]))
            symbolView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        }
        symbolView.isHidden = symbol == nil
        colorDot.image = color.map { dotImage($0) }
        colorDot.isHidden = color == nil
        isHidden = symbol == nil && color == nil
    }

    private func dotImage(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            NSColor.white.withAlphaComponent(0.5).setStroke()
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            ring.lineWidth = 0.8
            ring.stroke()
            return true
        }
    }

    override func draw(_ rect: NSRect) {
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

/// The use-count badge at a tile's top right (C-1): a checkmark once, "3×" oftener, in the accent colour
/// on the control surface — the Electron strip's `.badge`.
@MainActor
final class AssetCountBadge: NSView {
    private let label = NSTextField(labelWithString: "")
    /// The text the badge shows, empty while hidden (checks read it).
    var shownText: String { isHidden ? "" : label.stringValue }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 16),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The count the book uses the asset, or nil to hide the badge. One use reads as a checkmark.
    func configure(uses: Int?) {
        guard let uses, uses > 0 else {
            isHidden = true
            return
        }
        label.stringValue = uses == 1 ? "✓" : "\(uses)×"
        label.textColor = .controlAccentColor
        isHidden = false
        NSLayoutConstraint.deactivate(widthConstraints)
        widthConstraints = [widthAnchor.constraint(equalToConstant: uses == 1 ? 16 : ceil(label.intrinsicContentSize.width) + 8)]
        NSLayoutConstraint.activate(widthConstraints)
    }

    private var widthConstraints: [NSLayoutConstraint] = []

    override func draw(_ rect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
}

/// Where an asset comes from, one small mark (C-2): a book for the package, a chain for a linked file,
/// and for a photo of Lightroom Classic or Apple Photos that app's own icon, or "Lr" and a flower where the app is not on this
/// Mac (SourceBadge.tsx).
@MainActor
final class AssetSourceBadge: NSView {
    enum Origin: String {
        case package, linked, lightroom, photos, other

        init(provider: String?) {
            switch provider {
            case "package", "linked", "lightroom", "photos": self = Origin(rawValue: provider ?? "other") ?? .other
            default: self = .other
            }
        }

        var title: String {
            switch self {
            case .package: "In book"
            case .linked: "Linked file"
            case .lightroom: "Lightroom Classic"
            case .photos: "Apple Photos"
            case .other: "External source"
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(provider: String?) {
        origin = Origin(provider: provider)
        needsDisplay = true
        toolTip = origin.title
        setAccessibilityLabel(origin.title)
    }

    private var origin: Origin = .package

    /// The icons of the apps on this Mac, asked for once.
    static let appIcons: [Origin: NSImage] = {
        var icons: [Origin: NSImage] = [:]
        // Lightroom Classic where its installer puts it, as desktop/main.ts looks for it.
        let apps = [(Origin.lightroom, "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"), (.photos, "/System/Applications/Photos.app")]
        for (origin, path) in apps where FileManager.default.fileExists(atPath: path) { icons[origin] = NSWorkspace.shared.icon(forFile: path) }
        return icons
    }()
    /// Whether the marks stand in for the apps' icons, for tests.
    var drawsMarks = false
    /// What the badge shows, as an image for a button.
    static func image(for provider: String, size: CGFloat = 14) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let badge = AssetSourceBadge(frame: rect)
            badge.origin = Origin(provider: provider)
            badge.draw(rect)
            return true
        }
    }

    override func draw(_ rect: NSRect) {
        let bounds = self.bounds
        if !drawsMarks, let icon = Self.appIcons[origin] {
            icon.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            return
        }
        switch origin {
        case .lightroom:
            NSColor(calibratedRed: 0, green: 0.12, blue: 0.21, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
            drawText("Lr", color: NSColor(calibratedRed: 0.19, green: 0.66, blue: 1, alpha: 1))
        case .photos:
            NSColor(calibratedWhite: 0.23, alpha: 1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
            drawFlower(color: .white)
        default:
            NSColor.controlBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
            let symbol: (Origin) -> String = { $0 == .package ? "book.fill" : $0 == .linked ? "link" : "externaldrive" }
            drawSymbol(named: symbol(origin), color: origin == .linked ? .controlAccentColor : .secondaryLabelColor)
        }
    }

    private func drawText(_ text: String, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .bold), .foregroundColor: color
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
    }

    private func drawSymbol(named name: String, color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
            return
        }
        let target = assetAspectFitRect(for: image.size, in: bounds.insetBy(dx: 1.5, dy: 1.5))
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    /// Apple Photos' flower: six petals around the centre, as SourceBadge.tsx outlines it.
    private func drawFlower(color: NSColor) {
        color.setStroke()
        for step in 0..<6 {
            let petal = NSBezierPath(ovalIn: NSRect(x: -1.4, y: 0.7, width: 2.8, height: 4.2)), turn = NSAffineTransform()
            turn.translateX(by: bounds.midX, yBy: bounds.midY)
            turn.rotate(byDegrees: CGFloat(step) * 60)
            petal.transform(using: turn as AffineTransform)
            petal.lineWidth = 0.9
            petal.stroke()
        }
    }
}

/// The heading band above each grouped run of photos (C-10), drawn over the tiles' top inset: the day or
/// gap with its count, Electron's `.photo-group-heading` (sticky at the strip's left while its group
/// scrolls by). A click selects the group's photos, as the heading button does there.
@MainActor
final class AssetHeadingOverlay: NSView {
    /// The heading of one section: its label ("Sat 22 Mar"), its count ("1 photo"), and the section's
    /// index in the collection.
    struct Heading {
        let label: String
        let count: String
        let section: Int
    }

    var headings: [Heading] = []
    /// A click on a heading selects that section's assets.
    var onSelectSection: ((Int) -> Void)?
    weak var collection: NSCollectionView?
    /// The band the headings draw in, 0 while the strip does not group.
    var bandHeight: CGFloat = 0 {
        didSet { if oldValue != bandHeight { needsDisplay = true } }
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Each section's horizontal span, from the layout's own item attributes.
    private func spans() -> [Int: (minX: CGFloat, maxX: CGFloat)] {
        guard let collection, let layout = collection.collectionViewLayout else { return [:] }
        var spans: [Int: (minX: CGFloat, maxX: CGFloat)] = [:]
        for attribute in (layout.layoutAttributesForElements(in: visibleRect) ?? [])
        where attribute.representedElementCategory == .item {
            guard let section = attribute.indexPath?.section else { continue }
            if let span = spans[section] {
                spans[section] = (min(span.minX, attribute.frame.minX), max(span.maxX, attribute.frame.maxX))
            } else {
                spans[section] = (attribute.frame.minX, attribute.frame.maxX)
            }
        }
        return spans
    }

    /// Only the headings' own band takes clicks; everywhere else the tiles underneath keep theirs.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bandHeight > 0, point.y >= 0, point.y <= bandHeight else { return nil }
        let spans = spans()
        return headings.contains { heading in
            guard let span = spans[heading.section] else { return false }
            return point.x >= span.minX - 2 && point.x <= span.maxX + 2
        } ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bandHeight > 0, point.y >= 0, point.y <= bandHeight else { return }
        let spans = spans()
        let clicked = headings.first { heading in
            guard let span = spans[heading.section] else { return false }
            return point.x >= span.minX - 2 && point.x <= span.maxX + 2
        }
        if let clicked { onSelectSection?(clicked.section) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bandHeight > 0, let collection, let layout = collection.collectionViewLayout else { return }
        let spans = spans()
        for heading in headings {
            guard let span = spans[heading.section], span.maxX >= visibleRect.minX else { continue }
            // Sticky like Electron's: the label holds at the strip's left edge while its group passes.
            let x = min(max(span.minX, visibleRect.minX + 2), span.maxX)
            let label = NSAttributedString(string: heading.label, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor
            ])
            let count = NSAttributedString(string: " · " + heading.count, attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor
            ])
            let text = NSMutableAttributedString(attributedString: label)
            text.append(count)
            text.draw(at: NSPoint(x: x, y: (bandHeight - 12) / 2))
        }
    }
}

/// What a photo tile shows besides its picture: the badges View settings and the book's own sources decide.
struct AssetTileDetail: Equatable {
    /// The badge for where the photo comes from, only while the book's assets come from several sources (C-2).
    var showSourceBadge = false
    /// Whether the capture time chip shows at all (View → Show Capture Time).
    var showCaptureTime = false
    /// The time alone, the day's heading already naming the date (C-11).
    var timeOnly = false
    /// The tile is taller than its thumbnail is sharp at.
    var isLarge = false
    var hiddenMarks: Set<AssetViewOptions.Mark> = []
}

/// The photo's own picture, filling its tile edge to edge with rounded corners (C-1): nothing but the
/// image, a subtle placeholder while the decode runs and a quiet failure mark after one.
@MainActor
final class AssetThumbnailView: NSView {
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

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: AssetTileShape.cornerRadius, yRadius: AssetTileShape.cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let image {
            // The tile keeps the preview's own shape, so a fill shows every pixel the decode produced; a
            // slight mismatch crops rather than letterboxing, as the Electron strip's object-fit does.
            let target = assetAspectFillRect(for: NSSize(width: image.width, height: image.height), in: bounds)
            let picture = NSImage(cgImage: image, size: bounds.size)
            picture.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1.0,
                         respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        // A subtle placeholder while the decode runs, and a quiet failure mark after one.
        NSColor.quaternaryLabelColor.withAlphaComponent(0.10).setFill()
        bounds.fill()
        let symbolName = loadState == .failed ? "exclamationmark.triangle" : "photo.on.rectangle.angled"
        let icon = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        if let icon {
            drawSymbol(icon, pointSize: 22, weight: .regular, color: .tertiaryLabelColor,
                       in: NSRect(x: bounds.midX - 20, y: bounds.midY - 20, width: 40, height: 40))
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawSymbol(_ symbol: NSImage, pointSize: CGFloat, weight: NSFont.Weight,
                            color: NSColor, in rect: NSRect) {
        let base = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let palette = NSImage.SymbolConfiguration(paletteColors: [color])
        let configuration = base.applying(palette)
        guard let image = symbol.withSymbolConfiguration(configuration) else { return }
        let target = assetAspectFitRect(for: image.size, in: rect)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
    }
}

/// The largest rect of `size`'s aspect ratio that covers `rect`, centered: what object-fit: cover crops.
func assetAspectFillRect(for size: NSSize, in rect: NSRect) -> NSRect {
    guard size.width > 0, size.height > 0 else { return rect }
    let scale = max(rect.width / size.width, rect.height / size.height)
    let scaled = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(x: rect.midX - scaled.width / 2, y: rect.midY - scaled.height / 2,
                  width: scaled.width, height: scaled.height)
}

/// One photo as a tile (C-1): the picture fills the tile edge to edge with rounded corners and the
/// selection ring; no text under it. The badges it carries: the use count top right, where it comes from
/// top left (C-2), the capture time bottom left (C-11) and the curation marks bottom right.
@MainActor
final class AssetPhotoItem: NSCollectionViewItem, AssetTile {
    /// The badges stay clear of the selection ring.
    private static let badgeInset: CGFloat = 6
    let thumbnailView = AssetThumbnailView(frame: .zero)
    private let countBadge = AssetCountBadge(frame: .zero)
    private let sourceBadge = AssetSourceBadge(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private let timeChip = AssetPhotoChip(frame: .zero)
    private let markChip = AssetMarkChip(frame: .zero)
    /// What is wrong with the photo, above its time.
    private let stateChip = AssetPhotoChip(frame: .zero)
    private var stateBottom: NSLayoutConstraint!
    private var tileView: AssetTileView!
    private(set) var assetID: String?
    private(set) var configuredPath: String?
    private var isLarge = false

    override func loadView() {
        let tile = AssetTileView(frame: .zero)
        tileView = tile
        view = tile

        for subview in [thumbnailView, countBadge, sourceBadge, timeChip, markChip, stateChip] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(subview, positioned: subview === thumbnailView ? .below : .above, relativeTo: subview === thumbnailView ? tile.ring : nil)
        }
        stateChip.name = "state"
        stateBottom = stateChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor)
        NSLayoutConstraint.activate([
            // The picture fills the tile; the ring and the rounded corners belong to the tile itself.
            thumbnailView.topAnchor.constraint(equalTo: tile.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: tile.bottomAnchor),

            countBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: Self.badgeInset),
            countBadge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -Self.badgeInset),
            sourceBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: Self.badgeInset),
            sourceBadge.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: Self.badgeInset),
            sourceBadge.widthAnchor.constraint(equalToConstant: 16),
            sourceBadge.heightAnchor.constraint(equalToConstant: 16),

            timeChip.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: Self.badgeInset),
            timeChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -Self.badgeInset),
            stateChip.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: Self.badgeInset),
            stateBottom,
            markChip.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -Self.badgeInset),
            markChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -Self.badgeInset)
        ])
    }

    func configure(photo: PhotoAsset, at index: Int, selected: Bool, detail: AssetTileDetail) {
        let previousID = assetID
        assetID = photo.id
        isLarge = detail.isLarge
        tileView.isSelected = selected
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: photo.id)

        // No text under the photo (C-1): what the pill used to say is the tooltip's and the menu's now.
        countBadge.configure(uses: photo.places?.count)
        sourceBadge.configure(provider: photo.provider)
        sourceBadge.isHidden = !detail.showSourceBadge
        let capture = detail.showCaptureTime
            ? (detail.timeOnly ? AssetListing.captureTimeOnly(photo.captured) : AssetListing.captureLabel(photo.captured))
            : nil
        timeChip.configure(text: capture.map { photo.capturedEstimated == true ? "~" + $0 : $0 }, maxWidth: 96)
        configureMarks(for: photo, hidden: detail.hiddenMarks)
        let state = assetStateLabel(photo.sourceState, isPending: photo.sourcePending == true, problem: photo.sourceProblem, isOutOfDate: photo.sourceOutOfDate == true)
        stateChip.configure(text: state, maxWidth: 96)
        stateBottom.constant = -Self.badgeInset - (capture == nil ? 0 : 17)

        let (usageText, placed) = assetUsageText(usage: photo.usage, unused: photo.unused)
        let label = (placed ? "\(photo.title), \(usageText)" : "\(photo.title), not placed") + (state.map { ", " + $0 } ?? "")
        view.setAccessibilityLabel(capture.map { label + ", " + $0 } ?? label)
        view.setAccessibilityIdentifier("assets.photo.\(index)")
        // Names, never the place on the disk: that may be a preview in a cache.
        view.toolTip = [photo.title, photo.fileName == photo.title ? nil : photo.fileName, usageText, capture, state.map { photo.sourceProblem ?? $0 }]
            .compactMap { $0 }.joined(separator: "\n")

        configureThumbnail(photo: photo, previousID: previousID)
        if detail.isLarge { sharpen(photo) }
    }

    /// Over the thumbnail, which stands until the photo's own file is decoded. One that is not here (Lightroom's, Photos'), or whose format
    /// takes long, keeps the thumbnail.
    private func sharpen(_ photo: PhotoAsset) {
        guard let path = photo.originalPath, photo.sourceState ?? "available" == "available",
              ["jpg", "jpeg", "png", "heic", "webp"].contains((path as NSString).pathExtension.lowercased()) else { return }
        AssetThumbnailCache.large.request(path: path) { [weak self] image in
            guard let self, let image, self.assetID == photo.id, self.isLarge else { return }
            (self.thumbnailView.image, self.thumbnailView.loadState) = (image, .loaded)
        }
    }

    /// One mark in the bottom-right chip — flag first, then favourite, then stars — and the colour label
    /// beside it, as the marks a person curates by (Electron's `.source-marks-tile`).
    private func configureMarks(for photo: PhotoAsset, hidden: Set<AssetViewOptions.Mark>) {
        let flag = hidden.contains(.flag) ? nil : photo.flag
        var symbol: String?
        if flag == "pick" { symbol = "flag.fill" }
        else if flag == "reject" { symbol = "xmark.circle.fill" }
        else if photo.favorite == true, !hidden.contains(.heart) { symbol = "heart.fill" }
        else if let rating = photo.rating, rating > 0, !hidden.contains(.stars) { symbol = rating >= 5 ? "star.fill" : "\(min(rating, 4)).circle.fill" }
        let color = hidden.contains(.color) ? nil : photo.color.flatMap(AssetColorLabel.init(rawValue:)).map(assetLabelColor)
        markChip.configure(symbol: symbol, color: color)
        // As Lightroom Classic shows a rejected photo.
        thumbnailView.alphaValue = flag == "reject" ? 0.45 : 1
    }

    /// Same asset, same file: keep the pixels. Same asset, new file (a refreshed preview): decode in the
    /// background and swap when ready, so the tile never falls back to a placeholder. Another asset:
    /// placeholder until its decode lands.
    private func configureThumbnail(photo: PhotoAsset, previousID: String?) {
        let path = photo.thumbnailPath ?? photo.originalPath
        configuredPath = path
        if previousID != photo.id {
            thumbnailView.image = nil
            thumbnailView.loadState = path == nil ? .failed : .loading
        }
        // A photo whose preview is still being fetched shows as loading, not as failed.
        if path == nil { thumbnailView.loadState = photo.sourcePending == true ? .loading : .failed }
        guard let path else { return }
        if let image = AssetThumbnailCache.shared.cachedImage(for: path) {
            thumbnailView.image = image
            thumbnailView.loadState = .loaded
            return
        }
        guard !AssetThumbnailCache.shared.hasFailed(path) else {
            if previousID != photo.id { thumbnailView.loadState = .failed }
            return
        }
        AssetThumbnailCache.shared.request(path: path) { [weak self] image in
            guard let self, self.assetID == photo.id, self.configuredPath == path else { return }
            self.thumbnailView.image = image
            self.thumbnailView.loadState = image == nil ? .failed : .loaded
        }
    }

    func setCardSelected(_ selected: Bool) {
        tileView.isSelected = selected
    }
}

/// A label of a card: it never draws outside its frame.
@MainActor
private func cardLabel(_ size: CGFloat, _ weight: NSFont.Weight = .regular, color: NSColor = .labelColor, truncating: NSLineBreakMode = .byTruncatingTail) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    (label.textColor, label.lineBreakMode, label.maximumNumberOfLines, label.clipsToBounds) = (color, truncating, 1, true)
    return label
}

/// What is wrong with a card's source, before the rest of its last line, as Electron's warning badge: in orange where somebody has to act.
@MainActor
private func cardLine(state: String?, _ rest: [String], alignment: NSTextAlignment = .natural) -> NSAttributedString {
    let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), style = NSMutableParagraphStyle()
    (style.lineBreakMode, style.alignment) = (.byTruncatingTail, alignment)
    let line = NSMutableAttributedString(string: (state.map { _ in " · " } ?? "") + rest.joined(separator: " · "), attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
    if let state { line.insert(NSAttributedString(string: state, attributes: [.font: font, .foregroundColor: NSColor.systemOrange]), at: 0) }
    line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
    return line
}

/// One text as a card, as Electron's `.source-text`: its name with the pencil, how it goes on in the book's serif face, and one plain line
/// "620 words · Pages 6–7, 14–15". Electron names the card by the file and begins the excerpt with the text's heading. Here the
/// heading is the name, said once, and the file's name stands small below it where the card is tall enough.
@MainActor
final class AssetTextItem: NSCollectionViewItem, AssetTile {
    private let titleLabel = cardLabel(12, .semibold)
    private let editButton = NSButton()
    private let sourceBadge = AssetSourceBadge(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
    private let fileNameLabel = cardLabel(10, color: .tertiaryLabelColor, truncating: .byTruncatingMiddle)
    private let excerptLabel = NSTextField(wrappingLabelWithString: "")
    private let footerLabel = cardLabel(10, color: .secondaryLabelColor)
    private var tileView: AssetTileView!

    /// The parts of the card, for checks.
    var parts: [(name: String, text: String, view: NSView)] {
        [("title", titleLabel.stringValue, titleLabel as NSView), ("edit", "", editButton), ("file", fileNameLabel.stringValue, fileNameLabel),
         ("excerpt", excerptLabel.stringValue, excerptLabel), ("line", footerLabel.stringValue, footerLabel)].filter { !$0.2.isHidden }
    }

    override func loadView() {
        let tile = AssetTileView(frame: .zero)
        tileView = tile
        view = tile

        editButton.bezelStyle = .inline
        editButton.isBordered = false
        editButton.controlSize = .small
        editButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editButton.imagePosition = .imageOnly
        editButton.contentTintColor = .secondaryLabelColor
        editButton.toolTip = "Edit Text…"
        editButton.setAccessibilityLabel("Edit Text")

        excerptLabel.isSelectable = false
        excerptLabel.lineBreakMode = .byWordWrapping
        excerptLabel.cell?.truncatesLastVisibleLine = true
        excerptLabel.clipsToBounds = true

        for subview in [sourceBadge, titleLabel, editButton, fileNameLabel, excerptLabel, footerLabel] as [NSView] { tile.addSubview(subview) }
        tile.onLayout = { [weak self] in self?.place(in: $0) }
    }

    private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: assetSerifFont))

    /// From the top the name, the file's name and as many whole lines of the text as there is room for above the last line. What finds no room is not shown.
    private func place(in bounds: NSRect) {
        let left: CGFloat = 10, width = bounds.width - 2 * left, inset: CGFloat = bounds.height < 90 ? 6 : 8
        func frame(_ top: CGFloat, _ height: CGFloat, x: CGFloat? = nil, width other: CGFloat? = nil) -> NSRect {
            NSRect(x: x ?? left, y: bounds.maxY - top - height, width: max(0, other ?? width), height: height)
        }
        let badge: CGFloat = sourceBadge.isHidden ? 0 : 19
        sourceBadge.frame = frame(inset + 1, 14, width: 14)
        editButton.frame = frame(inset - 1, 17, x: bounds.maxX - 8 - 20, width: 20)
        titleLabel.frame = frame(inset, 16, x: left + badge - 2, width: width - badge - 22)
        var top = inset + 16
        fileNameLabel.isHidden = fileNameLabel.stringValue.isEmpty || bounds.height < 100
        if !fileNameLabel.isHidden { fileNameLabel.frame = frame(top, 14, x: left - 2, width: width + 4); top += 14 }
        let last = bounds.height - inset - 14
        footerLabel.frame = frame(last, 14, x: left - 2, width: width + 4)
        top += 3
        let lines = Int((last - 2 - top) / Self.lineHeight)
        excerptLabel.isHidden = lines < 1
        guard lines > 0 else { return }
        if excerptLabel.maximumNumberOfLines != lines { excerptLabel.maximumNumberOfLines = lines }
        excerptLabel.frame = frame(top, CGFloat(lines) * Self.lineHeight, x: left - 2, width: width + 4)
    }

    func configure(text: TextAsset, at index: Int, selected: Bool, showSourceBadge: Bool = false, onEdit: (() -> Void)?) {
        tileView.isSelected = selected
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: text.id)

        let title = text.title.isEmpty ? text.fileName : text.title
        titleLabel.stringValue = title
        fileNameLabel.stringValue = title == text.fileName ? "" : text.fileName
        sourceBadge.configure(provider: text.provider)
        sourceBadge.isHidden = !showSourceBadge
        editButton.isEnabled = onEdit != nil
        editButton.onAction { onEdit?() }

        let state = assetStateLabel(text.sourceState, isPending: false, problem: text.sourceProblem)
        // A text that is not here has no words to count, unless the book kept a copy.
        let isAbsent = text.words == 0 && text.excerpt.isEmpty && text.sourceState != nil && text.sourceState != "available"
        excerptLabel.attributedStringValue = NSAttributedString(
            string: isAbsent ? (text.sourceState == "missing" ? "Missing file" : "The file cannot be read here") : text.excerpt.isEmpty && text.words == 0 ? "No text yet" : text.excerpt,
            attributes: [.font: assetSerifFont, .foregroundColor: isAbsent ? NSColor.systemRed : text.excerpt.isEmpty ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor])

        // The word count first, so truncation only ever cuts the pages (C-7).
        let (usageText, placed) = assetUsageText(usage: text.usage, unused: text.unused)
        let words = text.words == 1 ? "1 word" : "\(text.words) words"
        footerLabel.attributedStringValue = cardLine(state: state, isAbsent ? [usageText] : [words, usageText])

        view.setAccessibilityLabel(placed ? "\(text.title), \(usageText)" : "\(text.title), not placed")
        view.setAccessibilityIdentifier("assets.text.\(index)")
        view.toolTip = [text.title, text.fileName == text.title ? nil : text.fileName, usageText, state.map { text.sourceProblem ?? $0 }].compactMap { $0 }.joined(separator: "\n")
        view.needsLayout = true
    }

    func setCardSelected(_ selected: Bool) {
        tileView.isSelected = selected
    }
}

/// A file of the book's file parameters, as the Finder shows one: its icon, its name below, and where the book uses it (and, for a linked
/// file, its folder) with what is wrong with it. Electron lists the files in rows and columns; here they are one row of tiles which
/// scrolls sideways, as the photos and the texts do.
@MainActor
final class AssetFileItem: NSCollectionViewItem, AssetTile {
    private let iconView = NSImageView()
    // Cut in the middle: the end of the name says what kind of file it is.
    private let nameLabel = cardLabel(12, truncating: .byTruncatingMiddle)
    private let lineLabel = cardLabel(10, color: .secondaryLabelColor)
    private let sourceBadge = AssetSourceBadge(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private var tileView: AssetTileView!
    private(set) var assetID: String?

    /// The parts of the card, for checks.
    var parts: [(name: String, text: String, view: NSView)] {
        [("icon", "", iconView as NSView), ("title", nameLabel.stringValue, nameLabel), ("line", lineLabel.stringValue, lineLabel), ("source", "", sourceBadge)].filter { !$0.2.isHidden }
    }

    override func loadView() {
        let tile = AssetTileView(frame: .zero)
        tileView = tile
        view = tile
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .secondaryLabelColor
        (nameLabel.alignment, lineLabel.alignment) = (.center, .center)
        for subview in [iconView, nameLabel, lineLabel, sourceBadge] as [NSView] { tile.addSubview(subview) }
        tile.onLayout = { [weak self] in self?.place(in: $0) }
    }

    /// The last line at the bottom, the name above it, and the icon in the middle of the rest.
    private func place(in bounds: NSRect) {
        let side: CGFloat = 8, inset: CGFloat = bounds.height < 90 ? 6 : 8, width = bounds.width - 2 * side
        lineLabel.frame = NSRect(x: side, y: inset, width: width, height: 14)
        nameLabel.frame = NSRect(x: side, y: lineLabel.frame.maxY, width: width, height: 16)
        let low = nameLabel.frame.maxY + 4, room = bounds.maxY - inset - low, icon = min(96, max(16, room))
        iconView.frame = NSRect(x: (bounds.midX - icon / 2).rounded(), y: (low + (room - icon) / 2).rounded(), width: icon, height: icon)
        sourceBadge.frame = NSRect(x: bounds.maxX - side - 16, y: bounds.maxY - inset - 16, width: 16, height: 16)
    }

    func configure(file: FileAsset, at index: Int, selected: Bool, showSourceBadge: Bool) {
        assetID = file.id
        tileView.isSelected = selected
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: file.id)

        showIcon(of: file)
        nameLabel.stringValue = file.fileName
        sourceBadge.configure(provider: file.provider)
        sourceBadge.isHidden = !showSourceBadge

        let state = assetStateLabel(file.sourceState, isPending: false, problem: file.sourceProblem)
        let usage = file.unused || file.usage.isEmpty ? "Not used" : file.usage
        // Electron says the folder of a linked file beside its name.
        let folder = file.provider == "linked" ? file.originalPath.map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent } : nil
        lineLabel.attributedStringValue = cardLine(state: state, [usage] + (folder.map { ["in " + $0] } ?? []), alignment: .center)

        view.setAccessibilityLabel("\(file.fileName), \(usage)" + (state.map { ", " + $0 } ?? ""))
        view.setAccessibilityIdentifier("assets.file.\(index)")
        view.toolTip = [file.fileName, usage, state.map { file.sourceProblem ?? $0 } ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        view.needsLayout = true
    }

    /// The icon of its kind, also for a file that is not here; a picture shows itself, as in Finder.
    private func showIcon(of file: FileAsset) {
        let type = UTType(filenameExtension: (file.fileName as NSString).pathExtension) ?? .data
        iconView.image = file.originalPath.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: type)
        iconView.alphaValue = file.originalPath == nil ? 0.5 : 1
        guard type.conforms(to: .image), let path = file.originalPath else { return }
        AssetThumbnailCache.shared.request(path: path) { [weak self] image in
            guard let self, let image, self.assetID == file.id else { return }
            self.iconView.image = NSImage(cgImage: image, size: .zero)
        }
    }

    func setCardSelected(_ selected: Bool) {
        tileView.isSelected = selected
    }
}

/// The largest centered rect of `size`'s aspect ratio that fits into `rect`.
func assetAspectFitRect(for size: NSSize, in rect: NSRect) -> NSRect {
    guard size.width > 0, size.height > 0 else { return rect }
    let scale = min(rect.width / size.width, rect.height / size.height)
    let scaled = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(x: rect.midX - scaled.width / 2, y: rect.midY - scaled.height / 2,
                  width: scaled.width, height: scaled.height)
}
