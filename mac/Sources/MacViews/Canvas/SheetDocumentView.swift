import AppKit
import QuartzCore
import ImageFlowUI

/// The sheets of the book, drawn from `SheetImageCache`. Scrolls to a sheet without showing undecoded previews,
/// and slides sheets to their new places after a reorder.
public final class SheetDocumentView: NSView {
    public struct ViewportAnchor {
        let sheetIndex: Int
        let u: CGFloat
        let v: CGFloat
    }

    public var sheets: [SheetItem] = [] {
        didSet {
            if oldValue.count == sheets.count, sheetFrames.count == sheets.count {
                var changed: [Int] = []
                for i in sheets.indices where sheets[i].id != oldValue[i].id {
                    changed.append(i)
                    if changed.count > 4 { break }
                }
                if !changed.isEmpty, changed.count <= 4,
                   changed.allSatisfy({ abs(sheets[$0].aspectRatio - oldValue[$0].aspectRatio) < 0.0001 }) {
                    syncVisibleTiles()
                    for i in changed where placeholderIndices.remove(i) != nil { invalidateSheet(at: i) }
                    return
                }
            }
            placeholderIndices.removeAll()
            hoverView?.hover = nil
            syncVisibleTiles()
            needsDisplay = true
        }
    }
    /// Which spread or cover of the book each of them is. Another picture of a sheet (`sheets[index] = …`) leaves it that sheet.
    public private(set) var sheetIDs: [String] = [] {
        didSet {
            places = Dictionary(zip(sheetIDs, sheetIDs.indices), uniquingKeysWith: { first, _ in first })
            sheetElements = sheetElements.filter { places[$0.key] != nil }
        }
    }
    private var places: [String: Int] = [:]
    /// Shows these in place of all that were there. One that was there keeps its caption until the captions are set anew.
    public func show(_ items: [SheetItem], ids: [String]) {
        let known = Dictionary(zip(sheetIDs, captions), uniquingKeysWith: { first, _ in first })
        if ids != sheetIDs {
            sheetIDs = ids
            if !known.isEmpty { captions = ids.map { known[$0] ?? SheetCaption(title: "") } }
        }
        sheets = items
    }
    /// What stands above each sheet.
    public var captions: [SheetCaption] = [] { didSet { if oldValue != captions { needsDisplay = true } } }
    /// The guides of a spread and of the cover, whether they show, and which sheet the cover is.
    public var spreadGuides: [SheetGuide] = [], coverGuides: [SheetGuide] = []
    public var showsGuides = false
    public var coverIndex: Int?
    public var guideViews: [Int: SheetGuidesView] = [:]
    public var hoverView: SheetHoverView?
    /// Of a sheet: the box at a point of it, in parts of it; and whether its pages have layouts of their own.
    public var boxUnder: ((Int, CGPoint) -> CGRect?)?
    public var isSplit: ((Int) -> Bool)?
    /// The menu of a sheet other than the one being edited.
    public var onMenu: ((Int) -> NSMenu?)?
    /// Sheets with no place on the canvas: a hidden cover.
    public var hiddenSheets: Set<Int> = []
    public var columns = 1

    public var selection = 0 {
        didSet {
            guard oldValue != selection else { return }
            hoverView?.hover = nil
            invalidateSheet(at: oldValue)
            invalidateSheet(at: selection)
            showPageOutline()
            tellAccessibility(.selectedChildrenChanged)
        }
    }

    /// Invalidates only the sheet's frame, selection ring, and caption rather than the entire scrollable document.
    private func invalidateSheet(at index: Int) {
        guard sheetFrames.indices.contains(index) else { return }
        let frame = displayFrame(index)
        guard frame.width > 0 else { return }
        let ring = frame.insetBy(dx: -(selectionOutset + 4), dy: -(selectionOutset + 4))
        let caption = captionFrame(above: frame).insetBy(dx: -4, dy: -4)
        setNeedsDisplay(ring.union(caption))
    }

    /// A click on another sheet than the selected one.
    public var onSelect: ((Int, _ point: CGPoint) -> Void)?
    /// A plain click on the selected sheet, with its position as a fraction of the sheet's size.
    public var onSelectedClick: ((Int, CGPoint) -> Void)?
    /// A smaller decoded image for jumps beyond the canvas cache. Match the exact
    /// item ID so an edited or reordered sheet never borrows another revision.
    public var fallbackImage: ((UUID) -> CGImage?)?
    /// What would get what is dragged over the canvas (CanvasDrops.swift).
    public var drop: DropHighlight? { didSet { if oldValue != drop || drop != nil { showDrop() } } }
    public var dropOutline: BoxOutlineView?
    /// What the open editor edits: its outline is the stronger one while it is there.
    public var edited: DropHighlight? {
        didSet {
            guard oldValue != edited else { return }
            showEdited()
            pageOutlineView?.isBehind = isEditingBox
            orderOverlays()
            if (oldValue?.box == nil) != (edited?.box == nil) { needsDisplay = true }
        }
    }
    public var editedOutline: BoxOutlineView?
    public var isEditingBox: Bool { editedOutline?.isHidden == false }
    /// The page of the selected sheet that is meant.
    public var pageOutline: PageOutline? {
        didSet {
            guard oldValue != pageOutline else { return }
            needsDisplay = true
            showPageOutline()
        }
    }
    public var pageOutlineView: PageOutlineView?
    /// An arrow key while the canvas has the keys.
    public var onArrowKey: ((NSEvent.SpecialKey) -> Void)?
    private var clickStart: (index: Int, point: CGPoint)?

