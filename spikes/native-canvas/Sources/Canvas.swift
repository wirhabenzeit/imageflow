import AppKit
import Foundation
import ImageIO
import SwiftUI

struct SheetCanvas: NSViewRepresentable {
    let sheets: [SheetItem]
    @Binding var selection: Int
    let revision: Int
    var onEdit: ((Int, CGRect) -> Void)? = nil
    var onMove: ((CGRect?) -> Void)? = nil
    var editRequest: Int = 0
    var liveSheet: Int? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> CanvasScrollView {
        let scrollView = CanvasScrollView(frame: .zero)
        let coordinator = context.coordinator
        coordinator.attach(to: scrollView)
        coordinator.sync(sheets: sheets, revision: revision, selection: selection)
        return scrollView
    }

    func updateNSView(_ nsView: CanvasScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.attach(to: nsView)
        coordinator.sync(sheets: sheets, revision: revision, selection: selection)
    }

    final class Coordinator {
        var parent: SheetCanvas
        weak var scrollView: CanvasScrollView?

        private var loadedRevision: Int?
        private var lastEditRequest = 0
        private var lastObservedLiveSheet: Int? = nil
        private var trackedSheet: Int? = nil
        private var lastSentRect: CGRect? = nil
        private var lastEditSheet: Int? = nil
        private var lastEditRect: CGRect? = nil

        init(_ parent: SheetCanvas) {
            self.parent = parent
        }

        func attach(to scrollView: CanvasScrollView) {
            self.scrollView = scrollView
            let document = scrollView.document
            document.onSelect = { [weak self] index in
                self?.userDidSelect(index)
            }
            document.onEditSheet = { [weak self] index in
                self?.requestEdit(sheet: index)
            }
            document.onSelectionChange = { [weak self] in
                self?.selectionDidChange()
            }
            scrollView.onViewportChange = { [weak self] in
                self?.updateLiveGeometry()
            }
        }

        func sync(sheets: [SheetItem], revision: Int, selection: Int) {
            guard let scrollView = scrollView else { return }
            let document = scrollView.document

            if loadedRevision != revision {
                document.sheets = sheets
                loadedRevision = revision
            }

            let navigate = document.selection != selection
            if navigate {
                document.selection = selection
            }

            scrollView.updateDocumentLayout(preservingViewport: true)
            if navigate, document.sheetFrames.indices.contains(selection) {
                // Only move when the selected sheet is entirely offscreen, and
                // then only as far as needed. A click on a partly visible sheet
                // must leave the viewport alone.
                document.ensureRectVisible(document.sheetFrames[selection], padding: 10)
            }

            let request = parent.editRequest
            if request > lastEditRequest {
                lastEditRequest = request
                requestEdit(sheet: selection)
            } else if request != lastEditRequest {
                lastEditRequest = request
            }

            syncLiveSheet(parent.liveSheet)
            updateLiveGeometry()
        }

        private func syncLiveSheet(_ live: Int?) {
            guard live != lastObservedLiveSheet else { return }
            lastObservedLiveSheet = live
            if let live = live {
                trackedSheet = live
                if lastEditSheet == live, let rect = lastEditRect {
                    lastSentRect = rect
                } else {
                    lastSentRect = nil
                }
            } else {
                trackedSheet = nil
                lastSentRect = nil
            }
        }

        func userDidSelect(_ index: Int) {
            guard index >= 0, index < parent.sheets.count else { return }
            scrollView?.document.selection = index
            if parent.selection != index {
                parent.selection = index
            }
        }

        private func selectionDidChange() {
            guard let scrollView = scrollView, let tracked = trackedSheet else { return }
            if scrollView.document.selection != tracked {
                finishLiveEdit()
            }
        }

