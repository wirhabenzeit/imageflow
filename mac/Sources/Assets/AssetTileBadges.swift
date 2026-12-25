import AppKit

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

/// A tile's own background and selection ring: the rounded shape behind the picture, with a 2 pt accent
/// ring while selected and a hairline otherwise. Nothing else — the photo fills it edge to edge.
@MainActor
final class AssetTileView: NSView {
    var isSelected = false {
        didSet { if oldValue != isSelected { needsDisplay = true } }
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
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.labelColor.withAlphaComponent(0.14).setStroke()
            path.lineWidth = 1
        }
        path.stroke()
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
    /// Whether a photo that is not as it should be says so (`assetStateLabel`).
    var showState = false
    /// The tile is taller than its thumbnail is sharp at.
    var isLarge = false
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
            tile.addSubview(subview)
        }
        stateChip.name = "state"
        stateBottom = stateChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor)
        NSLayoutConstraint.activate([
            // The picture fills the tile; the ring and the rounded corners belong to the tile itself.
            thumbnailView.topAnchor.constraint(equalTo: tile.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: tile.bottomAnchor),

            countBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: 4),
            countBadge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -4),
            sourceBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: 4),
            sourceBadge.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 4),
            sourceBadge.widthAnchor.constraint(equalToConstant: 16),
            sourceBadge.heightAnchor.constraint(equalToConstant: 16),

            timeChip.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 4),
            timeChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -4),
            stateChip.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 4),
            stateBottom,
            markChip.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -4),
            markChip.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -4)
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
        configureMarks(for: photo)
        let state = detail.showState ? assetStateLabel(photo.sourceState, isPending: photo.sourcePending == true, problem: photo.sourceProblem) : nil
        stateChip.configure(text: state, maxWidth: 96)
        stateBottom.constant = capture == nil ? -4 : -21

        let (usageText, placed) = assetUsageText(usage: photo.usage, unused: photo.unused)
        let label = (placed ? "\(photo.title), \(usageText)" : "\(photo.title), not placed") + (state.map { ", " + $0 } ?? "")
        view.setAccessibilityLabel(capture.map { label + ", " + $0 } ?? label)
        view.setAccessibilityIdentifier("assets.photo.\(index)")
        view.toolTip = [photo.title, usageText, capture, state.map { photo.sourceProblem ?? $0 }, photo.originalPath ?? photo.fileName]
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
    private func configureMarks(for photo: PhotoAsset) {
        var symbol: String?
        if photo.flag == "pick" { symbol = "flag.fill" }
        else if photo.flag == "reject" { symbol = "xmark.circle.fill" }
        else if photo.favorite == true { symbol = "heart.fill" }
        else if let rating = photo.rating, rating > 0 { symbol = rating >= 5 ? "star.fill" : "\(min(rating, 4)).circle.fill" }
        let color = photo.color.flatMap(AssetColorLabel.init(rawValue:)).map(assetLabelColor)
        markChip.configure(symbol: symbol, color: color)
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
        // A photo whose preview the service is still fetching shows as loading, not as failed.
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

/// One text clip as a card (C-7): the preview fills the card in the book's serif face with the heading
/// inline in bold, the title row with its pencil above, the file name small under it, and one plain line
/// "620 words · Pages 6–7, 14–15" that never truncates the word count.
@MainActor
final class AssetTextItem: NSCollectionViewItem, AssetTile {
    private let titleRow = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let editButton = NSButton()
    private let fileNameLabel = NSTextField(labelWithString: "")
    private let excerptLabel = NSTextField(wrappingLabelWithString: "")
    private let footerLabel = NSTextField(labelWithString: "")
    private var tileView: AssetTileView!

    override func loadView() {
        let tile = AssetTileView(frame: .zero)
        tileView = tile
        view = tile

        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        editButton.bezelStyle = .inline
        editButton.controlSize = .small
        editButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
        editButton.imagePosition = .imageOnly
        editButton.contentTintColor = .secondaryLabelColor
        editButton.toolTip = "Edit Text…"
        editButton.setAccessibilityLabel("Edit Text")

        titleRow.orientation = .horizontal
        titleRow.alignment = .centerY
        titleRow.spacing = 4
        titleRow.addView(titleLabel, in: .leading)
        titleRow.addView(editButton, in: .trailing)

        fileNameLabel.font = NSFont.systemFont(ofSize: 9, weight: .regular)
        fileNameLabel.textColor = .tertiaryLabelColor
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.maximumNumberOfLines = 1
        fileNameLabel.cell?.truncatesLastVisibleLine = true
        fileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        excerptLabel.font = assetSerifFont
        excerptLabel.textColor = .secondaryLabelColor
        excerptLabel.maximumNumberOfLines = 0
        excerptLabel.lineBreakMode = .byWordWrapping
        excerptLabel.cell?.truncatesLastVisibleLine = true
        excerptLabel.cell?.wraps = true
        // The excerpt gives way to the footer: it shows as many whole lines as fit (viewDidLayout).
        excerptLabel.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(100), for: .vertical)
        excerptLabel.setContentHuggingPriority(NSLayoutConstraint.Priority(100), for: .vertical)

        footerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        footerLabel.textColor = .tertiaryLabelColor
        footerLabel.lineBreakMode = .byTruncatingTail
        footerLabel.maximumNumberOfLines = 1
        footerLabel.cell?.truncatesLastVisibleLine = true
        footerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerLabel.setContentCompressionResistancePriority(.required, for: .vertical)

        for subview in [titleRow, fileNameLabel, excerptLabel, footerLabel] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: tile.topAnchor, constant: 8),
            titleRow.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            titleRow.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -8),

            fileNameLabel.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 1),
            fileNameLabel.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            fileNameLabel.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -10),

            excerptLabel.topAnchor.constraint(equalTo: fileNameLabel.bottomAnchor, constant: 4),
            excerptLabel.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            excerptLabel.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -10),
            excerptLabel.bottomAnchor.constraint(lessThanOrEqualTo: footerLabel.topAnchor, constant: -4),

            footerLabel.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 10),
            footerLabel.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -10),
            footerLabel.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: -8)
        ])
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let lineHeight = ceil(assetSerifFont.ascender - assetSerifFont.descender + assetSerifFont.leading)
        let available = view.bounds.height - 8 - titleRow.frame.height - 1 - fileNameLabel.frame.height - 4 - 4 - footerLabel.frame.height - 8
        let lines = max(1, Int(floor(available / lineHeight)))
        if excerptLabel.maximumNumberOfLines != lines { excerptLabel.maximumNumberOfLines = lines }
    }

    func configure(text: TextAsset, at index: Int, selected: Bool, showState: Bool = false, onEdit: (() -> Void)?) {
        tileView.isSelected = selected
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: text.id)

        let title = text.title.isEmpty ? text.fileName : text.title
        titleLabel.stringValue = title
        fileNameLabel.stringValue = text.fileName
        editButton.isEnabled = onEdit != nil
        editButton.onAction { onEdit?() }

        // The preview in the book's serif face, the heading inline in bold (Electron's `.source-excerpt`);
        // a text without a heading keeps its file name for the title only.
        if !text.excerpt.isEmpty {
            let bold = NSFontManager.shared.convert(assetSerifFont, toHaveTrait: .boldFontMask)
            let attributed = NSMutableAttributedString(string: text.excerpt, attributes: [
                .font: assetSerifFont, .foregroundColor: NSColor.secondaryLabelColor
            ])
            if !text.title.isEmpty && text.title != text.fileName {
                attributed.insert(NSAttributedString(string: text.title + " ", attributes: [
                    .font: bold, .foregroundColor: NSColor.labelColor
                ]), at: 0)
            }
            excerptLabel.attributedStringValue = attributed
        } else {
            excerptLabel.attributedStringValue = NSAttributedString(string: "No text yet", attributes: [
                .font: assetSerifFont, .foregroundColor: NSColor.tertiaryLabelColor
            ])
        }

        // One plain line, the word count first so truncation only ever cuts the pages (C-7).
        let (usageText, placed) = assetUsageText(usage: text.usage, unused: text.unused)
        let words = text.words == 1 ? "1 word" : "\(text.words) words"
        let state = showState ? assetStateLabel(text.sourceState, isPending: false, problem: text.sourceProblem) : nil
        footerLabel.attributedStringValue = NSAttributedString(string: (state.map { $0 + " · " } ?? "") + "\(words) · \(usageText)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ])

        view.setAccessibilityLabel(placed ? "\(text.title), \(usageText)" : "\(text.title), not placed")
        view.setAccessibilityIdentifier("assets.text.\(index)")
        view.toolTip = [text.title, usageText, state.map { text.sourceProblem ?? $0 }, text.originalPath ?? text.fileName].compactMap { $0 }.joined(separator: "\n")
    }

    func setCardSelected(_ selected: Bool) {
        tileView.isSelected = selected
    }
}

