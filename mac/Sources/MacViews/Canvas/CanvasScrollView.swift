import AppKit
import ImageFlowUI

/// A clip view that centres the document whenever it is smaller than the viewport (zoomed out below fit-width),
/// instead of pinning it to the origin.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        if let doc = documentView {
            if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
            if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
        }
        return rect
    }
}

/// The book canvas: sheets stacked vertically in a native scroll view that owns scrolling, pinch zoom and resizing.
/// A resize keeps the point at the viewport centre on the same spot of the same sheet.
public final class CanvasScrollView: NSScrollView {
    public let document = SheetDocumentView(frame: .zero)

    /// Who takes the drags (CanvasDrops.swift).
    public weak var dropTarget: CanvasDropTarget? {
        didSet { registerForDraggedTypes(dropTarget == nil ? [] : [AssetKind.pasteboardType, DraggedContent.pasteboardType] + DroppedFiles.types) }
    }
    let drops = DropReader<CanvasDrag>()
    public var onContentDragEnded: (() -> Void)?
    public var edgeScroll: (direction: CGFloat, entered: TimeInterval, last: TimeInterval)?

    /// After every scroll, zoom, resize or window move.
    public var onViewportChange: (() -> Void)?

    /// The zoom-out floor the user can always reach again. `focusSheetForEditing` may lower it to fit a huge
    /// sheet; `restoreMinMagnification` gives the default back as soon as the viewport or zoom allows.
    private static let defaultMinMagnification: CGFloat = 0.25

    /// The print width of a sheet in millimetres, once the book says it; zoom percentages are relative to it.
    public var sheetWidthMM: CGFloat? { didSet { if sheetWidthMM != oldValue { updateZoomCeiling() } } }
    /// The display's points per millimetre, recomputed when the window changes screen.
    public private(set) var displayScale = DisplayScale.fallback