        func requestEdit(sheet index: Int) {
            guard let scrollView = scrollView else { return }
            let document = scrollView.document
            guard index >= 0, index < document.sheets.count, index < document.sheetFrames.count else { return }

            if document.selection != index {
                document.selection = index
            }
            if trackedSheet != nil {
                finishLiveEdit()
            }

            scrollView.focusSheetForEditing(index)
            guard let bounds = scrollView.electronBounds(forSheet: index) else { return }

            lastEditSheet = index
            lastEditRect = bounds
            if parent.liveSheet == index {
                trackedSheet = index
                lastSentRect = bounds
            }
            parent.onEdit?(index, bounds)
        }

        private func updateLiveGeometry() {
            guard let scrollView = scrollView, let index = trackedSheet else { return }
            let document = scrollView.document
            guard index >= 0, index < document.sheets.count, index < document.sheetFrames.count,
                  document.selection == index,
                  scrollView.sheetFitsInViewport(index),
                  let bounds = scrollView.electronBounds(forSheet: index) else {
                finishLiveEdit()
                return
            }
            if let last = lastSentRect, Self.approximatelyEqual(last, bounds) { return }
            if let onMove = parent.onMove {
                lastSentRect = bounds
                onMove(bounds)
            }
        }

        private static func approximatelyEqual(_ a: CGRect, _ b: CGRect) -> Bool {
            let tolerance: CGFloat = 0.25
            return abs(a.minX - b.minX) < tolerance
                && abs(a.minY - b.minY) < tolerance
                && abs(a.width - b.width) < tolerance
                && abs(a.height - b.height) < tolerance
        }

        private func finishLiveEdit() {
            guard trackedSheet != nil else { return }
            trackedSheet = nil
            lastSentRect = nil
            parent.onMove?(nil)
        }
    }
}

struct SheetItem {
    /// Unique per built item, so replacing a sheet at the same path starts with
    /// a fresh cache identity and old decoded thumbnails are discarded.
    let id = UUID()
    let url: URL
    let pixelSize: CGSize
    let aspectRatio: CGFloat
    let isReadable: Bool

    /// Kept for source compatibility with callers that only check readability
    /// (`item.image != nil`). It holds no decoded pixels: drawing uses the
    /// thumbnail cache in `SheetImageCache`.
    var image: NSImage? {
        guard isReadable else { return nil }
        return NSImage(size: pixelSize)
    }

    init(url: URL) {
        self.url = url
        let size = Self.readPixelSize(at: url)
        self.pixelSize = size
        if size.width > 0, size.height > 0 {
            self.isReadable = true
            let ratio = size.width / size.height
            self.aspectRatio = ratio.isFinite && ratio > 0 ? ratio : 4.0 / 3.0
        } else {
            self.isReadable = false
            self.aspectRatio = 4.0 / 3.0
        }
    }

    /// Creates a non-readable sheet that still has a stable layout size, e.g.
    /// for formats the canvas cannot decode itself.
    init(url: URL, placeholderSize: CGSize) {
        self.url = url
        let width = placeholderSize.width
        let height = placeholderSize.height
        if width.isFinite, height.isFinite, width > 0, height > 0 {
            self.pixelSize = placeholderSize
            let ratio = width / height
            self.aspectRatio = ratio.isFinite && ratio > 0 ? ratio : 4.0 / 3.0
        } else {
            self.pixelSize = CGSize(width: 4, height: 3)
            self.aspectRatio = 4.0 / 3.0
        }
        self.isReadable = false
    }

    /// Reads header properties (dimensions) without decoding the image.
    private static func readPixelSize(at url: URL) -> CGSize {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, sourceOptions) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else {
            return .zero
        }
        return CGSize(width: width, height: height)
    }
}

/// Fill visible gaps first, then back the live editor with a preview before
/// working outwards. Otherwise leaving that sheet requires a blocking capture.
func nextPreviewIndex(excluding completed: Set<Int>, selected: Int, frames: [CGRect], visible: CGRect) -> Int? {
    let remaining = frames.indices.filter { !completed.contains($0) }
    let gaps = remaining.filter { $0 != selected && frames[$0].intersects(visible) }
    if let closest = gaps.min(by: { abs(frames[$0].midY - visible.midY) < abs(frames[$1].midY - visible.midY) }) {
        return closest
    }
    if remaining.contains(selected) { return selected }
    // All sheets are stacked vertically in the same column.
    func distance(_ frame: CGRect) -> CGFloat {
        max(visible.minY - frame.maxY, frame.minY - visible.maxY, 0)
    }
    return remaining.min { distance(frames[$0]) < distance(frames[$1]) }
}

