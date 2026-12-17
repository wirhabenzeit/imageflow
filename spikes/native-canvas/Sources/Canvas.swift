import AppKit
import Foundation
import ImageIO
import IOSurface
import QuartzCore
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
/// Only the visible sheets and one neighbour on each side are retained by default.
/// With `CANVAS_RECENT=1`, extra recently used previews are retained in a bounded
/// recent pool behind the prioritized visible/neighbour previews.
final class SheetImageCache {
    static let shared = SheetImageCache()

    struct Key: Hashable {
        let itemID: UUID
        let bucket: Int
    }

    private let recentPreviewsEnabled: Bool
    private let maxEntries: Int
    private let maxRecentEntries: Int
    private let maxRecentBytes: Int
    private let buckets = [256, 384, 512, 768, 1024, 1280, 1536, 2048, 2400]
    private let decodeQueue = DispatchQueue(
        label: "dev.imageflow.canvas.sheet-decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private var images: [Key: CGImage] = [:]
    private var pending: Set<Key> = []
    /// Further completions for a decode already in flight.
    private var waiters: [Key: [() -> Void]] = [:]
    private var lastUse: [Key: Int] = [:]
    private var clock = 0
    private var retainedItemIDs: Set<UUID> = []

    init(
        recentPreviewsEnabled: Bool = ProcessInfo.processInfo.environment["CANVAS_RECENT"] == "1",
        maxEntries: Int = 6,
        maxRecentEntries: Int = 24,
        maxRecentBytes: Int = 64 * 1024 * 1024
    ) {
        self.recentPreviewsEnabled = recentPreviewsEnabled
        self.maxEntries = max(1, maxEntries)
        self.maxRecentEntries = max(0, maxRecentEntries)
        self.maxRecentBytes = max(0, maxRecentBytes)
    }

    static func bucket(forPixelWidth width: CGFloat) -> Int {
        let clamped = max(1, width)
        for step in [256, 384, 512, 768, 1024, 1280, 1536, 2048, 2400] where CGFloat(step) >= clamped {
            return step
        }
        return 2400
    }

    /// Keeps cached images belonging to the given sheets. Everything else is
    /// evicted by default; with the recent cache enabled, non-priority entries are
    /// only trimmed to the recent count/byte bounds.
    func retain(itemIDs: Set<UUID>) {
        retainedItemIDs = itemIDs
        if recentPreviewsEnabled {
            trimRecent()
            trimPriority()
            return
        }
        for key in images.keys where !itemIDs.contains(key.itemID) && !pinnedItemIDs.contains(key.itemID) {
            images.removeValue(forKey: key)
            lastUse.removeValue(forKey: key)
        }
    }

    /// The cached size of this sheet closest to `bucket`, preferring larger ones. Drawn while the exact size decodes
    /// (for example after a resize changes the bucket), so the sheet never falls back to a placeholder.
    func nearestImage(for id: UUID, bucket: Int) -> CGImage? {
        let keys = images.keys.filter { $0.itemID == id }
        guard let key = keys.min(by: { a, b in
            let da = a.bucket >= bucket ? a.bucket - bucket : (bucket - a.bucket) * 4
            let db = b.bucket >= bucket ? b.bucket - bucket : (bucket - b.bucket) * 4
            return da < db
        }) else { return nil }
        return images[key]
    }

    func image(for key: Key) -> CGImage? {
        guard let image = images[key] else { return nil }
        touch(key)
        return image
    }

    /// Returns a cached image immediately, or starts an asynchronous decode and
    /// returns nil (the caller draws a placeholder and `completion` runs on the
    /// main thread once the thumbnail is ready).
    @discardableResult
    func request(item: SheetItem, bucket: Int, completion: @escaping () -> Void) -> CGImage? {
        let key = Key(itemID: item.id, bucket: bucket)
        if let image = image(for: key) { return image }
        guard item.isReadable else { return nil }
        if pending.contains(key) {
            waiters[key, default: []].append(completion)
            return nil
        }
        pending.insert(key)
        let url = item.url
        let maxPixelSize = min(bucket, max(1, Int(item.pixelSize.width.rounded(.up))))
        decodeQueue.async { [weak self] in
            let decoded = Self.decode(url: url, maxPixelSize: maxPixelSize)
            DispatchQueue.main.async {
                guard let self else { return }
                self.pending.remove(key)
                if let decoded, self.shouldStore(key) {
                    self.store(decoded, for: key)
                }
                completion()
                for waiter in self.waiters.removeValue(forKey: key) ?? [] { waiter() }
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

    func store(_ image: CGImage, for key: Key) {
        images[key] = image
        touch(key)
        if recentPreviewsEnabled {
            trimRecent()
            trimPriority()
            return
        }
        let limit = maxEntries + images.keys.filter { pinnedItemIDs.contains($0.itemID) }.count
        if images.count > limit {
            let ordered = lastUse.filter { !pinnedItemIDs.contains($0.key.itemID) }.sorted { $0.value < $1.value }
            for (oldKey, _) in ordered.prefix(images.count - limit) {
                images.removeValue(forKey: oldKey)
                lastUse.removeValue(forKey: oldKey)
            }
        }
    }

    private func shouldStore(_ key: Key) -> Bool {
        recentPreviewsEnabled || retainedItemIDs.contains(key.itemID) || pinnedItemIDs.contains(key.itemID)
    }

    /// Sheets an animation is about to show: always stored, never evicted, until unpinned.
    private(set) var pinnedItemIDs = Set<UUID>()
    func pin(_ ids: Set<UUID>) { pinnedItemIDs = ids }

    private func isPriority(_ key: Key) -> Bool {
        retainedItemIDs.contains(key.itemID)
    }

    private func byteCost(of key: Key) -> Int {
        guard let image = images[key] else { return 0 }
        return max(0, image.bytesPerRow) * max(0, image.height)
    }

    private func trimRecent() {
        let recent = images.keys
            .filter { !isPriority($0) }
            .sorted { (lastUse[$0] ?? 0) < (lastUse[$1] ?? 0) }
        var count = recent.count
        var bytes = recent.reduce(0) { $0 + byteCost(of: $1) }
        for key in recent {
            guard count > maxRecentEntries || bytes > maxRecentBytes else { break }
            let cost = byteCost(of: key)
            images.removeValue(forKey: key)
            lastUse.removeValue(forKey: key)
            count -= 1
            bytes -= cost
        }
    }

    private func trimPriority() {
        let priority = images.keys
            .filter { isPriority($0) }
            .sorted { (lastUse[$0] ?? 0) < (lastUse[$1] ?? 0) }
        guard priority.count > maxEntries else { return }
        for key in priority.prefix(priority.count - maxEntries) {
            images.removeValue(forKey: key)
            lastUse.removeValue(forKey: key)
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
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        switch ProcessInfo.processInfo.environment["CANVAS_BUFFER"] {
        case "bitmap":
            return SheetPreviewBuffer.bitmapImage(from: thumbnail) ?? thumbnail
        case "surface":
            return SheetPreviewBuffer.surfaceImage(from: thumbnail) ?? thumbnail
        default:
            return thumbnail
        }
    }
}

/// Opt-in worker-side preparation of preview buffers:
/// `CANVAS_BUFFER=bitmap` eagerly renders into an sRGB premultiplied BGRA CGContext;
/// `CANVAS_BUFFER=surface` renders into an immutable BGRA IOSurface and returns a
/// CGImage backed directly by that surface.
private enum SheetPreviewBuffer {
    private static let pixelFormatBGRA: Int = 0x42475241 // 'BGRA'
    private static let rowAlignment = 64
    private static let surfacesLock = NSLock()
    private static let surfaces = NSMapTable<AnyObject, AnyObject>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: [.weakMemory]
    )

    private static func alignedBytesPerRow(forWidth width: Int) -> Int? {
        guard width > 0, width <= Int.max / 4 else { return nil }
        let row = width * 4
        guard row <= Int.max - (rowAlignment - 1) else { return nil }
        return (row + rowAlignment - 1) & ~(rowAlignment - 1)
    }

    private static var colorSpace: CGColorSpace? {
        CGColorSpace(name: CGColorSpace.sRGB)
    }

    private static var bitmapInfo: CGBitmapInfo {
        CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private static func draw(_ image: CGImage, into context: CGContext) {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.clear(rect)
        context.interpolationQuality = .high
        context.draw(image, in: rect)
    }

    static func bitmapImage(from image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let bytesPerRow = alignedBytesPerRow(forWidth: width),
              let space = colorSpace,
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: space,
                  bitmapInfo: bitmapInfo.rawValue
              ) else { return nil }
        draw(image, into: context)
        return context.makeImage()
    }

    static func surfaceImage(from image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let requestedBytesPerRow = alignedBytesPerRow(forWidth: width),
              let space = colorSpace else { return nil }
        let properties: [CFString: Any] = [
            kIOSurfaceWidth: width,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfaceHeight: height,
            kIOSurfaceBytesPerRow: requestedBytesPerRow,
            kIOSurfacePixelFormat: pixelFormatBGRA,
            kIOSurfaceAllocSize: requestedBytesPerRow * height
        ]
        guard let surface = IOSurfaceCreate(properties as CFDictionary) else { return nil }
        guard IOSurfaceLock(surface, [], nil) == KERN_SUCCESS else { return nil }

        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        let allocSize = IOSurfaceGetAllocSize(surface)
        let baseAddress = IOSurfaceGetBaseAddress(surface)
        var drew = false
        if bytesPerRow >= requestedBytesPerRow,
           bytesPerRow <= Int.max / height,
           allocSize >= bytesPerRow * height,
           let context = CGContext(
               data: baseAddress,
               width: width,
               height: height,
               bitsPerComponent: 8,
               bytesPerRow: bytesPerRow,
               space: space,
               bitmapInfo: bitmapInfo.rawValue
           ) {
            draw(image, into: context)
            drew = true
        }
        IOSurfaceUnlock(surface, [], nil)
        guard drew else { return nil }

        let info = Unmanaged.passRetained(surface)
        guard let provider = CGDataProvider(
            dataInfo: info.toOpaque(),
            data: baseAddress,
            size: allocSize,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<IOSurface>.fromOpaque(info).release()
            }
        ) else {
            info.release()
            return nil
        }
        guard let result = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: space,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else { return nil }

        surfacesLock.lock()
        surfaces.setObject(surface, forKey: result as AnyObject)
        surfacesLock.unlock()
        return result
    }

    static func layerContents(for image: CGImage) -> Any {
        surfacesLock.lock()
        let surface = surfaces.object(forKey: image as AnyObject) as? IOSurface
        surfacesLock.unlock()
        return surface ?? image
    }
}

final class CanvasScrollView: NSScrollView {
    let document = SheetDocumentView(frame: .zero)

    var onViewportChange: (() -> Void)?

    private var isUpdatingLayout = false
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

        contentView.postsBoundsChangedNotifications = true
        clipObservation = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: contentView,
            queue: nil
        ) { [weak self] _ in
            self?.notifyViewportChange()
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

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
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
        document.viewportDidChange()
        onViewportChange?()
    }

    func focusSheetForEditing(_ index: Int, animated: Bool = false) {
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
            document.ensureRectVisible(frame, animated: animated)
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
        document.magnificationDidChange()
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
        didSet {
            if previewLayersEnabled {
                updatePreviewLayers(allowRefinement: false)
            } else {
                needsDisplay = true
            }
        }
    }

    var selection: Int = 0 {
        didSet {
            if oldValue != selection {
                if previewLayersEnabled {
                    refreshSelectionLayer()
                } else {
                    needsDisplay = true
                }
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
    /// Placeholder rectangles drawn to the screen, cumulative (tests check it does not grow when previews are replaced).
    private(set) var placeholderDraws = 0

    private let horizontalPadding: CGFloat = 24
    private let verticalPadding: CGFloat = 24
    private let sheetSpacing: CGFloat = 20
    // Windowed Chromium lays out its viewport in integer CSS pixels.
    var integralSheetFrames = false
    private let selectionOutset: CGFloat = 4

    // Core Animation preview path. Opt in with CANVAS_LAYERS=1 for A/B comparisons.
    private let previewLayersEnabled = ProcessInfo.processInfo.environment["CANVAS_LAYERS"] == "1"
    private let previewSettleDelay: TimeInterval = 0.12
    private var sheetLayers: [Int: CALayer] = [:]
    private var sheetLayerItemIDs: [Int: UUID] = [:]
    private var sheetLayerBuckets: [Int: Int] = [:]
    private var selectionLayer: CALayer?
    private var settleWorkItem: DispatchWorkItem?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurePreviewLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurePreviewLayers()
    }

    deinit {
        settleWorkItem?.cancel()
    }

    private func configurePreviewLayers() {
        guard previewLayersEnabled else { return }
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.isGeometryFlipped = isFlipped
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false
    }

    override func makeBackingLayer() -> CALayer {
        let backing = super.makeBackingLayer()
        backing.isGeometryFlipped = isFlipped
        backing.backgroundColor = NSColor.clear.cgColor
        backing.masksToBounds = false
        return backing
    }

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
        // AppKit asks for this when the editor view moves onto the selected sheet and takes focus. An animated
        // scroll is already on its way there; jumping now would show the destination before it is decoded.
        if isAnimatingScroll { return false }
        return ensureRectVisible(rect)
    }

    /// Minimally scrolls `rect` into view if it does not intersect the visible
    /// region at all. Returns true when the viewport moved.
    @discardableResult
    func ensureRectVisible(_ rect: NSRect, padding: CGFloat = 0, animated: Bool = false) -> Bool {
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
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            animateScroll(to: constrained, from: visible, clipView: clipView, scrollView: scrollView)
        } else {
            clipView.scroll(to: constrained)
            scrollView.reflectScrolledClipView(clipView)
        }
        return true
    }

    /// Sheets kept decoded while an animated scroll passes over them (normally only visible sheets ±1 stay cached).
    private var prefetchedItemIDs = Set<UUID>()
    private var scrollGeneration = 0
    /// From the request until the animated scroll lands, including while its sheets decode.
    private(set) var isAnimatingScroll = false

    /// Scrolls without ever showing an undecoded sheet: decodes every sheet the animated stretch will show first, and
    /// for a distance over one viewport jumps to within ¾ of a viewport of the target before animating the rest.
    private func animateScroll(to target: CGPoint, from visible: CGRect, clipView: NSClipView, scrollView: NSScrollView) {
        scrollGeneration += 1
        let generation = scrollGeneration
        let reach = visible.height * 0.75
        var start = visible.origin
        if abs(target.y - start.y) > reach { start.y = target.y + (start.y < target.y ? -reach : reach) }
        if abs(target.x - start.x) > visible.width * 0.75 { start.x = target.x }
        let path = CGRect(origin: start, size: visible.size).union(CGRect(origin: target, size: visible.size))
        let scale = (window?.backingScaleFactor ?? 2) * scrollView.magnification
        let needed = sheetFrames.indices.filter { $0 < sheets.count && sheetFrames[$0].intersects(path) }
        let cache = SheetImageCache.shared
        let work = needed.compactMap { index -> (SheetItem, Int)? in
            let bucket = SheetImageCache.bucket(forPixelWidth: sheetFrames[index].width * scale)
            let item = sheets[index]
            return cache.image(for: SheetImageCache.Key(itemID: item.id, bucket: bucket)) == nil ? (item, bucket) : nil
        }
        prefetchedItemIDs = Set(needed.map { sheets[$0].id })
        cache.pin(prefetchedItemIDs.union(reorderOffsets.keys.filter { $0 < sheets.count }.map { sheets[$0].id }))
        isAnimatingScroll = true
        if ProcessInfo.processInfo.environment["CANVAS_TRACE_PLACEHOLDERS"] == "1" {
            fputs("SCROLL from \(Int(visible.minY)) start \(Int(start.y)) target \(Int(target.y)) needed \(needed.map { $0 + 1 }) decoding \(work.count)\n", stderr)
        }
        Task { @MainActor [weak self] in
            for (item, bucket) in work {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    var finished = false
                    let image = cache.request(item: item, bucket: bucket) {
                        if !finished { finished = true; done.resume() }
                    }
                    // Cached already, or unreadable: no completion follows.
                    if !finished && (image != nil || !item.isReadable) {
                        finished = true; done.resume()
                    }
                }
            }
            guard let self, generation == self.scrollGeneration else { return }
            if start != clipView.bounds.origin {
                clipView.scroll(to: start)
                scrollView.reflectScrolledClipView(clipView)
            }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = Self.reorderDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clipView.animator().setBoundsOrigin(target)
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, generation == self.scrollGeneration else { return }
                    scrollView.reflectScrolledClipView(clipView)
                    self.prefetchedItemIDs = []
                    SheetImageCache.shared.pin([])
                    self.isAnimatingScroll = false
                }
            })
        }
    }

    // MARK: Reorder animation

    static let reorderDuration: CFTimeInterval = 0.3
    /// Offset from each sheet's final frame to where it was drawn before a reorder, keyed by its new index.
    private var reorderOffsets: [Int: CGPoint] = [:]
    private var reorderStarted: CFTimeInterval = 0
    private var reorderTimer: Timer?
    var isAnimatingReorder: Bool { !reorderOffsets.isEmpty }

    /// Slides sheets from the positions they had in `previous` (item IDs in their old order) to their current
    /// frames. Sheets keep their size when reordered, so the old position of a sheet is the frame now at its old index.
    func animateReorder(from previous: [UUID]) {
        var oldIndex: [UUID: Int] = [:]
        for (index, id) in previous.enumerated() where oldIndex[id] == nil { oldIndex[id] = index }
        var offsets: [Int: CGPoint] = [:]
        for (index, sheet) in sheets.enumerated() where index < sheetFrames.count {
            guard let old = oldIndex[sheet.id], old != index, old < sheetFrames.count,
                  sheetFrames[old].size == sheetFrames[index].size else { continue }
            offsets[index] = CGPoint(x: sheetFrames[old].minX - sheetFrames[index].minX,
                                     y: sheetFrames[old].minY - sheetFrames[index].minY)
        }
        reorderTimer?.invalidate()
        reorderTimer = nil
        guard !offsets.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            reorderOffsets = [:]
            needsDisplay = true
            return
        }
        reorderOffsets = offsets
        reorderStarted = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 120.0, target: self, selector: #selector(reorderTick),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        reorderTimer = timer
        needsDisplay = true
    }

    @objc private func reorderTick() {
        if CACurrentMediaTime() - reorderStarted >= Self.reorderDuration {
            reorderTimer?.invalidate()
            reorderTimer = nil
            reorderOffsets = [:]
        }
        needsDisplay = true
    }

    /// Where a sheet is drawn: its frame, or on its way there during a reorder animation.
    func displayFrame(_ index: Int) -> NSRect {
        let frame = sheetFrames[index]
        guard let offset = reorderOffsets[index] else { return frame }
        let t = min(1, max(0, (CACurrentMediaTime() - reorderStarted) / Self.reorderDuration))
        let remaining = CGFloat(pow(1 - t, 3))
        return frame.offsetBy(dx: offset.x * remaining, dy: offset.y * remaining)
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
        if previewLayersEnabled {
            updatePreviewLayers(allowRefinement: false)
            schedulePreviewSettle()
        } else {
            needsDisplay = true
        }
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

    func magnificationDidChange() {
        if previewLayersEnabled {
            viewportDidChange()
        } else {
            needsDisplay = true
        }
    }

    func viewportDidChange() {
        guard previewLayersEnabled else { return }
        updatePreviewLayers(allowRefinement: false)
        schedulePreviewSettle()
    }

    // MARK: - Persistent preview layers

    private var previewBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private static func withoutLayerActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    private func schedulePreviewSettle() {
        guard previewLayersEnabled else { return }
        settleWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.settleWorkItem = nil
            self.updatePreviewLayers(allowRefinement: true)
        }
        settleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + previewSettleDelay, execute: work)
    }

    private func desiredPreviewIndices(in visible: CGRect) -> [Int] {
        let count = min(sheets.count, sheetFrames.count)
        guard count > 0 else { return [] }
        var visibleIndices: [Int] = []
        for index in 0..<count where sheetFrames[index].intersects(visible) {
            visibleIndices.append(index)
        }
        // Keep all visible sheets even in tall windows or at minimum zoom.
        guard let first = visibleIndices.first, let last = visibleIndices.last else { return [] }
        return Array(max(0, first - 1)...min(count - 1, last + 1))
    }

    private func ensureSheetLayer(_ index: Int, in root: CALayer) -> CALayer {
        if let existing = sheetLayers[index] { return existing }
        let sheetLayer = CALayer()
        sheetLayer.name = "sheet-\(index)"
        sheetLayer.zPosition = -2
        sheetLayer.contentsGravity = .resize
        sheetLayer.minificationFilter = .trilinear
        sheetLayer.magnificationFilter = .linear
        sheetLayer.masksToBounds = true
        sheetLayer.cornerRadius = 6
        root.addSublayer(sheetLayer)
        sheetLayers[index] = sheetLayer
        return sheetLayer
    }

    private func ensureSelectionLayer(in root: CALayer) -> CALayer {
        if let existing = selectionLayer { return existing }
        let overlay = CALayer()
        overlay.name = "selection"
        overlay.zPosition = -1
        overlay.backgroundColor = NSColor.clear.cgColor
        overlay.borderColor = NSColor.controlAccentColor.cgColor
        overlay.borderWidth = 3
        overlay.cornerRadius = 8
        overlay.masksToBounds = false
        root.addSublayer(overlay)
        selectionLayer = overlay
        return overlay
    }

    private func refreshSelectionLayer() {
        guard previewLayersEnabled, let root = layer else { return }
        Self.withoutLayerActions {
            syncSelectionLayer(in: root)
        }
    }

    private func syncSelectionLayer(in root: CALayer) {
        let overlay = ensureSelectionLayer(in: root)
        guard sheets.indices.contains(selection), sheetFrames.indices.contains(selection) else {
            overlay.isHidden = true
            return
        }
        overlay.isHidden = false
        overlay.frame = sheetFrames[selection].insetBy(dx: -selectionOutset, dy: -selectionOutset)
        overlay.borderColor = NSColor.controlAccentColor.cgColor
        overlay.borderWidth = 3
        overlay.cornerRadius = 8
        overlay.contentsScale = previewBackingScale
    }

    private func showPlaceholder(on sheetLayer: CALayer, index: Int) {
        sheetLayer.contents = nil
        sheetLayer.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        sheetLayer.cornerRadius = 6
        sheetLayer.masksToBounds = true
        placeholders.insert(index)
    }

    private func installPreviewImage(_ image: CGImage, bucket: Int, index: Int, on sheetLayer: CALayer) {
        sheetLayer.contents = SheetPreviewBuffer.layerContents(for: image)
        sheetLayer.backgroundColor = NSColor.clear.cgColor
        sheetLayer.cornerRadius = 0
        sheetLayer.masksToBounds = false
        sheetLayer.contentsGravity = .resize
        sheetLayerBuckets[index] = bucket
        placeholders.remove(index)
    }

    private func updatePreviewLayers(allowRefinement: Bool) {
        guard previewLayersEnabled, let root = layer else { return }
        let visible = visibleRect
        let desired = desiredPreviewIndices(in: visible)
        let desiredSet = Set(desired)
        let cache = SheetImageCache.shared
        let scale = previewBackingScale
        let magnification = enclosingScrollView?.magnification ?? 1
        let pixelScale = scale * magnification

        for index in Array(sheetLayers.keys) where !desiredSet.contains(index) {
            sheetLayers.removeValue(forKey: index)?.removeFromSuperlayer()
            sheetLayerItemIDs.removeValue(forKey: index)
            sheetLayerBuckets.removeValue(forKey: index)
            placeholders.remove(index)
        }

        var keepIDs = Set<UUID>()
        for index in desired where index < sheets.count {
            keepIDs.insert(sheets[index].id)
        }
        cache.retain(itemIDs: keepIDs.union(prefetchedItemIDs))

        Self.withoutLayerActions {
            for index in desired where index < sheets.count && index < sheetFrames.count {
                let item = sheets[index]
                let sheetLayer = ensureSheetLayer(index, in: root)
                let frame = sheetFrames[index]

                if sheetLayerItemIDs[index] != item.id {
                    sheetLayerItemIDs[index] = item.id
                    sheetLayerBuckets.removeValue(forKey: index)
                    showPlaceholder(on: sheetLayer, index: index)
                }
                if sheetLayer.frame != frame {
                    sheetLayer.frame = frame
                }
                if sheetLayer.contentsScale != scale {
                    sheetLayer.contentsScale = scale
                }
                if sheetLayer.contents == nil {
                    placeholders.insert(index)
                } else if placeholders.contains(index) {
                    placeholders.remove(index)
                }

                let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
                let key = SheetImageCache.Key(itemID: item.id, bucket: bucket)
                let installedBucket = sheetLayerBuckets[index]
                let hasContents = sheetLayer.contents != nil

                if let image = cache.image(for: key) {
                    if !hasContents || (allowRefinement && installedBucket != bucket) || installedBucket == nil {
                        installPreviewImage(image, bucket: bucket, index: index, on: sheetLayer)
                    }
                } else if !hasContents {
                    if item.isReadable {
                        requestThumbnail(index: index, bucket: bucket, cache: cache)
                    }
                } else if allowRefinement && installedBucket != bucket && item.isReadable {
                    // Keep the existing preview on screen while the final bucket decodes.
                    requestThumbnail(index: index, bucket: bucket, cache: cache)
                }
            }
            syncSelectionLayer(in: root)
        }
    }

    private func previewImageDecoded(index: Int, itemID: UUID, bucket: Int, cache: SheetImageCache) {
        guard previewLayersEnabled else { return }
        guard let sheetLayer = sheetLayers[index],
              index < sheets.count, sheets[index].id == itemID,
              index < sheetFrames.count,
              sheetLayerItemIDs[index] == itemID else { return }
        let key = SheetImageCache.Key(itemID: itemID, bucket: bucket)
        guard let image = cache.image(for: key) else { return }
        let scale = previewBackingScale
        let magnification = enclosingScrollView?.magnification ?? 1
        let desiredBucket = SheetImageCache.bucket(forPixelWidth: sheetFrames[index].width * scale * magnification)
        let needsFallback = sheetLayer.contents == nil
        let isFinalBucket = settleWorkItem == nil && bucket == desiredBucket
        guard needsFallback || isFinalBucket else { return }

        Self.withoutLayerActions {
            let frame = sheetFrames[index]
            if sheetLayer.frame != frame {
                sheetLayer.frame = frame
            }
            if sheetLayer.contentsScale != scale {
                sheetLayer.contentsScale = scale
            }
            installPreviewImage(image, bucket: bucket, index: index, on: sheetLayer)
        }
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
        // Bitmap snapshots still need the drawing path. The screen uses sheet layers.
        if previewLayersEnabled && NSGraphicsContext.current?.isDrawingToScreen == true { return }
        let dirty = dirtyRect.intersection(visibleRect)
        guard !dirty.isEmpty else { return }

        let visible = visibleRect
        let cache = SheetImageCache.shared
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let magnification = enclosingScrollView?.magnification ?? 1
        let pixelScale = scale * magnification

        // Retain the visible sheets plus one neighbour on each side; evict the rest.
        var visibleIndices: [Int] = []
        for (index, frame) in sheetFrames.enumerated()
            where index < sheets.count && frame.intersects(visible) {
            visibleIndices.append(index)
        }
        var keepIndices = Set<Int>()
        if let first = visibleIndices.first, let last = visibleIndices.last {
            let lower = max(0, first - 1)
            let upper = min(sheets.count - 1, last + 1)
            if lower <= upper {
                for index in lower...upper { keepIndices.insert(index) }
            }
        }
        // During a reorder slide a sheet is drawn between its old and new place: keep every sliding sheet
        // that is drawn on screen, or the moved sheet's image is evicted on the first frame.
        for index in reorderOffsets.keys where index < sheetFrames.count && displayFrame(index).intersects(visible) {
            keepIndices.insert(index)
        }
        var keepIDs = Set<UUID>()
        for index in keepIndices where index < sheets.count {
            keepIDs.insert(sheets[index].id)
        }
        cache.retain(itemIDs: keepIDs.union(prefetchedItemIDs))

        // Start decoding visible sheets and their immediate neighbours early.
        for index in keepIndices.sorted() where index < sheetFrames.count {
            let frame = sheetFrames[index]
            guard frame.width > 0 else { continue }
            let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
            if cache.image(for: SheetImageCache.Key(itemID: sheets[index].id, bucket: bucket)) == nil {
                requestThumbnail(index: index, bucket: bucket, cache: cache)
            }
        }

        // Sheets sliding to a new position draw last, the farthest-travelling on top.
        let order = sheets.indices.filter { $0 < sheetFrames.count }.sorted { a, b in
            let da = reorderOffsets[a].map { hypot($0.x, $0.y) } ?? -1
            let db = reorderOffsets[b].map { hypot($0.x, $0.y) } ?? -1
            return da == db ? a < b : da < db
        }
        for index in order {
            let sheet = sheets[index]
            let frame = displayFrame(index)
            let highlightFrame = frame.insetBy(dx: -selectionOutset, dy: -selectionOutset)
            let checkRect = index == selection ? highlightFrame : frame
            guard checkRect.intersects(dirty) else { continue }

            let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
            let key = SheetImageCache.Key(itemID: sheet.id, bucket: bucket)
            if let cgImage = cache.image(for: key) ?? requestThumbnail(index: index, bucket: bucket, cache: cache)
                ?? cache.nearestImage(for: sheet.id, bucket: bucket) {
                drawThumbnail(cgImage, in: frame)
                placeholders.remove(index)
            } else {
                placeholders.insert(index)
                if NSGraphicsContext.current?.isDrawingToScreen == true {
                    placeholderDraws += 1
                    if ProcessInfo.processInfo.environment["CANVAS_TRACE_PLACEHOLDERS"] == "1" {
                        fputs("PLACEHOLDER sheet \(index + 1) id \(sheet.id.uuidString.prefix(8)) visibleY \(Int(visible.minY))-\(Int(visible.maxY)) frameY \(Int(sheetFrames[index].minY)) drawnY \(Int(frame.minY)) scrolling \(isAnimatingScroll) sliding \(isAnimatingReorder) prefetched \(prefetchedItemIDs.contains(sheet.id)) bucket \(bucket) cachedNear \(cache.nearestImage(for: sheet.id, bucket: bucket) != nil)\n", stderr)
                    }
                }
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
            if self.previewLayersEnabled {
                self.previewImageDecoded(index: index, itemID: item.id, bucket: bucket, cache: cache)
            } else {
                let frame = self.sheetFrames[index].insetBy(dx: -self.selectionOutset, dy: -self.selectionOutset)
                self.setNeedsDisplay(frame)
            }
        }
    }

    private func drawThumbnail(_ image: CGImage, in frame: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.translateBy(x: frame.minX, y: frame.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: frame.size))
        context.restoreGState()
    }
}
