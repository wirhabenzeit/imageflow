import AppKit
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

// The items of the strip's collection: each hosts a tile of ImageFlowUI (`AssetPhotoTile`, `AssetTextCard`, `AssetFileCard`), and the headings above grouped photos.

/// The selection hook shared by the strip's tiles: the ring draws without AppKit's default emphasis.
@MainActor
protocol AssetTile: NSCollectionViewItem {
    func setCardSelected(_ selected: Bool)
}

/// The icons of the apps that photos come from, where they are on this Mac, asked for once.
@MainActor
enum AssetAppIcons {
    static let images: [AssetSource: CGImage] = {
        // Lightroom Classic where its installer puts it, as desktop/main.ts looks for it.
        let apps = [(AssetSource.lightroom, "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"), (.photos, "/System/Applications/Photos.app")]
        return Dictionary(uniqueKeysWithValues: apps.compactMap { source, path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: path).pixels(32).map { (source, $0) }
        })
    }()
}

private extension NSImage {
    /// The one of its pictures that is sharp at this many pixels.
    func pixels(_ size: CGFloat) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: size, height: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}

/// SwiftUI that only draws, but for one button: clicks, drags and menus are the collection view's.
private final class TileHostingView<Content: View>: NSHostingView<Content> {
    /// Where the button is, from the upper left corner; nil while there is none to press.
    var button: () -> CGRect? = { nil }

    /// Fills the view of a tile, which the collection's layout gives its size.
    init(_ content: Content, in view: NSView) {
        super.init(rootView: content)
        sizingOptions = []
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: view.topAnchor), bottomAnchor.constraint(equalTo: view.bottomAnchor),
            leadingAnchor.constraint(equalTo: view.leadingAnchor), trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }
    required init(rootView: Content) { super.init(rootView: rootView) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let button = button() else { return nil }
        let place = convert(point, from: superview)
        return button.contains(CGPoint(x: place.x, y: isFlipped ? place.y : bounds.height - place.y)) ? super.hitTest(point) : nil
    }
}

/// The tooltip of the badge for where an asset comes from: the pointer never reaches SwiftUI there.
private final class SourceHelp: NSView {
    init(in view: NSView, x: CGFloat, y: CGFloat, size: CGFloat, atRight: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: view.topAnchor, constant: y), widthAnchor.constraint(equalToConstant: size), heightAnchor.constraint(equalToConstant: size),
            atRight ? trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -x) : leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: x)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var source: AssetSource? { didSet { (toolTip, isHidden) = (source?.title, source == nil) } }
}

private extension NSView {
    func describe(id: String, label: String, identifier: String, help: String) {
        self.identifier = NSUserInterfaceItemIdentifier(rawValue: id)
        setAccessibilityLabel(label)
        setAccessibilityIdentifier(identifier)
        toolTip = help
    }
}

@MainActor
final class AssetPhotoItem: NSCollectionViewItem, AssetTile {
    let model = AssetPhotoTileModel()
    private var sourceHelp: SourceHelp!

    override func loadView() {
        view = NSView()
        _ = TileHostingView(AssetPhotoTile(model: model) { AssetAppIcons.images[$0] }, in: view)
        sourceHelp = SourceHelp(in: view, x: 6, y: 6, size: 16)
    }

    func configure(photo: PhotoAsset, at index: Int, selected: Bool, detail: AssetTileDetail) {
        model.show(photo, isSelected: selected, detail: detail)
        sourceHelp.source = model.badges.source
        view.describe(id: photo.id, label: model.badges.label, identifier: "assets.photo.\(index)", help: model.badges.help)
    }

    func setCardSelected(_ selected: Bool) { model.isSelected = selected }
}

@MainActor
final class AssetTextItem: NSCollectionViewItem, AssetTile {
    let model = AssetTextCardModel()
    private var sourceHelp: SourceHelp!

    override func loadView() {
        view = NSView()
        let host = TileHostingView(AssetTextCard(model: model) { AssetAppIcons.images[$0] }, in: view)
        host.button = { [model] in model.canEdit ? model.parts.frames["edit"] : nil }
        sourceHelp = SourceHelp(in: view, x: 10, y: 8, size: 14)
    }

    func configure(text: TextAsset, at index: Int, selected: Bool, showSourceBadge: Bool = false, onEdit: (() -> Void)?) {
        model.show(text, isSelected: selected, showSourceBadge: showSourceBadge, onEdit: onEdit)
        sourceHelp.source = model.words.source
        view.describe(id: text.id, label: model.words.label, identifier: "assets.text.\(index)", help: model.words.help)
    }

    func setCardSelected(_ selected: Bool) { model.isSelected = selected }
}

@MainActor
final class AssetFileItem: NSCollectionViewItem, AssetTile {
    let model = AssetFileCardModel()
    private var sourceHelp: SourceHelp!

    override func loadView() {
        view = NSView()
        _ = TileHostingView(AssetFileCard(model: model) { AssetAppIcons.images[$0] }, in: view)
        sourceHelp = SourceHelp(in: view, x: 8, y: 8, size: 16, atRight: true)
    }

    func configure(file: FileAsset, at index: Int, selected: Bool, showSourceBadge: Bool) {
        // The icon of its kind, also for a file that is not here.
        model.show(file, isSelected: selected, showSourceBadge: showSourceBadge) { file in
            let icon = file.originalPath.map { NSWorkspace.shared.icon(forFile: $0) }
                ?? NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.fileName as NSString).pathExtension) ?? .data)
            return icon.pixels(192)
        }
        sourceHelp.source = model.words.source
        view.describe(id: file.id, label: model.words.label, identifier: "assets.file.\(index)", help: model.words.help)
    }

    func setCardSelected(_ selected: Bool) { model.isSelected = selected }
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

/// The largest centered rect of `size`'s aspect ratio that fits into `rect`.
func assetAspectFitRect(for size: NSSize, in rect: NSRect) -> NSRect {
    guard size.width > 0, size.height > 0 else { return rect }
    let scale = min(rect.width / size.width, rect.height / size.height)
    let scaled = NSSize(width: size.width * scale, height: size.height * scale)
    return NSRect(x: rect.midX - scaled.width / 2, y: rect.midY - scaled.height / 2,
                  width: scaled.width, height: scaled.height)
}