/// Small LRU cache of downsampled thumbnails decoded off the main thread.
/// Only the visible sheets and one neighbour on each side are retained.
final class SheetImageCache {
    static let shared = SheetImageCache()

    struct Key: Hashable {
        let itemID: UUID
        let bucket: Int
    }

    private let maxEntries = 6
    private let buckets = [256, 384, 512, 768, 1024, 1280, 1536, 2048, 2400]
    private let decodeQueue = DispatchQueue(
        label: "dev.imageflow.canvas.sheet-decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private var images: [Key: CGImage] = [:]
    private var pending: Set<Key> = []
    private var lastUse: [Key: Int] = [:]
    private var clock = 0
    private var retainedItemIDs: Set<UUID> = []

    static func bucket(forPixelWidth width: CGFloat) -> Int {
        let clamped = max(1, width)
        for step in [256, 384, 512, 768, 1024, 1280, 1536, 2048, 2400] where CGFloat(step) >= clamped {
            return step
        }
        return 2400
    }

    /// Keeps only cached images belonging to the given sheets and evicts the rest.
    func retain(itemIDs: Set<UUID>) {
        retainedItemIDs = itemIDs
        for key in Array(images.keys) where !itemIDs.contains(key.itemID) {
            images.removeValue(forKey: key)
            lastUse.removeValue(forKey: key)
        }
    }

    func image(for key: Key) -> CGImage? {
        guard let image = images[key] else { return nil }
        touch(key)
        return image
    }

    /// Closest decoded bucket for an item, used while a new bucket decodes so
    /// motion never falls back to a placeholder for an already decoded sheet.
    func nearestImage(for itemID: UUID, near bucket: Int) -> CGImage? {
        var bestKey: Key?
        var bestImage: CGImage?
        var bestDistance = Int.max
        for (key, image) in images where key.itemID == itemID {
            let distance = abs(key.bucket - bucket)
            if distance < bestDistance || (distance == bestDistance && key.bucket > (bestKey?.bucket ?? 0)) {
                bestKey = key
                bestImage = image
                bestDistance = distance
            }
        }
        guard let bestKey else { return nil }
        touch(bestKey)
        return bestImage
    }

    /// Returns a cached image immediately, or starts an asynchronous decode and
    /// returns nil (the caller draws a placeholder and `completion` runs on the
    /// main thread once the thumbnail is ready).
    @discardableResult
    func request(item: SheetItem, bucket: Int, completion: @escaping () -> Void) -> CGImage? {
        let key = Key(itemID: item.id, bucket: bucket)
        if let image = image(for: key) { return image }
        guard item.isReadable, !pending.contains(key) else { return nil }
        pending.insert(key)
        let url = item.url
        let maxPixelSize = min(bucket, max(1, Int(item.pixelSize.width.rounded(.up))))
        decodeQueue.async { [weak self] in
            let decoded = Self.decode(url: url, maxPixelSize: maxPixelSize)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(key)
                if let decoded, self.retainedItemIDs.contains(key.itemID) {
                    self.store(decoded, for: key)
                }
                completion()
            }
        }
        return nil
    }

    /// Warm a new sheet identity while the live editor still covers its old preview.
    /// The normal draw path would otherwise show a placeholder for the first frame.
    @MainActor
    func prepareReplacement(_ item: SheetItem, pixelWidth: CGFloat) async {
        let bucket = Self.bucket(forPixelWidth: pixelWidth)
        let size = min(bucket, max(1, Int(item.pixelSize.width.rounded(.up))))
        let url = item.url
        let image: CGImage? = await withCheckedContinuation { continuation in
            decodeQueue.async {
                continuation.resume(returning: Self.decode(url: url, maxPixelSize: size))
            }
        }
        if let image { store(image, for: Key(itemID: item.id, bucket: bucket)) }
    }