/// A file of the book's file parameters as a tile (C-3): the document's own icon above its name, with the
/// use-count badge and the source badge photos carry. Electron's Files tab lists rows; the strip keeps
/// its one horizontal run, so a file becomes an icon tile with its name beneath.
@MainActor
final class AssetFileItem: NSCollectionViewItem, AssetTile {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(wrappingLabelWithString: "")
    private let countBadge = AssetCountBadge(frame: .zero)
    private let sourceBadge = AssetSourceBadge(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
    private var tileView: AssetTileView!
    private(set) var assetID: String?

    override func loadView() {
        let tile = AssetTileView(frame: .zero)
        tileView = tile
        view = tile

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .secondaryLabelColor
        nameLabel.font = NSFont.systemFont(ofSize: 10, weight: .regular)
        nameLabel.textColor = .labelColor
        nameLabel.alignment = .center
        nameLabel.maximumNumberOfLines = 2
        nameLabel.lineBreakMode = .byWordWrapping
        nameLabel.cell?.truncatesLastVisibleLine = true

        for subview in [iconView, nameLabel, countBadge, sourceBadge] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            tile.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            iconView.topAnchor.constraint(equalTo: tile.topAnchor, constant: 8),
            iconView.widthAnchor.constraint(lessThanOrEqualToConstant: 48),
            iconView.heightAnchor.constraint(lessThanOrEqualToConstant: 48),

            nameLabel.topAnchor.constraint(greaterThanOrEqualTo: iconView.bottomAnchor, constant: 4),
            nameLabel.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -6),
            nameLabel.bottomAnchor.constraint(lessThanOrEqualTo: tile.bottomAnchor, constant: -6),

            countBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: 4),
            countBadge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: -4),
            sourceBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: 4),
            sourceBadge.leadingAnchor.constraint(equalTo: tile.leadingAnchor, constant: 4),
            sourceBadge.widthAnchor.constraint(equalToConstant: 16),
            sourceBadge.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    func configure(file: FileAsset, at index: Int, selected: Bool, showSourceBadge: Bool, showState: Bool = false) {
        assetID = file.id
        tileView.isSelected = selected
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: file.id)

        let url = file.originalPath.map { URL(fileURLWithPath: $0) }
        iconView.image = url.map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        nameLabel.stringValue = file.fileName
        countBadge.configure(uses: file.places?.count)
        sourceBadge.configure(provider: file.provider)
        sourceBadge.isHidden = !showSourceBadge

        // As a file without a document's icon looks anyway; the words are the pointer's and VoiceOver's.
        let state = showState ? assetStateLabel(file.sourceState, isPending: false, problem: file.sourceProblem) : nil
        view.setAccessibilityLabel("\(file.fileName), \(file.usage)" + (state.map { ", " + $0 } ?? ""))
        view.setAccessibilityIdentifier("assets.file.\(index)")
        view.toolTip = [file.fileName, file.usage, state.map { file.sourceProblem ?? $0 } ?? "", file.originalPath ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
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