    public private(set) var sheetFrames: [CGRect] = []
    /// Placeholders drawn to the screen so far. Tests check that replacing or moving previews adds none.
    public private(set) var placeholderDraws = 0
    /// Sheets that currently have a placeholder rect painted in our backing store and need clearing once decoded.
    private var placeholderIndices = Set<Int>()
    /// GPU-composited sheet preview and shadow layers, sitting below the live editor and overlays so scrolling and
    /// zooming never rasterize 2400px thumbnails or alpha shadow bitmaps through CPU CoreGraphics (`RGBAf16`).
    private let shadowsHost = SheetTilesHostView(frame: .zero)
    private let tilesHost = SheetTilesHostView(frame: .zero)
    private var shadowLayers: [Int: CALayer] = [:]
    private var tileLayers: [Int: CALayer] = [:]
    /// Sharp parts of the sheets in view, by the ID of the preview each lies over, and their layers by sheet.
    public private(set) var details: [UUID: SheetDetail] = [:]
    private var detailLayers: [Int: CALayer] = [:]
    private static let noLayerActions: [String: CAAction] = [
        "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
        "contents": NSNull(), "contentsScale": NSNull(), "contentsCenter": NSNull(),
        "hidden": NSNull(), "zPosition": NSNull(),
        "sublayers": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull(),
    ]

    private let selectionOutset: CGFloat = 4

    public override var isFlipped: Bool { true }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func ensureTilesHost() {
        if tilesHost.superview !== self {
            tilesHost.frame = bounds
            addSubview(tilesHost, positioned: .below, relativeTo: nil)
        } else if tilesHost.frame != bounds {
            tilesHost.frame = bounds
        }
        if shadowsHost.superview !== self {
            shadowsHost.frame = bounds
            addSubview(shadowsHost, positioned: .below, relativeTo: tilesHost)
        } else if shadowsHost.frame != bounds {
            shadowsHost.frame = bounds
        }
    }

    // MARK: - Scrolling

    /// AppKit and web views ask the enclosing views to reveal a focused rect through this. A click on a visible sheet
    /// must never move the canvas, so only a rect entirely outside the viewport scrolls, and only far enough.
    @discardableResult
    public override func scrollToVisible(_ rect: NSRect) -> Bool {
        // An animated scroll is already on its way; jumping now would show the destination before it is decoded.
        if isAnimatingScroll { return false }
        return ensureRectVisible(rect)
    }

    /// Scrolls `rect` minimally into view if no part of it is visible, or, with `whole`, if any part is not. What
    /// lies under the toolbar is not visible. Returns whether the viewport moves.
    @discardableResult
    public func ensureRectVisible(_ rect: NSRect, padding: CGFloat = 0, whole: Bool = false, animated: Bool = false) -> Bool {
        guard let scrollView = enclosingScrollView else { return false }
        let clipView = scrollView.contentView
        let covered = clipView.documentVisibleRect
        let visible = (scrollView as? CanvasScrollView)?.uncoveredRect ?? covered
        let target = rect.insetBy(dx: -padding, dy: -padding)
        guard visible.width > 0, visible.height > 0, !target.isEmpty,
              whole ? !visible.contains(target) : !visible.intersects(target) else { return false }
        var origin = visible.origin
        if target.maxY > visible.maxY {
            origin.y = target.height >= visible.height ? target.minY : target.maxY - visible.height
        } else if target.minY < visible.minY {
            origin.y = target.height >= visible.height ? target.maxY - visible.height : target.minY
        }
        if target.maxX > visible.maxX {
            origin.x = target.width >= visible.width ? target.minX : target.maxX - visible.width
        } else if target.minX < visible.minX {
            origin.x = target.width >= visible.width ? target.maxX - visible.width : target.minX
        }
        origin.y -= visible.minY - covered.minY
        let constrained = clipView.constrainBoundsRect(CGRect(origin: origin, size: covered.size)).origin
        guard abs(constrained.x - covered.origin.x) > 0.5 || abs(constrained.y - covered.origin.y) > 0.5 else { return false }
        if animated && !reducesMotion() {
            animateScroll(to: constrained, from: covered, clipView: clipView, scrollView: scrollView)
        } else {
            clipView.scroll(to: constrained)
            scrollView.reflectScrolledClipView(clipView)
        }
        return true
    }

    /// Sheets an animated scroll passes over, kept decoded until it lands.
    private var prefetchedItemIDs = Set<UUID>()
    private var scrollGeneration = 0
    /// The pins each running scroll animation holds in `SheetImageCache.shared`, keyed by its generation, so the
    /// view can give them back if it deallocates before the animation completes.
    private var heldScrollPins: [Int: Set<UUID>] = [:]
    /// From the request until the animated scroll lands, including while its sheets decode.
    public private(set) var isAnimatingScroll = false

    deinit {
        // The pins and retained set live in the shared cache and must not outlive this view.
        let pins = heldScrollPins.values.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        let owner = ObjectIdentifier(self)
        Task { @MainActor in
            if !pins.isEmpty { SheetImageCache.shared.removePins(pins) }
            SheetImageCache.shared.evict(itemIDs: [], owner: owner)
        }
    }

    /// A scroll on its way. Of a long distance it shows the beginning and the end: what is between is left out at half time, where it is fastest.
    private struct Motion {
        let start: CGPoint, target: CGPoint
        /// How much of the distance is shown, at most.
        let shown: CGFloat
        /// It takes over from another scroll, so it is fast from the start: with a key held down in the sidebar the canvas would hardly move otherwise.
        let isFollowing: Bool