    private func store(_ image: CGImage, for key: Key) {
        images[key] = image
        touch(key)
        if images.count > maxEntries {
            let ordered = lastUse.sorted { $0.value < $1.value }
            for (oldKey, _) in ordered.prefix(images.count - maxEntries) {
                images.removeValue(forKey: oldKey)
                lastUse.removeValue(forKey: oldKey)
            }
        }
    }

    private func touch(_ key: Key) {
        clock += 1
        lastUse[key] = clock
    }

    private static func decode(url: URL, maxPixelSize: Int) -> CGImage? {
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
}

final class CanvasScrollView: NSScrollView {
    let document = SheetDocumentView()

    var onViewportChange: (() -> Void)?

    private var isUpdatingLayout = false
    private var lastClipOrigin = CGPoint.zero
    private var clipObservation: NSObjectProtocol?
    private var windowObservations: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    deinit {
        if let clipObservation = clipObservation {
            NotificationCenter.default.removeObserver(clipObservation)
        }
        for observation in windowObservations {
            NotificationCenter.default.removeObserver(observation)
        }
    }

    private func configure() {
        drawsBackground = true
        backgroundColor = .underPageBackgroundColor
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 0.25
        maxMagnification = 4.0
        magnification = 1.0
        documentView = document

        lastClipOrigin = contentView.bounds.origin
        contentView.postsBoundsChangedNotifications = true
        clipObservation = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: contentView,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let origin = self.contentView.bounds.origin
            let moved = abs(origin.x - self.lastClipOrigin.x) > 0.01
                || abs(origin.y - self.lastClipOrigin.y) > 0.01
            self.lastClipOrigin = origin
            if moved && !self.isUpdatingLayout {
                self.document.scrollDidChange()
            }
            self.notifyViewportChange()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindow(window)
        notifyViewportChange()
    }

