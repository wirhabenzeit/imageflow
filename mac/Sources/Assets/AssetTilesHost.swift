import AppKit
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// `AssetTilesView` in the strip, with what AppKit does better: the keys, the context menu, as a right click selects its tile first, and the drag of tiles, as SwiftUI takes several
/// along only from macOS 26 on.
final class AssetTilesHost: NSHostingView<AssetTilesView> {
    /// The menu at a point from the upper left corner.
    var menuAt: ((CGPoint) -> NSMenu?)?
    /// Whether it took the key.
    var onKey: ((NSEvent) -> Bool)?
    var onDragging: ((Bool) -> Void)? { get { source.onDragging } set { source.onDragging = newValue } }

    private let tiles: AssetTilesModel, source = AssetDragSource()
    /// The tile that the button went down on, which is the one that is dragged.
    private var pressed: (key: AssetTilesModel.Key, event: NSEvent)?

    init(_ model: AssetTilesModel) {
        tiles = model
        super.init(rootView: AssetTilesView(model: model))
        let drag = NSPanGestureRecognizer(target: self, action: #selector(dragged))
        drag.delaysPrimaryMouseButtonEvents = false
        drag.delegate = source
        source.canDrag = { [weak self] in self?.press($0) ?? false }
        addGestureRecognizer(drag)
    }
    required init(rootView: AssetTilesView) { fatalError("init(rootView:) has not been implemented") }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { if onKey?(event) != true { super.keyDown(with: event) } }
    override func selectAll(_ sender: Any?) { tiles.selectAll() }
    override func menu(for event: NSEvent) -> NSMenu? { menuAt?(place(of: event)) }

    /// From the upper left corner.
    private func place(of event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
    }
    private func rect(of tile: AssetTilesModel.Shown) -> NSRect {
        let frame = tiles.frame(of: tile.place)
        return isFlipped ? frame : NSRect(x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    // MARK: - The drag of tiles

    /// Whether a drag can begin where the button goes down: on a tile, but not on its pencil, nor on the scroller where that lies over the tiles.
    private func press(_ event: NSEvent) -> Bool {
        pressed = nil
        let point = place(of: event)
        guard !event.modifierFlags.contains(.control), let asset = tiles.asset(at: point), let tile = tiles.shown.first(where: { $0.id == .init(asset.kind, asset.id) }) else { return false }
        let frame = tiles.frame(of: tile.place)
        guard !tile.isPencil(at: CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)), !(superview.flatMap { hitTest($0.convert(event.locationInWindow, from: nil)) } is NSScroller) else { return false }
        pressed = (tile.id, event)
        return true
    }

    @objc private func dragged(_ drag: NSPanGestureRecognizer) {
        guard drag.state == .began, let (key, event) = pressed, let tile = tiles.shown.first(where: { $0.id == key }) else { return }
        pressed = nil
        let made = Dictionary(uniqueKeysWithValues: tiles.shown.map { ($0.id, $0) })
        let items = tiles.dragged(with: key).map { key in
            let item = NSDraggingItem(pasteboardWriter: AssetDragItem(key).pasteboardItem)
            // One that is not in sight comes along below the others, without a picture.
            let (frame, image) = made[key].flatMap(picture) ?? (rect(of: tile), nil)
            item.setDraggingFrame(frame, contents: image)
            return item
        }
        beginDraggingSession(with: items, event: event, source: source).draggingFormation = .stack
    }

    /// A photo as itself, anything else as its tile looks, as far as it is in sight.
    private func picture(of tile: AssetTilesModel.Shown) -> (NSRect, NSImage?)? {
        let whole = rect(of: tile), frame = whole.intersection(bounds)
        guard frame.width > 1, frame.height > 1 else { return nil }
        if case .photo(let model) = tile.content, let photo = model.image {
            return (whole, NSImage(size: whole.size, flipped: false) { @Sendable place in
                NSBezierPath(roundedRect: place, xRadius: 6, yRadius: 6).addClip()
                let size = CGSize(width: photo.width, height: photo.height), scale = max(place.width / size.width, place.height / size.height)
                NSImage(cgImage: photo, size: size).draw(in: NSRect(x: place.midX - size.width * scale / 2, y: place.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale))
                return true
            })
        }
        guard let bitmap = bitmapImageRepForCachingDisplay(in: frame) else { return nil }
        cacheDisplay(in: frame, to: bitmap)
        let image = NSImage(size: frame.size)
        image.addRepresentation(bitmap)
        return (frame, image)
    }
}

/// An object of its own, as `NSHostingView` is the source of SwiftUI's own drags.
@MainActor
private final class AssetDragSource: NSObject, NSDraggingSource, NSGestureRecognizerDelegate {
    var onDragging: ((Bool) -> Void)?
    var canDrag: ((NSEvent) -> Bool)?

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool { event.type == .leftMouseDown && canDrag?(event) == true }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) { onDragging?(true) }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { onDragging?(false) }
}

extension AssetDragItem {
    /// As `DraggedAsset` reads it.
    var pasteboardItem: NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(text, forType: AssetKind.pasteboardType)
        return item
    }
}

/// The icons that the system has for the assets.
@MainActor
enum AssetAppIcons {
    /// Of the apps that photos come from, where they are on this Mac, asked for once.
    static let images: [AssetSource: CGImage] = {
        // Lightroom Classic where its installer puts it, as desktop/main.ts looks for it.
        let apps = [(AssetSource.lightroom, "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"), (.photos, "/System/Applications/Photos.app")]
        return Dictionary(uniqueKeysWithValues: apps.compactMap { source, path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return NSWorkspace.shared.icon(forFile: path).pixels(32).map { (source, $0) }
        })
    }()

    /// Of a file, or of its kind where it is not here.
    static func icon(of file: FileAsset) -> CGImage? {
        let icon = file.originalPath.map { NSWorkspace.shared.icon(forFile: $0) }
            ?? NSWorkspace.shared.icon(for: UTType(filenameExtension: (file.fileName as NSString).pathExtension) ?? .data)
        return icon.pixels(192)
    }
}

private extension NSImage {
    /// The one of its pictures that is sharp at this many pixels.
    func pixels(_ size: CGFloat) -> CGImage? {
        var rect = NSRect(x: 0, y: 0, width: size, height: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }
}