        func origin(at time: Double) -> CGPoint {
            let t = min(1, max(0, time)), part = CGFloat(isFollowing ? 1 - pow(1 - t, 3) : (1 - cos(.pi * t)) / 2)
            let way = target.y - start.y, length = min(abs(way), shown), sign: CGFloat = way < 0 ? -1 : 1
            let gone = length * part
            return CGPoint(x: start.x + (target.x - start.x) * part,
                           y: abs(way) <= shown || gone < length / 2 ? start.y + sign * gone : target.y - sign * (length - gone))
        }

        /// What the viewport passes over.
        func shows(_ frame: CGRect, viewport: CGSize) -> Bool {
            let way = target.y - start.y, half = min(abs(way), shown) / 2 * (way < 0 ? -1 : 1)
            let ends = abs(way) <= shown ? [(start.y, target.y)] : [(start.y, start.y + half), (target.y - half, target.y)]
            return ends.contains { frame.maxY > min($0.0, $0.1) && frame.minY < max($0.0, $0.1) + viewport.height }
        }
    }
    private let scrollFrames = MotionFrames()
    /// Whether anybody can see what moves. Tests replace it.
    public var isSeen: (NSWindow?) -> Bool = { $0?.isVisible == true && $0?.occlusionState.contains(.visible) == true }
    /// The user's Reduce Motion. Tests replace it: it is on where they run on hosted Macs.
    public var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// A running display link that tells `target` of every frame. Tests replace it with one that stands still.
    lazy var startDisplayLink: (DisplayLinkTarget) -> CADisplayLink? = { [unowned self] target in
        let link = displayLink(target: target, selector: #selector(DisplayLinkTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        return link
    }
    private var stoppedAt: TimeInterval = -1
    private var afterScroll: [() -> Void] = []

    /// Runs `body` once no scroll is on its way: at once, or when the canvas has come to rest.
    public func whenScrollEnds(_ body: @escaping () -> Void) {
        if isAnimatingScroll { afterScroll.append(body) } else { body() }
    }

    /// The canvas stays where it is, whatever scroll is on its way.
    public func stopScroll() {
        guard isAnimatingScroll else { return }
        if scrollFrames.link != nil { stoppedAt = ProcessInfo.processInfo.systemUptime }
        scrollGeneration += 1
        endScroll()
    }

    private func endScroll() {
        scrollFrames.stop()
        prefetchedItemIDs = []
        for pins in heldScrollPins.values { SheetImageCache.shared.removePins(pins) }
        heldScrollPins = [:]
        isAnimatingScroll = false
        let waiting = afterScroll
        afterScroll = []
        waiting.forEach { $0() }
    }

    /// Decodes every sheet the animation will show first, then scrolls. Where nobody sees it, the canvas is there at once.
    public func animateScroll(to target: CGPoint, from visible: CGRect, clipView: NSClipView, scrollView: NSScrollView) {
        scrollFrames.stop()
        scrollGeneration += 1
        guard isSeen(window) else {
            clipView.scroll(to: target)
            scrollView.reflectScrolledClipView(clipView)
            return endScroll()
        }
        let generation = scrollGeneration
        let motion = Motion(start: visible.origin, target: target, shown: visible.height * 3,
                            isFollowing: ProcessInfo.processInfo.systemUptime - stoppedAt < 0.1)
        let scale = (window?.backingScaleFactor ?? 2) * scrollView.magnification
        let needed = sheetFrames.indices.filter { $0 < sheets.count && motion.shows(sheetFrames[$0], viewport: visible.size) }
        let cache = SheetImageCache.shared
        let work = needed.compactMap { index -> (SheetItem, Int)? in
            let bucket = SheetImageCache.bucket(forPixelWidth: sheetFrames[index].width * scale)
            let item = sheets[index]
            return cache.image(for: .init(itemID: item.id, bucket: bucket)) == nil ? (item, bucket) : nil
        }
        prefetchedItemIDs = Set(needed.map { sheets[$0].id })
        // Pin the sheets the animation shows plus any still sliding from a reorder. The pins are ref-counted, so
        // this run only ever removes its own: an overlapping scroll's or reorder's pins stay put.
        let pins = prefetchedItemIDs.union(Set(reorderOffsets.keys.compactMap { $0 < sheets.count ? sheets[$0].id : nil }))
        heldScrollPins[generation] = pins
        cache.addPins(pins)
        isAnimatingScroll = true
        Task { @MainActor [weak self, weak clipView, weak scrollView] in
            await Self.decodeForScroll(work, cache: cache)
            guard let self, let clipView, let scrollView, generation == self.scrollGeneration else { return }
            let started = CACurrentMediaTime()
            var last = clipView.bounds.origin
            let step: @MainActor () -> Void = { [weak self, weak clipView, weak scrollView] in
                guard let self, let clipView, let scrollView, generation == self.scrollGeneration else { return }
                // The user scrolls or zooms, or the canvas was laid out again: it is where that put it.
                guard clipView.bounds.origin == last else { return self.endScroll() }
                let time = (CACurrentMediaTime() - started) / Self.motionDuration
                clipView.scroll(to: motion.origin(at: time))
                scrollView.reflectScrolledClipView(clipView)
                last = clipView.bounds.origin
                if time >= 1 { self.endScroll() }
            }
            self.scrollFrames.link = self.startDisplayLink(DisplayLinkTarget { _ in step() })
            self.scrollFrames.deadline = Self.afterMotion(step)
        }
    }

    /// Starts every missing sheet's decode at once and returns when each is ready (decoded, cached already or
    /// unreadable), so the animation can begin as soon as its whole path can be drawn.
    private static func decodeForScroll(_ work: [(SheetItem, Int)], cache: SheetImageCache) async {
        await withTaskGroup(of: Void.self) { group in
            for (item, bucket) in work {
                group.addTask {
                    await Self.awaitDecoded(item, bucket: bucket, cache: cache)
                }
            }
        }
    }

    private static func awaitDecoded(_ item: SheetItem, bucket: Int, cache: SheetImageCache) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var finished = false
            let image = cache.request(item: item, bucket: bucket) {
                if !finished { finished = true; done.resume() }
            }
            // Cached already, or unreadable: no completion follows.
            if !finished && (image != nil || !item.isReadable) { finished = true; done.resume() }
        }
    }

    // MARK: - Reorder animation

    public static let motionDuration: CFTimeInterval = 0.3
    /// Once, when a motion that begins now is over.
    private static func afterMotion(_ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: motionDuration + 0.05, repeats: false) { _ in MainActor.assumeIsolated { body() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
    /// Offset from each sheet's frame to where it was before a reorder, keyed by its new index.
    private var reorderOffsets: [Int: CGPoint] = [:]
    private var reorderStarted: CFTimeInterval = 0
    private let reorderFrames = MotionFrames()
    public var isAnimatingReorder: Bool { !reorderOffsets.isEmpty }

    /// Slides sheets from where they were in `previous` (sheet IDs in their old order) to their frames. A reorder
    /// keeps every sheet's size, so a sheet's old position is the frame now at its old index.
    public func animateReorder(from previous: [UUID]) {
        var oldIndex: [UUID: Int] = [:]
        for (index, id) in previous.enumerated() where oldIndex[id] == nil { oldIndex[id] = index }
        var offsets: [Int: CGPoint] = [:]
        for (index, sheet) in sheets.enumerated() where index < sheetFrames.count {
            guard let old = oldIndex[sheet.id], old != index, old < sheetFrames.count,
                  sheetFrames[old].size == sheetFrames[index].size else { continue }
            offsets[index] = CGPoint(x: sheetFrames[old].minX - sheetFrames[index].minX,
                                     y: sheetFrames[old].minY - sheetFrames[index].minY)
        }
        guard !offsets.isEmpty, isSeen(window), !reducesMotion() else {
            if isAnimatingReorder { endReorder() }
            needsDisplay = true
            return
        }
        reorderFrames.stop()
        reorderOffsets = offsets
        needsDisplay = true
        reorderStarted = CACurrentMediaTime()
        syncVisibleTiles()
        showPageOutline()
        placeGuides()
        let proxy = DisplayLinkTarget { [weak self] link in
            guard let self else { return link.invalidate() }
            self.reorderTick()
        }
        reorderFrames.deadline = Self.afterMotion { [weak self] in self?.reorderTick() }
        reorderFrames.link = startDisplayLink(proxy)
    }

    private func reorderTick() {
        if CACurrentMediaTime() - reorderStarted >= Self.motionDuration { return endReorder() }
        syncVisibleTiles()
        needsDisplay = true
    }

    private func endReorder() {
        reorderFrames.stop()
        reorderOffsets = [:]
        showPageOutline()
        placeGuides()
        syncVisibleTiles()
        needsDisplay = true
    }

    /// Where a sheet is drawn: its frame, or on its way there during a reorder (ease-out cubic).
    public func displayFrame(_ index: Int) -> NSRect {
        let frame = sheetFrames[index]
        guard let offset = reorderOffsets[index] else { return frame }
        let t = min(1, max(0, (CACurrentMediaTime() - reorderStarted) / Self.motionDuration))
        let remaining = CGFloat(pow(1 - t, 3))
        return frame.offsetBy(dx: offset.x * remaining, dy: offset.y * remaining)
    }

    // MARK: - Layout

    @discardableResult
    public func layoutSheets(width: CGFloat) -> Bool {
        guard width >= 1 else { return false }
        let (frames, height) = SheetLayout.frames(aspects: sheets.map(\.aspectRatio), hidden: hiddenSheets, columns: columns, width: width)
        let size = CGSize(width: width, height: height)
        guard frames != sheetFrames || bounds.size != size else { return false }
        sheetFrames = frames
        hoverView?.hover = nil
        showPageOutline()
        if bounds.size != size { setFrameSize(size) }
        syncVisibleTiles()
        placeGuides()
        needsDisplay = true
        tellAccessibility(.layoutChanged)
        return true
    }

    public func viewportAnchor(in scrollView: NSScrollView) -> ViewportAnchor? {
        let visible = scrollView.contentView.documentVisibleRect
        guard !sheetFrames.isEmpty, visible.width > 0, visible.height > 0 else { return nil }
        let point = CGPoint(x: visible.midX, y: visible.midY)
        let index = sheetFrames.lastIndex { $0.minY <= point.y } ?? 0
        let frame = sheetFrames[index]
        return ViewportAnchor(sheetIndex: index,
                              u: frame.width > 0 ? (point.x - frame.minX) / frame.width : 0,
                              v: frame.height > 0 ? (point.y - frame.minY) / frame.height : 0)
    }

    public func restoreViewport(_ anchor: ViewportAnchor, in scrollView: NSScrollView) {
        guard !sheetFrames.isEmpty else { return }
        let frame = sheetFrames[min(max(anchor.sheetIndex, 0), sheetFrames.count - 1)]
        let point = CGPoint(x: frame.minX + anchor.u * frame.width, y: frame.minY + anchor.v * frame.height)
        let clipView = scrollView.contentView
        let visible = clipView.documentVisibleRect
        guard visible.width > 0, visible.height > 0 else { return }
        let proposed = CGRect(x: point.x - visible.width / 2, y: point.y - visible.height / 2,
                              width: visible.width, height: visible.height)
        clipView.scroll(to: clipView.constrainBoundsRect(proposed).origin)
        scrollView.reflectScrolledClipView(clipView)
    }

    // MARK: - Keys

    public override var acceptsFirstResponder: Bool { true }

    public override func keyDown(with event: NSEvent) {
        let keys: [NSEvent.SpecialKey] = [.upArrow, .downArrow, .leftArrow, .rightArrow]
        guard let key = event.specialKey, keys.contains(key), event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), let onArrowKey else {
            return super.keyDown(with: event)
        }
        onArrowKey(key)
    }

    // MARK: - Mouse

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    public override func mouseMoved(with event: NSEvent) { hover(at: convert(event.locationInWindow, from: nil)) }
    public override func mouseExited(with event: NSEvent) { hover(at: nil) }

    public override func menu(for event: NSEvent) -> NSMenu? {
        guard let index = sheetIndex(at: convert(event.locationInWindow, from: nil)) else { return super.menu(for: event) }
        window?.makeFirstResponder(self)
        hover(at: nil)
        return onMenu?(index)
    }

    public override func mouseDown(with event: NSEvent) {
        clickStart = nil
        let point = convert(event.locationInWindow, from: nil)
        guard let index = sheetFrames.firstIndex(where: { $0.contains(point) }), index < sheets.count else { return }
        if index != selection {
            let rect = sheetFrames[index]
            window?.makeFirstResponder(self)
            onSelect?(index, CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height))
        } else if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            clickStart = (index, point)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let start = clickStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        if hypot(point.x - start.point.x, point.y - start.point.y) > 4 { clickStart = nil }
    }

    public override func mouseUp(with event: NSEvent) {
        defer { clickStart = nil }
        guard let start = clickStart, selection == start.index, sheetFrames.indices.contains(selection) else { return }
        let point = convert(event.locationInWindow, from: nil)
        let rect = sheetFrames[selection]
        guard rect.contains(point), hypot(point.x - start.point.x, point.y - start.point.y) <= 4 else { return }
        onSelectedClick?(selection, CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height))
    }

    // MARK: - Accessibility

    /// What VoiceOver and Switch Control have of each sheet, by its ID: made when they first ask, and kept, so that the one they are on stays the same
    /// while its preview is replaced, the canvas is laid out again or the sheets are in another order. An element reads what it says from the view.
    private var sheetElements: [String: SheetAccessibilityElement] = [:]

    /// The sheets are what there is to go to. The canvas around them (`CanvasScrollView`) says what they are of.
    public override func isAccessibilityElement() -> Bool { false }
    public override func accessibilityRole() -> NSAccessibility.Role? { .list }
    public override func accessibilityLabel() -> String? { "Book Canvas" }
    /// Those with a place on the canvas: not a hidden cover. The live editor and what lies over the sheets have nothing to say of their own.
    public override func accessibilityChildren() -> [Any]? { shownElements }
    public override func accessibilitySelectedChildren() -> [Any]? { shownElements.filter { $0.isAccessibilitySelected() } }
    /// `point` is on the screen, as for every view.
    public override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        // AppKit asks on the main thread, which this method's declaration, unlike the ones above, does not say.
        let element = MainActor.assumeIsolated { window.flatMap { sheetIndex(at: convert($0.convertPoint(fromScreen: point), from: nil)) }.flatMap(accessibilityElement) }
        return element ?? super.accessibilityHitTest(point)
    }

    /// The sheet that a view lies over, as the live editor does: its parent for assistive apps, so that what they find under the pointer there is the sheet.
    public func accessibilitySheet(under view: NSView) -> Any? {
        sheetIndex(at: CGPoint(x: view.frame.midX, y: view.frame.midY)).flatMap(accessibilityElement)
    }

    private var shownElements: [SheetAccessibilityElement] {
        (0..<min(sheets.count, sheetFrames.count)).filter { sheetFrames[$0].width > 0 }.compactMap(accessibilityElement)
    }
    private func accessibilityElement(of index: Int) -> SheetAccessibilityElement? {
        guard sheetIDs.indices.contains(index) else { return nil }
        let id = sheetIDs[index]
        if let element = sheetElements[id] { return element }
        let element = SheetAccessibilityElement(self, sheet: id)
        sheetElements[id] = element
        return element
    }
    /// Where the sheet is now. nil for one that is gone, whose element says and does nothing any more, should somebody still have it.
    fileprivate func accessibilityPlace(of sheet: String) -> Int? { places[sheet].flatMap { sheets.indices.contains($0) ? $0 : nil } }

    /// Only once somebody has asked for the sheets: a resize lays them out many times.
    private func tellAccessibility(_ change: NSAccessibility.Notification) {
        guard !sheetElements.isEmpty, let container = NSAccessibility.unignoredAncestor(of: self) else { return }
        NSAccessibility.post(element: container, notification: change)
    }

    /// The sheet as its caption names it, or by its place where it has none yet.
    fileprivate func accessibilityTitle(of index: Int) -> String? {
        guard sheets.indices.contains(index) else { return nil }
        if captions.indices.contains(index), !captions[index].title.isEmpty { return captions[index].title }
        return index == coverIndex ? "Cover" : "Sheet \(index + 1) of \(sheets.count)"
    }
    /// What else stands above the sheet: what the Book check found, and how its pages are laid out.
    fileprivate func accessibilityDetail(of index: Int) -> String? {
        guard sheets.indices.contains(index), captions.indices.contains(index) else { return nil }
        let found: String? = switch captions[index].mark {
        case .error: "Has errors"
        case .warning: "Has warnings"
        case .info, nil: nil
        }
        let said = [found, captions[index].symbolName].compactMap { $0 }
        return said.isEmpty ? nil : said.joined(separator: ", ")
    }
    /// As a click on the sheet does, on the first page of one that has two, and brings it into view, for it may be anywhere in the book.
    fileprivate func accessibilityPress(_ index: Int) -> Bool {
        guard sheets.indices.contains(index), sheetFrames.indices.contains(index), sheetFrames[index].width > 0, let onSelect else { return false }
        window?.makeFirstResponder(self)
        if index != selection { onSelect(index, CGPoint(x: 0.25, y: 0.5)) }
        (enclosingScrollView as? CanvasScrollView)?.focusSheetForEditing(index, animated: true)
        return true
    }

    // MARK: - Drawing

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Synchronizes GPU-composited `CALayer`s for every visible or sliding sheet and its shadow, retains visible sheets
    /// plus two neighbours in `SheetImageCache`, and kicks off background decodes (visible sheets first).
    public func syncVisibleTiles() {
        ensureTilesHost()
        guard let hostLayer = tilesHost.layer, let shadowHostLayer = shadowsHost.layer else { return }
        let visible = visibleRect
        let count = min(sheets.count, sheetFrames.count)
        let cache = SheetImageCache.shared
        guard count > 0, !visible.isEmpty else {
            if !tileLayers.isEmpty || !shadowLayers.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for layer in tileLayers.values { layer.removeFromSuperlayer() }
                tileLayers.removeAll()
                for layer in shadowLayers.values { layer.removeFromSuperlayer() }
                shadowLayers.removeAll()
                for layer in detailLayers.values { layer.removeFromSuperlayer() }
                detailLayers.removeAll()
                CATransaction.commit()
            }
            cache.retain(itemIDs: prefetchedItemIDs, owner: ObjectIdentifier(self))
            return
        }

        let magnification = enclosingScrollView?.magnification ?? 1
        let pixelScale = (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) * magnification
        let shadowReach = SheetEdge.reach / max(1, magnification)
        let shadowVisible = visible.insetBy(dx: -shadowReach, dy: -shadowReach)
        let shown = (0..<count).filter { sheetFrames[$0].width > 0 && sheetFrames[$0].intersects(visible) }
        var keep = Set<Int>()
        if let first = shown.first, let last = shown.last {
            keep.formUnion(max(0, first - 2)...min(count - 1, last + 2))
        }
        var active = Set(shown)
        var shadowActive = Set((0..<count).filter { sheetFrames[$0].width > 0 && sheetFrames[$0].intersects(shadowVisible) })
        for index in reorderOffsets.keys where index < count && sheetFrames[index].width > 0 {
            let frame = displayFrame(index)
            if frame.intersects(visible) {
                keep.insert(index)
                active.insert(index)
            }
            if frame.intersects(shadowVisible) {
                shadowActive.insert(index)
            }
        }
        cache.retain(itemIDs: Set(keep.map { sheets[$0].id }).union(prefetchedItemIDs), owner: ObjectIdentifier(self))

        // Request visible sheets first so off-screen lookahead never delays what is on screen.
        let orderedDecode = shown + keep.subtracting(shown).sorted()
        for index in orderedDecode where sheetFrames[index].width > 0 {
            let bucket = SheetImageCache.bucket(forPixelWidth: sheetFrames[index].width * pixelScale)
            let key = SheetImageCache.Key(itemID: sheets[index].id, bucket: bucket)
            if cache.image(for: key) == nil {
                requestThumbnail(index: index, bucket: bucket)
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, layer) in tileLayers where !active.contains(index) {
            layer.removeFromSuperlayer()
            tileLayers.removeValue(forKey: index)
        }
        for (index, layer) in shadowLayers where !shadowActive.contains(index) {
            layer.removeFromSuperlayer()
            shadowLayers.removeValue(forKey: index)
        }
        for index in shadowActive {
            applyShadowLayer(at: index, hostLayer: shadowHostLayer, magnification: magnification)
        }
        for index in active {
            applyTileLayer(at: index, hostLayer: hostLayer, pixelScale: pixelScale, cache: cache)
        }
        placeDetails(hostLayer)
        CATransaction.commit()
    }

    /// The sheets in view whose previews are too coarse for the zoom, from the top.
    public var detailNeeds: [SheetDetailNeed] {
        let visible = visibleRect
        guard !visible.isEmpty, reorderOffsets.isEmpty else { return [] }
        return (0..<min(sheets.count, sheetFrames.count)).compactMap {
            SheetDetailNeed(index: $0, item: sheets[$0], frame: sheetFrames[$0], visible: visible, pixelScale: pixelScale)
        }
    }

    public func show(_ detail: SheetDetail) {
        details[detail.itemID] = detail
        syncVisibleTiles()
    }

    /// Lets go of the others: a detail has as many pixels as the window.
    public func keepDetails(of ids: Set<UUID>) {
        guard details.keys.contains(where: { !ids.contains($0) }) else { return }
        details = details.filter { ids.contains($0.key) }
        syncVisibleTiles()
    }

    private var pixelScale: CGFloat {
        (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) * (enclosingScrollView?.magnification ?? 1)
    }

    /// Lays the details over the previews of the sheets that have one.
    private func placeDetails(_ hostLayer: CALayer) {
        for (index, layer) in detailLayers where !sheets.indices.contains(index) || details[sheets[index].id] == nil || tileLayers[index]?.isHidden != false {
            layer.removeFromSuperlayer()
            detailLayers.removeValue(forKey: index)
        }
        guard !details.isEmpty else { return }
        for (index, tile) in tileLayers where !tile.isHidden && sheets.indices.contains(index) {
            guard let detail = details[sheets[index].id] else { continue }
            let layer = detailLayers[index] ?? CALayer()
            if layer.superlayer == nil {
                layer.actions = Self.noLayerActions
                layer.contentsGravity = .resize
                layer.isOpaque = true
                layer.minificationFilter = .trilinear
                hostLayer.addSublayer(layer)
                detailLayers[index] = layer
            }
            let sheet = tile.frame
            layer.frame = CGRect(x: sheet.minX + detail.part.minX * sheet.width, y: sheet.minY + detail.part.minY * sheet.height,
                                 width: detail.part.width * sheet.width, height: detail.part.height * sheet.height)
            layer.zPosition = tile.zPosition + 0.5
            if (layer.contents as AnyObject?) !== detail.image { layer.contents = detail.image }
        }
    }

    private func applyShadowLayer(at index: Int, hostLayer: CALayer, magnification: CGFloat) {
        guard sheetFrames.indices.contains(index), let shadowImage = SheetEdge.shadowImage else { return }
        let frame = displayFrame(index)
        guard frame.width > 0, let layout = SheetEdge.shadowLayout(around: frame, magnification: magnification) else {
            shadowLayers.removeValue(forKey: index)?.removeFromSuperlayer()
            return
        }
        let layer: CALayer
        if let existing = shadowLayers[index] {
            layer = existing
        } else {
            layer = CALayer()
            layer.actions = Self.noLayerActions
            layer.contents = shadowImage
            layer.contentsCenter = SheetEdge.shadowContentsCenter
            layer.contentsGravity = .resize
            layer.isOpaque = false
            hostLayer.addSublayer(layer)
            shadowLayers[index] = layer
        }
        if layer.contentsScale != layout.contentsScale { layer.contentsScale = layout.contentsScale }
        if layer.frame != layout.frame { layer.frame = layout.frame }
    }

    private func applyTileLayer(at index: Int, hostLayer: CALayer, pixelScale: CGFloat, cache: SheetImageCache) {
        guard sheets.indices.contains(index), sheetFrames.indices.contains(index) else { return }
        let frame = displayFrame(index)
        guard frame.width > 0 else {
            tileLayers.removeValue(forKey: index)?.removeFromSuperlayer()
            return
        }
        let sheet = sheets[index]
        let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
        let key = SheetImageCache.Key(itemID: sheet.id, bucket: bucket)
        let image = cache.image(for: key)
            ?? cache.nearestImage(for: sheet.id, bucket: bucket)
            ?? fallbackImage?(sheet.id)
        guard let image else {
            if let existing = tileLayers[index] {
                existing.isHidden = true
                existing.contents = nil
            }
            return
        }
        let layer: CALayer
        if let existing = tileLayers[index] {
            layer = existing
        } else {
            layer = CALayer()
            layer.actions = Self.noLayerActions
            layer.contentsGravity = .resize
            layer.isOpaque = true
            layer.minificationFilter = .trilinear
            layer.magnificationFilter = .linear
            hostLayer.addSublayer(layer)
            tileLayers[index] = layer
        }
        if layer.frame != frame { layer.frame = frame }
        let z: CGFloat = reorderOffsets[index].map { 1 + hypot($0.x, $0.y) / 1000 } ?? 0
        if layer.zPosition != z { layer.zPosition = z }
        if (layer.contents as AnyObject?) !== (image as AnyObject) {
            layer.contents = image
        }
        if layer.isHidden { layer.isHidden = false }
    }

    public override func draw(_ dirtyRect: NSRect) {
        let visible = visibleRect
        let dirty = dirtyRect.intersection(visible)
        guard !dirty.isEmpty else { return }
        let isScreen = NSGraphicsContext.current?.isDrawingToScreen == true
        let cache = SheetImageCache.shared
        let pixelScale = (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
            * (enclosingScrollView?.magnification ?? 1)
        let count = min(sheets.count, sheetFrames.count)

        syncVisibleTiles()

        // The edges first, so that no sheet's shadow falls on another sheet. On screen, GPU shadow layers in
        // `shadowsHost` composite the drop shadow; here we draw only the 1px hairline (or the full edge off screen).
        let magnification = enclosingScrollView?.magnification ?? 1
        if isScreen {
            for index in 0..<count where sheetFrames[index].width > 0 { SheetEdge.drawHairline(around: displayFrame(index), magnification: magnification, dirty: dirty, of: self) }
        } else {
            for index in 0..<count where sheetFrames[index].width > 0 { SheetEdge.draw(around: displayFrame(index), magnification: magnification, dirty: dirty, of: self) }
        }

        drawCaptions(dirtyRect)

        // Sliding sheets draw last, the farthest-travelling on top. Skip allocating/sorting when idle.
        func drawSheet(_ index: Int) {
            let sheet = sheets[index]
            let frame = displayFrame(index)
            let unit = outlineUnit, highlight = frame.insetBy(dx: -selectionOutset * unit, dy: -selectionOutset * unit)
            guard (index == selection ? highlight : frame).intersects(dirty) else { return }
            let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
            let key = SheetImageCache.Key(itemID: sheet.id, bucket: bucket)
            if let image = cache.image(for: key)
                ?? cache.nearestImage(for: sheet.id, bucket: bucket)
                ?? fallbackImage?(sheet.id) {
                placeholderIndices.remove(index)
                // On-screen thumbnails are composited directly by GPU `CALayer`s in `tilesHost`; off-screen snapshots
                // (`cacheDisplay(in:to:)`) still draw into the bitmap context.
                if !isScreen { drawThumbnail(image, in: frame) }
            } else {
                if isScreen {
                    placeholderDraws += 1
                    placeholderIndices.insert(index)
                }
                NSColor.quaternaryLabelColor.setFill()
                NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
            }
            // The outline of one of its pages lies over it.
            if index == selection, frame.width > 0, pageOutline?.isSplit != true || pageOutlineView?.isHidden != false {
                let path = NSBezierPath(roundedRect: highlight, xRadius: 8 * unit, yRadius: 8 * unit)
                path.lineWidth = 3 * unit
                NSColor.controlAccentColor.withAlphaComponent(isEditingBox ? PageOutlineView.behind : 1).setStroke()
                path.stroke()
            }
        }
        if reorderOffsets.isEmpty {
            for index in 0..<count { drawSheet(index) }
        } else {
            let order = (0..<count).sorted { a, b in
                let da = reorderOffsets[a].map { hypot($0.x, $0.y) } ?? -1
                let db = reorderOffsets[b].map { hypot($0.x, $0.y) } ?? -1
                return da == db ? a < b : da < db
            }
            for index in order { drawSheet(index) }
        }
    }

    @discardableResult
    private func requestThumbnail(index: Int, bucket: Int) -> CGImage? {
        guard sheets.indices.contains(index), sheetFrames.indices.contains(index) else { return nil }
        let item = sheets[index]
        return SheetImageCache.shared.request(item: item, bucket: bucket) { [weak self] in
            guard let self, self.sheets.indices.contains(index), self.sheetFrames.indices.contains(index),
                  self.sheets[index].id == item.id else { return }
            self.ensureTilesHost()
            if let hostLayer = self.tilesHost.layer,
               self.displayFrame(index).intersects(self.visibleRect) {
                let pixelScale = (self.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
                    * (self.enclosingScrollView?.magnification ?? 1)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.applyTileLayer(at: index, hostLayer: hostLayer, pixelScale: pixelScale, cache: SheetImageCache.shared)
                CATransaction.commit()
            }
            // Only repaint the backing store if a placeholder rect was painted for this sheet.
            if self.placeholderIndices.remove(index) != nil {
                self.setNeedsDisplay(self.displayFrame(index).insetBy(dx: -self.selectionOutset, dy: -self.selectionOutset))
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

/// A sheet as assistive apps have it: a button that selects the sheet and opens it for editing.
///
/// Unchecked, since its class in AppKit says nothing of the main thread, though AppKit asks an element there only. Every use of `canvas` checks that.
@MainActor
final class SheetAccessibilityElement: NSAccessibilityElement, @unchecked Sendable {
    private weak var canvas: SheetDocumentView?
    /// The ID of its spread, or the cover's.
    let sheet: String

    init(_ canvas: SheetDocumentView, sheet: String) {
        (self.canvas, self.sheet) = (canvas, sheet)
        super.init()
    }

    /// Of the canvas, for the methods below, which are not declared to be the main actor's.
    private nonisolated func read<Value: Sendable>(_ value: @MainActor (SheetDocumentView) -> Value?) -> Value? {
        // The compiler does not take the class's word for it.
        nonisolated(unsafe) let element = self
        return MainActor.assumeIsolated { element.canvas.flatMap(value) }
    }
    /// Of the sheet, where it is now.
    private nonisolated func readSheet<Value: Sendable>(_ value: @MainActor (SheetDocumentView, Int) -> Value?) -> Value? {
        read { [sheet] canvas in canvas.accessibilityPlace(of: sheet).flatMap { value(canvas, $0) } }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityParent() -> Any? { read { $0 }.flatMap { NSAccessibility.unignoredAncestor(of: $0) } }
    override func accessibilityWindow() -> Any? { read { $0.window } as NSWindow? }
    override func accessibilityTopLevelUIElement() -> Any? { read { $0.window } as NSWindow? }
    override func accessibilityIdentifier() -> String { "canvas.sheet." + sheet }
    override func accessibilityIndex() -> Int { readSheet { $1 } ?? NSNotFound }
    override func accessibilityLabel() -> String? { readSheet { $0.accessibilityTitle(of: $1) } }
    override func accessibilityValue() -> Any? { readSheet { $0.accessibilityDetail(of: $1) } as String? }
    override func isAccessibilitySelected() -> Bool { readSheet { $0.selection == $1 } ?? false }
    override func isAccessibilityEnabled() -> Bool { readSheet { canvas, _ in canvas.onSelect != nil } ?? false }
    override func accessibilityFrame() -> NSRect {
        readSheet { canvas, index in
            guard canvas.window != nil, canvas.sheetFrames.indices.contains(index) else { return nil }
            return NSAccessibility.screenRect(fromView: canvas, rect: canvas.sheetFrames[index])
        } ?? .zero
    }
    override func accessibilityPerformPress() -> Bool { readSheet { $0.accessibilityPress($1) } ?? false }
}

/// Weak-forwarding target for `CADisplayLink` so the display link never strongly retains its owning view.
@MainActor
final class DisplayLinkTarget: NSObject {
    private let handler: (CADisplayLink) -> Void
    init(_ handler: @escaping (CADisplayLink) -> Void) { self.handler = handler }
    @objc func tick(_ link: CADisplayLink) { handler(link) }
}

/// What drives a motion of the canvas. It ends with the view it belongs to.
private final class MotionFrames {
    var link: CADisplayLink?
    /// Ends a motion whose display link stands still, as it does once the window is hidden or minimised, or the Mac locked.
    var deadline: Timer?

    func stop() {
        link?.invalidate()
        deadline?.invalidate()
        (link, deadline) = (nil, nil)
    }
    deinit { stop() }
}

/// Layer-backed pass-through host for visible sheet `CALayer` thumbnails, kept below the live editor and overlays.
private final class SheetTilesHostView: NSView {
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