    private func observeWindow(_ window: NSWindow?) {
        let center = NotificationCenter.default
        for observation in windowObservations {
            center.removeObserver(observation)
        }
        windowObservations.removeAll()
        guard let window = window else { return }

        let names: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didChangeBackingPropertiesNotification
        ]
        for name in names {
            windowObservations.append(center.addObserver(
                forName: name,
                object: window,
                queue: nil
            ) { [weak self] _ in
                self?.notifyViewportChange()
            })
        }
        windowObservations.append(center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.notifyViewportChange()
        })
    }

    override func magnify(with event: NSEvent) {
        magnify(by: event.magnification, atWindowPoint: event.locationInWindow)
    }

    /// A pinch step, as `magnify(with:)` handles one. Also called by the gesture benchmark, which cannot give a
    /// synthesized event a window location.
    func magnify(by magnificationDelta: CGFloat, atWindowPoint windowPoint: CGPoint) {
        let factor = max(0.05, 1 + magnificationDelta)
        let target = min(max(magnification * factor, minMagnification), maxMagnification)
        guard abs(target - magnification) > 0.0001 else { return }
        let point = contentView.convert(windowPoint, from: nil)
        let previous = isUpdatingLayout
        isUpdatingLayout = true
        setMagnification(target, centeredAt: point)
        document.magnificationDidChange()
        isUpdatingLayout = previous
        if !previous {
            notifyViewportChange()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        notifyViewportChange()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let anchor = document.viewportAnchor(in: self)
        let previous = isUpdatingLayout
        isUpdatingLayout = true
        super.setFrameSize(newSize)
        updateDocumentLayout(preserving: anchor, forceRestore: true)
        isUpdatingLayout = previous
        if !previous {
            notifyViewportChange()
        }
    }

    func updateDocumentLayout(preservingViewport: Bool) {
        let previous = isUpdatingLayout
        isUpdatingLayout = true
        let anchor = preservingViewport ? document.viewportAnchor(in: self) : nil
        updateDocumentLayout(preserving: anchor, forceRestore: false)
        isUpdatingLayout = previous
        if !previous {
            notifyViewportChange()
        }
    }

    private func updateDocumentLayout(preserving anchor: SheetDocumentView.ViewportAnchor?, forceRestore: Bool) {
        let width = contentView.frame.width
        guard width >= 1 else { return }
        let changed = document.layoutSheets(width: width)
        guard let anchor = anchor, changed || forceRestore else { return }
        document.restoreViewport(anchor, in: self)
    }

    private func notifyViewportChange() {
        guard !isUpdatingLayout else { return }
        onViewportChange?()
    }

    func focusSheetForEditing(_ index: Int) {
        updateDocumentLayout(preservingViewport: true)
        if sheetFitsInViewport(index) { return }
        let frames = document.sheetFrames
        guard frames.indices.contains(index) else { return }
        let frame = frames[index]
        let visibleRegion = documentVisibleRect
        let viewport = contentView.frame.size
        guard frame.width > 0, frame.height > 0, viewport.width > 0, viewport.height > 0,
              visibleRegion.width > 0, visibleRegion.height > 0 else { return }

        // A sheet the viewport can hold at the current zoom never changes the
        // zoom. If it is already at least partly on screen, leave the viewport
        // exactly where it is; only an entirely offscreen sheet is scrolled to
        // and then only minimally.
        let fitsAtCurrentZoom = frame.width <= visibleRegion.width && frame.height <= visibleRegion.height
        if fitsAtCurrentZoom {
            if visibleRegion.intersects(frame) { return }
            document.ensureRectVisible(frame)
            return
        }

        let fit = min(1, viewport.width / frame.width, viewport.height / frame.height)
        let target = fit < 1 ? fit * 0.9995 : 1
        if target < minMagnification {
            minMagnification = target
        }
        let magnificationTarget = min(max(target, minMagnification), maxMagnification)

        let previous = isUpdatingLayout
        isUpdatingLayout = true
        if abs(magnification - magnificationTarget) > 0.0001 {
            setMagnification(magnificationTarget, centeredAt: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
        }
        let clipView = contentView
        let visible = clipView.bounds.size
        let proposed = CGRect(
            x: frame.midX - visible.width / 2,
            y: frame.midY - visible.height / 2,
            width: visible.width,
            height: visible.height
        )
        let constrained = clipView.constrainBoundsRect(proposed)
        clipView.scroll(to: constrained.origin)
        reflectScrolledClipView(clipView)
        document.magnificationDidChange(interactive: false)
        isUpdatingLayout = previous
        if !previous {
            notifyViewportChange()
        }
    }

    func sheetFitsInViewport(_ index: Int) -> Bool {
        let frames = document.sheetFrames
        guard frames.indices.contains(index) else { return false }
        let frame = frames[index]
        let visible = documentVisibleRect
        return visible.width > 0 && visible.height > 0 && visible.contains(frame)
    }

    func electronBounds(forSheet index: Int) -> CGRect? {
        let frames = document.sheetFrames
        guard frames.indices.contains(index), let window = window else { return nil }
        let frame = frames[index]
        guard frame.width > 0, frame.height > 0 else { return nil }
        let windowRect = document.convert(frame, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        guard let mainScreen = NSScreen.screens.first ?? window.screen ?? NSScreen.main else { return nil }
        let mainFrame = mainScreen.frame
        return CGRect(
            x: screenRect.minX - mainFrame.minX,
            y: mainFrame.maxY - screenRect.maxY,
            width: screenRect.width,
            height: screenRect.height
        )
    }
}

final class SheetDocumentView: NSView {
    struct ViewportAnchor {
        let sheetIndex: Int
        let u: CGFloat
        let v: CGFloat
    }

    var sheets: [SheetItem] = [] {
        didSet { needsDisplay = true }
    }

    var selection: Int = 0 {
        didSet {
            if oldValue != selection {
                needsDisplay = true
                onSelectionChange?()
            }
        }
    }

    var onSelect: ((Int) -> Void)?
    var onEditSheet: ((Int) -> Void)?
    var onSelectedClick: ((Int, CGPoint) -> Void)?
    private var clickStart: (index: Int, point: CGPoint)?
    var onSelectionChange: (() -> Void)?

    private(set) var sheetFrames: [CGRect] = []
    /// Sheets last drawn as a placeholder because their preview was not decoded yet (the gesture benchmark counts them).
    private(set) var placeholders = Set<Int>()
    private var retainedItemIDs: Set<UUID>?

    private let horizontalPadding: CGFloat = 24
    private let verticalPadding: CGFloat = 24
    private let sheetSpacing: CGFloat = 20
    // Windowed Chromium lays out its viewport in integer CSS pixels.
    var integralSheetFrames = false
    private let selectionOutset: CGFloat = 4

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// AppKit and WebKit ask the enclosing view hierarchy to reveal a first
    /// responder or focused rect through this method. Only scroll when `rect`
    /// is entirely outside the viewport, and then only far enough to show it;
    /// a click on a visible sheet must never move the canvas.
    @discardableResult
    override func scrollToVisible(_ rect: NSRect) -> Bool {
        ensureRectVisible(rect)
    }

    /// Minimally scrolls `rect` into view if it does not intersect the visible
    /// region at all. Returns true when the viewport moved.
    @discardableResult
    func ensureRectVisible(_ rect: NSRect, padding: CGFloat = 0) -> Bool {
        guard let scrollView = enclosingScrollView else { return false }
        let clipView = scrollView.contentView
        let visible = clipView.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return false }
        let target = rect.insetBy(dx: -padding, dy: -padding)
        guard !target.isEmpty else { return false }
        if visible.intersects(target) { return false }

        var origin = visible.origin
        if target.minY >= visible.maxY {
            origin.y = target.height >= visible.height ? target.minY : target.maxY - visible.height
        } else if target.maxY <= visible.minY {
            origin.y = target.height >= visible.height ? target.maxY - visible.height : target.minY
        }
        if target.minX >= visible.maxX {
            origin.x = target.width >= visible.width ? target.minX : target.maxX - visible.width
        } else if target.maxX <= visible.minX {
            origin.x = target.width >= visible.width ? target.maxX - visible.width : target.minX
        }

        let proposed = CGRect(origin: origin, size: visible.size)
        let constrained = clipView.constrainBoundsRect(proposed).origin
        guard abs(constrained.x - visible.origin.x) > 0.5 || abs(constrained.y - visible.origin.y) > 0.5 else {
            return false
        }
        clipView.scroll(to: constrained)
        scrollView.reflectScrolledClipView(clipView)
        return true
    }

    @discardableResult
    func layoutSheets(width: CGFloat) -> Bool {
        guard width >= 1 else { return false }

        let availableWidth = max(width - horizontalPadding * 2, 1)
        var frames: [CGRect] = []
        frames.reserveCapacity(sheets.count)

        var y = verticalPadding
        for sheet in sheets {
            let naturalHeight = availableWidth / sheet.aspectRatio
            let height = integralSheetFrames ? naturalHeight.rounded() : naturalHeight
            frames.append(CGRect(x: horizontalPadding, y: y, width: availableWidth, height: height))
            y += height + sheetSpacing
        }
        if !sheets.isEmpty {
            y -= sheetSpacing
        }
        let contentHeight = max(y + verticalPadding, 1)
        let newSize = CGSize(width: width, height: contentHeight)

        let changed = frames != sheetFrames || bounds.size != newSize
        guard changed else { return false }

        sheetFrames = frames
        if bounds.size != newSize {
            setFrameSize(newSize)
        }
        needsDisplay = true
        return true
    }

    func viewportAnchor(in scrollView: NSScrollView) -> ViewportAnchor? {
        guard !sheetFrames.isEmpty else { return nil }
        let visible = scrollView.contentView.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return nil }
        return makeAnchor(for: CGPoint(x: visible.midX, y: visible.midY))
    }

    func restoreViewport(_ anchor: ViewportAnchor, in scrollView: NSScrollView) {
        guard let point = point(for: anchor) else { return }
        let clipView = scrollView.contentView
        let visible = clipView.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return }

        let proposed = CGRect(
            x: point.x - visible.width / 2,
            y: point.y - visible.height / 2,
            width: visible.width,
            height: visible.height
        )
        let constrained = clipView.constrainBoundsRect(proposed)
        clipView.scroll(to: constrained.origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    private func makeAnchor(for point: CGPoint) -> ViewportAnchor? {
        guard !sheetFrames.isEmpty else { return nil }

        var index = 0
        for (i, frame) in sheetFrames.enumerated() where frame.minY <= point.y {
            index = i
        }
        let frame = sheetFrames[index]
        let u = frame.width > 0 ? (point.x - frame.minX) / frame.width : 0
        let v = frame.height > 0 ? (point.y - frame.minY) / frame.height : 0
        return ViewportAnchor(sheetIndex: index, u: u, v: v)
    }

    private func point(for anchor: ViewportAnchor) -> CGPoint? {
        guard !sheetFrames.isEmpty else { return nil }
        let index = min(max(anchor.sheetIndex, 0), sheetFrames.count - 1)
        let frame = sheetFrames[index]
        return CGPoint(x: frame.minX + anchor.u * frame.width, y: frame.minY + anchor.v * frame.height)
    }

    private var isFastMotion = false
    private var usedFastMotionDrawing = false
    private var settleToken = 0
    private static let settleDelay: TimeInterval = 0.12

    private func scheduleMotionSettle() {
        isFastMotion = true
        settleToken &+= 1
        let token = settleToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            guard let self, self.settleToken == token else { return }
            self.isFastMotion = false
            guard self.usedFastMotionDrawing else { return }
            self.usedFastMotionDrawing = false
            // Redraw the live viewport after motion so low-quality edge pixels
            // and skipped intermediate thumbnail buckets are both replaced.
            let visible = self.visibleRect
            if !visible.isEmpty { self.setNeedsDisplay(visible) }
        }
    }

    /// Interactive pinch steps redraw only the visible region. Pinch and active
    /// scrolling use fast interpolation until the gesture pauses, then redraw
    /// the full viewport at high quality and request the final bucket.
    func magnificationDidChange(interactive: Bool = true) {
        guard interactive else {
            settleToken &+= 1
            isFastMotion = false
            usedFastMotionDrawing = false
            let visible = visibleRect
            if !visible.isEmpty { setNeedsDisplay(visible) }
            return
        }
        scheduleMotionSettle()
        let visible = visibleRect
        if !visible.isEmpty { setNeedsDisplay(visible) }
    }

    func scrollDidChange() {
        scheduleMotionSettle()
    }

    // MARK: - Geometry helpers

    private func indexOfSheet(at point: CGPoint) -> Int? {
        for (index, frame) in sheetFrames.enumerated() where frame.contains(point) {
            return index
        }
        return nil
    }

    // MARK: - Mouse handling

    override func mouseDown(with event: NSEvent) {
        clickStart = nil
        let point = convert(event.locationInWindow, from: nil)
        guard let index = indexOfSheet(at: point), index < sheets.count else { return }
        if index != selection {
            onSelect?(index)
        } else if onSelectedClick != nil && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            clickStart = (index, point)
        }
        if event.clickCount >= 2 {
            onEditSheet?(index)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = clickStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - start.point.x, point.y - start.point.y) > 4 { clickStart = nil }
    }

    override func mouseUp(with event: NSEvent) {
        defer { clickStart = nil }
        guard let start = clickStart, selection == start.index, sheetFrames.indices.contains(selection) else { return }
        let point = convert(event.locationInWindow, from: nil)
        let rect = sheetFrames[selection]
        guard rect.contains(point), hypot(point.x - start.point.x, point.y - start.point.y) <= 4 else { return }
        onSelectedClick?(selection, CGPoint(x: (point.x - rect.minX) / rect.width,
                                            y: (point.y - rect.minY) / rect.height))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let visible = visibleRect
        let dirty = dirtyRect.intersection(visible)
        guard !dirty.isEmpty else { return }
        if isFastMotion { usedFastMotionDrawing = true }

        let cache = SheetImageCache.shared
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let magnification = enclosingScrollView?.magnification ?? 1
        let pixelScale = scale * magnification

        // Retain the visible sheets plus one neighbour on each side; evict the rest.
        var visibleIndices: [Int] = []
        for (index, frame) in sheetFrames.enumerated() where index < sheets.count {
            let checkRect = index == selection
                ? frame.insetBy(dx: -selectionOutset, dy: -selectionOutset)
                : frame
            if checkRect.intersects(visible) { visibleIndices.append(index) }
        }
        var keepIndices = Set<Int>()
        if let first = visibleIndices.first, let last = visibleIndices.last {
            let lower = max(0, first - 1)
            let upper = min(sheets.count - 1, last + 1)
            if lower <= upper {
                for index in lower...upper { keepIndices.insert(index) }
            }
        }
        var keepIDs = Set<UUID>()
        for index in keepIndices where index < sheets.count {
            keepIDs.insert(sheets[index].id)
        }
        // Skip the cache scan while the viewport still retains the same sheets.
        if retainedItemIDs != keepIDs {
            retainedItemIDs = keepIDs
            cache.retain(itemIDs: keepIDs)
        }

        // Start decoding visible sheets and their immediate neighbours early.
        // During motion, reuse whatever bucket is already decoded and defer
        // intermediate buckets; the settle redraw requests the final one.
        for index in keepIndices.sorted() where index < sheetFrames.count && index < sheets.count {
            let frame = sheetFrames[index]
            guard frame.width > 0 else { continue }
            let sheet = sheets[index]
            let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
            let key = SheetImageCache.Key(itemID: sheet.id, bucket: bucket)
            if cache.image(for: key) != nil { continue }
            if isFastMotion && cache.nearestImage(for: sheet.id, near: bucket) != nil { continue }
            requestThumbnail(index: index, bucket: bucket, cache: cache)
        }

        for index in visibleIndices {
            let sheet = sheets[index]
            let frame = sheetFrames[index]
            let highlightFrame = frame.insetBy(dx: -selectionOutset, dy: -selectionOutset)
            let checkRect = index == selection ? highlightFrame : frame
            guard checkRect.intersects(dirty) else { continue }

            let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
            let key = SheetImageCache.Key(itemID: sheet.id, bucket: bucket)
            if let cgImage = cache.image(for: key) {
                drawThumbnail(cgImage, in: frame)
                placeholders.remove(index)
            } else if let fallback = cache.nearestImage(for: sheet.id, near: bucket) {
                // Keep the already decoded sheet visible while the sharper
                // target bucket decodes; its completion redraws this sheet.
                drawThumbnail(fallback, in: frame)
                placeholders.remove(index)
            } else if let cgImage = requestThumbnail(index: index, bucket: bucket, cache: cache) {
                drawThumbnail(cgImage, in: frame)
                placeholders.remove(index)
            } else {
                placeholders.insert(index)
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            }

            if index == selection {
                let path = NSBezierPath(roundedRect: highlightFrame, xRadius: 8, yRadius: 8)
                path.lineWidth = 3
                NSColor.controlAccentColor.setStroke()
                path.stroke()
            }
        }
    }

    @discardableResult
    private func requestThumbnail(index: Int, bucket: Int, cache: SheetImageCache) -> CGImage? {
        guard index >= 0, index < sheets.count, index < sheetFrames.count else { return nil }
        let item = sheets[index]
        return cache.request(item: item, bucket: bucket) { [weak self] in
            guard let self, index < self.sheets.count, index < self.sheetFrames.count,
                  self.sheets[index].id == item.id else { return }
            let frame = self.sheetFrames[index].insetBy(dx: -self.selectionOutset, dy: -self.selectionOutset)
            self.setNeedsDisplay(frame)
        }
    }

    private func drawThumbnail(_ image: CGImage, in frame: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        // Full-quality resampling is restored as soon as motion pauses.
        context.interpolationQuality = isFastMotion ? .low : .high
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: frame.size))
        context.restoreGState()
    }
}