    private var isUpdatingLayout = false
    private var observations = Observations()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    /// The grey around the sheets, as in Electron (`--canvas-surface` of src/theme.css). The system's colour for this is as light as a
    /// page on newer systems, so a page with a light background had no visible edge.
    public static let surface = NSColor(name: nil) { @Sendable appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x1e / 255, green: 0x1e / 255, blue: 0x1e / 255, alpha: 1)
            : NSColor(srgbRed: 0xde / 255, green: 0xde / 255, blue: 0xde / 255, alpha: 1)
    }

    private func configure() {
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = Self.defaultMinMagnification
        maxMagnification = 4.0
        let clip = CenteringClipView()
        contentView = clip
        // The clip view draws it, so not before there is this one.
        drawsBackground = true
        backgroundColor = Self.surface
        documentView = document
        // The document is no element of its own, so VoiceOver names the canvas by this.
        setAccessibilityLabel(document.accessibilityLabel())
        contentView.postsBoundsChangedNotifications = true
        observeWindow(nil)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow(window)
        notifyViewportChange()
    }

    private func observeWindow(_ window: NSWindow?) {
        observations = Observations()
        observations.add(NSView.boundsDidChangeNotification, of: contentView) { [weak self] in self?.notifyViewportChange() }
        displayScale = DisplayScale.of(window?.screen)
        guard let window else { return }
        let names: [Notification.Name] = [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                                          NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification]
        for name in names {
            observations.add(name, of: window) { [weak self] in
                if name == NSWindow.didChangeScreenNotification, let self {
                    self.displayScale = DisplayScale.of(self.window?.screen)
                }
                self?.notifyViewportChange()
            }
        }
    }

    public override func magnify(with event: NSEvent) {
        magnify(by: event.magnification, atWindowPoint: event.locationInWindow)
    }

    /// One pinch step, anchored at a point in window coordinates.
    public func magnify(by delta: CGFloat, atWindowPoint windowPoint: CGPoint) {
        let target = min(max(magnification * max(0.05, 1 + delta), minMagnification), maxMagnification)
        guard abs(target - magnification) > 0.0001 else { return }
        updatingLayout {
            setMagnification(target, centeredAt: contentView.convert(windowPoint, from: nil))
            // Zooming in past the default means the lowered floor is no longer needed. Below it, the floor
            // stays where it is, so the user can always zoom back out to where a focus put them.
            if target >= Self.defaultMinMagnification { restoreMinMagnification() }
            document.needsDisplay = true
        }
    }

    // MARK: - Print-size zoom

    /// The magnification at which a sheet shows at its physical print size on this display; nil until the
    /// book's print size is known.
    public var actualSizeMagnification: CGFloat? {
        // A hidden cover has a frame without a size.
        guard let mm = sheetWidthMM, mm > 0, let width = document.sheetFrames.first(where: { $0.width > 0 })?.width else { return nil }
        return mm * displayScale.pointsPerMillimeter / width
    }

    /// The zoom as the toolbar shows it: 1.0 is the sheet at its print size. Without a print size it is the
    /// magnification relative to fit.
    public var printZoom: Double {
        if let actual = actualSizeMagnification { return Double(magnification / actual) }
        return Double(magnification)
    }

    public var isFitted: Bool { abs(magnification - 1) < 0.01 }

    /// Actual size has to be reachable, however small the window makes the fit.
    private func updateZoomCeiling() {
        let wanted = max(4.0, (actualSizeMagnification ?? 0) * 2)
        if abs(maxMagnification - wanted) > 0.01 { maxMagnification = wanted }
    }

    /// Shows the sheets at their physical print size, around the middle of what the canvas shows.
    public func zoomToActualSize() {
        updateZoomCeiling()
        guard let target = actualSizeMagnification else { return }
        let zoom = min(max(target, minMagnification), maxMagnification)
        updatingLayout {
            setMagnification(zoom, centeredAt: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
            document.needsDisplay = true
        }
    }

    /// How many turns of the wheel have come here. For checks: behind a locked screen none of them scrolls.
    public private(set) var wheelTurns = 0

    public override func scrollWheel(with event: NSEvent) {
        wheelTurns += 1
        if event.modifierFlags.contains(.control) {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.006 : 0.08
            let delta = min(max(event.scrollingDeltaY * scale, -0.35), 0.35)
            if abs(delta) > 0.0001 {
                magnify(by: delta, atWindowPoint: event.locationInWindow)
            }
            return
        }
        super.scrollWheel(with: event)
        notifyViewportChange()
    }

    /// Resets the canvas zoom back to fit-width (1.0x), keeping the viewport centered on the same spot.
    public func resetZoomToFit() {
        let anchor = document.viewportAnchor(in: self)
        updatingLayout {
            restoreMinMagnification()
            setMagnification(1.0, centeredAt: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
            if let anchor { document.restoreViewport(anchor, in: self) }
            document.needsDisplay = true
        }
    }

    public override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        notifyViewportChange()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let anchor = document.viewportAnchor(in: self)
        // Only a viewport that grew back restores the default floor: shrinking may still need the lowered one.
        let grew = newSize.width > frame.width + 0.5 || newSize.height > frame.height + 0.5
        updatingLayout {
            super.setFrameSize(newSize)
            relayout(preserving: anchor, forceRestore: true)
            if grew { restoreMinMagnification() }
        }
    }

    public func updateDocumentLayout(preservingViewport: Bool) {
        updatingLayout {
            relayout(preserving: preservingViewport ? document.viewportAnchor(in: self) : nil, forceRestore: false)
        }
    }

    private func relayout(preserving anchor: SheetDocumentView.ViewportAnchor?, forceRestore: Bool) {
        var width = contentView.frame.width
        guard width >= 1 else { return }
        var changed = document.layoutSheets(width: width)
        // Scrollbars that are always shown take their width from the viewport as soon as the sheets no longer fit
        // its height, and give it back when they do. The sheets are then laid out again for the width that is left,
        // or they would stay wider than the viewport until something else lays them out.
        for _ in 0..<2 {
            tile()
            let left = contentView.frame.width
            guard left >= 1, abs(left - width) > 0.5 else { break }
            width = left
            if document.layoutSheets(width: width) { changed = true }
        }
        updateZoomCeiling()
        guard let anchor, changed || forceRestore else { return }
        document.restoreViewport(anchor, in: self)
    }

    /// Runs `body` with viewport notifications held back, and sends one afterwards unless an outer call is pending.
    private func updatingLayout(_ body: () -> Void) {
        let outer = isUpdatingLayout
        isUpdatingLayout = true
        body()
        isUpdatingLayout = outer
        if !outer { notifyViewportChange() }
    }

    private func notifyViewportChange() {
        guard !isUpdatingLayout else { return }
        document.syncVisibleTiles()
        document.placeGuides()
        onViewportChange?()
    }

    /// Gives the default zoom-out floor back. A floor lowered to fit one huge sheet in a small viewport is
    /// temporary: the viewport growing back, or a new focus pass, no longer needs it. The current zoom may sit
    /// below the restored floor; AppKit does not snap it, and the next zoom step clamps to the floor.
    private func restoreMinMagnification() {
        guard minMagnification < Self.defaultMinMagnification else { return }
        minMagnification = Self.defaultMinMagnification
    }

    /// The part of the document that can be seen and clicked: the canvas reaches under the toolbar.
    public var uncoveredRect: CGRect {
        var rect = documentVisibleRect
        let covered = min(max(safeAreaInsets.top, 0) / max(magnification, 0.01), rect.height)
        rect.origin.y += covered
        rect.size.height -= covered
        return rect
    }

    /// Makes the sheet ready to edit. A sheet that fits at the current zoom never changes the zoom: when at least a
    /// third of it is visible the viewport stays put, otherwise it scrolls only as far as needed. A larger sheet is
    /// zoomed to fit.
    public func focusSheetForEditing(_ index: Int, animated: Bool = false) {
        document.stopScroll()
        updateDocumentLayout(preservingViewport: true)
        // A previous focus may have lowered the floor; start from the default again before deciding whether
        // this sheet needs it.
        restoreMinMagnification()
        if sheetFitsInViewport(index) { return }
        let frames = document.sheetFrames
        guard frames.indices.contains(index) else { return }
        let frame = frames[index]
        let visible = documentVisibleRect
        let viewport = contentView.frame.size
        guard frame.width > 0, frame.height > 0, viewport.width > 0, viewport.height > 0,
              visible.width > 0, visible.height > 0 else { return }
        if frame.width <= visible.width && frame.height <= visible.height {
            let shown = uncoveredRect.intersection(frame)
            if shown.isNull || shown.width * shown.height * 3 < frame.width * frame.height {
                document.ensureRectVisible(frame, whole: true, animated: animated)
            }
            return
        }
        let fit = min(1, viewport.width / frame.width, viewport.height / frame.height)
        let target = fit < 1 ? fit * 0.9995 : 1
        if target < minMagnification { minMagnification = target }
        updatingLayout {
            let zoom = min(max(target, minMagnification), maxMagnification)
            if abs(magnification - zoom) > 0.0001 {
                setMagnification(zoom, centeredAt: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
            }
            let size = contentView.bounds.size
            let proposed = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                  width: size.width, height: size.height)
            let target = contentView.constrainBoundsRect(proposed).origin
            if animated && !document.reducesMotion() {
                document.animateScroll(to: target, from: contentView.bounds, clipView: contentView, scrollView: self)
            } else {
                contentView.scroll(to: target)
                reflectScrolledClipView(contentView)
            }
            document.needsDisplay = true
        }
    }

    public func sheetFitsInViewport(_ index: Int) -> Bool {
        let frames = document.sheetFrames
        guard frames.indices.contains(index) else { return false }
        let visible = documentVisibleRect
        return visible.width > 0 && visible.height > 0 && visible.contains(frames[index])
    }
}

/// What a view hears of windows and views. They post on the main thread, where it is heard at once; what came from another would be heard there next. It ends with the view it belongs to.
private final class Observations {
    private var tokens: [any NSObjectProtocol] = []

    @MainActor func add(_ name: Notification.Name, of object: AnyObject, _ body: @escaping @MainActor () -> Void) {
        tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { _ in MainActor.assumeIsolated { body() } })
    }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}
