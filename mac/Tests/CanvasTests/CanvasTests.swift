import AppKit
import XCTest
import ImageFlowBookCore
import ImageFlowUI
@testable import ImageFlowMacViews

/// The same tests with scrollbars that are always shown, as on a Mac with a mouse and on the hosted Macs that run
/// the checks. Those take their width from the viewport, which overlay scrollbars never do.
@MainActor
final class CanvasWithShownScrollbarsTests: CanvasTests {
    override var scrollerStyle: NSScroller.Style { .legacy }
}

@MainActor
class CanvasTests: XCTestCase {
    var scrollerStyle: NSScroller.Style { .overlay }

    private func makeCanvas(_ rect: NSRect, sheets count: Int) -> (NSWindow, CanvasScrollView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1)
        let view = CanvasScrollView(frame: rect)
        view.scrollerStyle = scrollerStyle
        window.contentView = view
        view.document.sheets = (0..<count).map { _ in SheetItem(url: URL(fileURLWithPath: "/missing.png")) }
        view.updateDocumentLayout(preservingViewport: false)
        return (window, view)
    }

    /// What the canvas draws goes with its viewport: a change is heard before whoever made it goes on. A post from another thread is heard on the main one.
    func testAChangeOfTheViewportIsHeardAtOnceAndOnTheMainThread() async {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 700, height: 900), sheets: 6)
        var heard = 0
        view.onViewportChange = { heard += 1 }
        view.contentView.scroll(to: CGPoint(x: 0, y: 100))
        XCTAssertGreaterThan(heard, 0)
        let before = heard, clip = view.contentView
        NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip)
        XCTAssertGreaterThan(heard, before)
        let once = heard
        await Task.detached { NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clip) }.value
        // Scrollbars that are always shown may have the viewport laid out again meanwhile.
        XCTAssertGreaterThan(heard, once)
    }

    func testEditingAVisibleSheetDoesNotMoveTheCanvas() {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 700, height: 900), sheets: 6)
        let frame = view.document.sheetFrames[2]
        view.contentView.scroll(to: CGPoint(x: 0, y: frame.minY - 40))
        XCTAssertTrue(view.sheetFitsInViewport(2))
        let origin = view.contentView.bounds.origin
        view.focusSheetForEditing(2)
        XCTAssertEqual(view.contentView.bounds.origin, origin)
        XCTAssertEqual(view.magnification, 1)
    }

    /// The caption keeps its size and its distance to the sheet on screen while the zoom moves, and is left out once it is too small to read.
    func testACaptionStandsStillAboveItsSheetWhileTheZoomMoves() throws {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 700, height: 900), sheets: 4)
        view.document.captions = (1...4).map { SheetCaption(title: "Pages \($0)–\($0 + 1) · Large photo") }
        let steps = (0...60).map { pow(4, CGFloat($0) / 60) }
        let places = try steps.map { zoom in
            view.setMagnification(zoom, centeredAt: CGPoint(x: 300, y: 700))
            return try XCTUnwrap(ink(view.document, above: 2), "at \(zoom)")
        }
        for (zoom, place) in zip(steps, places) {
            XCTAssertEqual(place.lowerBound, places[0].lowerBound, accuracy: 1, "at \(zoom)")
            XCTAssertEqual(place.upperBound, places[0].upperBound, accuracy: 1, "at \(zoom)")
        }
        // Zoomed out, it stays in the lower half of the room below the sheet above.
        for zoom in stride(from: 0.96, to: 0.72, by: -0.04) {
            view.setMagnification(zoom, centeredAt: CGPoint(x: 300, y: 700))
            let place = try XCTUnwrap(ink(view.document, above: 2), "at \(zoom)")
            XCTAssertLessThanOrEqual((place.lowerBound + place.upperBound) / 2, SheetLayout.spacing * zoom / 2 + 0.5, "at \(zoom)")
        }
        view.setMagnification(0.65, centeredAt: CGPoint(x: 300, y: 700))
        XCTAssertNil(ink(view.document, above: 2))
    }

    /// The outline under the pointer becomes the selection's with a click: it is as far from the sheet, at every zoom.
    func testTheHoverOutlineLiesWhereTheSelectionsIs() throws {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 700, height: 900), sheets: 4), document = view.document
        document.selection = 0
        document.pageOutline = PageOutline(side: .left, isSplit: true)
        document.showPageOutline()
        for zoom in [0.5, 1, 2, 4] {
            view.setMagnification(zoom, centeredAt: CGPoint(x: 300, y: 700))
            document.hover(at: CGPoint(x: document.sheetFrames[1].midX, y: document.sheetFrames[1].midY))
            document.placeGuides()
            let hover = try XCTUnwrap(document.hoverView), selected = try XCTUnwrap(document.pageOutlineView)
            XCTAssertEqual(hover.unit, 1 / max(1, zoom), accuracy: 0.001)
            XCTAssertEqual(try line(hover), try line(selected), accuracy: 0.6 / max(1, zoom), "at \(zoom)")
        }
    }

    /// Where the middle of the outline's left side is, in the view's points from its left edge.
    private func line(_ view: NSView) throws -> CGFloat {
        let scale: CGFloat = 16, width = 160, context = try XCTUnwrap(CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: -100)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        view.draw(view.bounds)
        let data = try XCTUnwrap(context.data?.assumingMemoryBound(to: UInt8.self))
        let inked = (0..<width).filter { data[$0 * 4 + 3] > 40 }
        return try CGFloat(XCTUnwrap(inked.first) + XCTUnwrap(inked.last) + 1) / 2 / scale
    }

    /// How far above a sheet its caption's lowest and highest pixels are, in points on screen.
    private func ink(_ document: SheetDocumentView, above index: Int) -> ClosedRange<CGFloat>? {
        let zoom = document.enclosingScrollView?.magnification ?? 1, sheet = document.sheetFrames[index], scale = 2 * zoom
        let width = 400, height = Int((SheetLayout.spacing * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Flipped as the canvas is, with the sheet's upper edge at the picture's lower one.
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -sheet.minX, y: -sheet.minY)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        document.drawCaptions(document.bounds)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let rows = (0..<height).filter { row in (0..<width).contains { data[row * context.bytesPerRow + $0 * 4 + 3] > 40 } }
        guard let first = rows.first, let last = rows.last else { return nil }
        return CGFloat(height - 1 - last) / 2...CGFloat(height - first) / 2
    }

    /// The canvas reaches under the toolbar: a sheet of which no more than a strip can be seen comes into view.
    func testASheetUnderTheToolbarScrollsClearOfIt() {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 700, height: 900), sheets: 6)
        view.additionalSafeAreaInsets.top = 60
        view.contentView.contentInsets.top = 60
        let frame = view.document.sheetFrames[2]
        let mostlyShown = CGPoint(x: 0, y: frame.minY - 60 + frame.height / 3)
        view.contentView.scroll(to: mostlyShown)
        view.focusSheetForEditing(2)
        XCTAssertEqual(view.contentView.bounds.origin.y, mostlyShown.y, accuracy: 0.5, "a sheet mostly in view stays put")
        view.contentView.scroll(to: CGPoint(x: 0, y: frame.maxY - 70))
        view.focusSheetForEditing(2)
        XCTAssertEqual(view.uncoveredRect.minY, frame.minY, accuracy: 0.5)
        XCTAssertEqual(view.magnification, 1)
    }

    /// The live editor waits for the end of a scroll, and nobody draws a window that is hidden or minimised.
    func testAScrollInAWindowThatIsOutEndsAtOnce() {
        let (window, view) = makeCanvas(NSRect(x: 0, y: 0, width: 700, height: 500), sheets: 6)
        XCTAssertFalse(window.isVisible)
        var ended = false
        view.focusSheetForEditing(4, animated: true)
        view.document.whenScrollEnds { ended = true }
        XCTAssertTrue(ended)
        XCTAssertFalse(view.document.isAnimatingScroll)
        XCTAssertTrue(view.uncoveredRect.intersects(view.document.sheetFrames[4]))
    }

    /// The window goes, or the Mac is locked, once the scroll or the reorder has begun: the display link never fires.
    func testAMotionWhoseDisplayLinkStandsStillEnds() {
        for mode in [RunLoop.Mode.default, .eventTracking] {
            let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 700, height: 500), sheets: 6)
            let document = view.document
            // Nothing here depends on the Mac's display, on its settings or on whether it is locked.
            document.isSeen = { _ in true }
            document.reducesMotion = { false }
            var links = 0
            document.startDisplayLink = { _ in links += 1; return nil }

            var ended = false
            view.focusSheetForEditing(4, animated: true)
            XCTAssertTrue(document.isAnimatingScroll)
            document.whenScrollEnds { ended = true }
            XCTAssertFalse(ended)
            spin(mode) { ended }
            XCTAssertTrue(ended, "the scroll ends, \(mode.rawValue)")
            XCTAssertFalse(document.isAnimatingScroll)
            XCTAssertTrue(view.uncoveredRect.intersects(document.sheetFrames[4]))
            XCTAssertEqual(links, 1)

            let before = document.sheets.map(\.id)
            document.sheets.swapAt(0, 1)
            document.animateReorder(from: before)
            XCTAssertTrue(document.isAnimatingReorder)
            spin(mode) { !document.isAnimatingReorder }
            XCTAssertFalse(document.isAnimatingReorder, "the reorder ends, \(mode.rawValue)")
            XCTAssertEqual(links, 2)
        }
    }

    /// Runs the main run loop in one of its common modes, for 5 s at the most.
    private func spin(_ mode: RunLoop.Mode, until isDone: () -> Bool) {
        let limit = Date() + 5
        while !isDone(), Date() < limit { RunLoop.main.run(mode: mode, before: Date() + 0.02) }
    }

    func testReduceMotionScrollsAndReordersAtOnce() {
        let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 700, height: 500), sheets: 6)
        let document = view.document
        document.isSeen = { _ in true }
        document.reducesMotion = { true }
        view.focusSheetForEditing(4, animated: true)
        XCTAssertFalse(document.isAnimatingScroll)
        XCTAssertTrue(view.uncoveredRect.intersects(document.sheetFrames[4]))
        let before = document.sheets.map(\.id)
        document.sheets.swapAt(0, 1)
        document.animateReorder(from: before)
        XCTAssertFalse(document.isAnimatingReorder)
    }

    func testClickOnAVisibleSheetNeverScrolls() {
        let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 800, height: 500), sheets: 6)
        view.contentView.scroll(to: CGPoint(x: 0, y: view.document.sheetFrames[1].minY - 300))
        let partlyVisible = view.document.sheetFrames[1]
        XCTAssertFalse(view.documentVisibleRect.contains(partlyVisible))
        XCTAssertTrue(view.documentVisibleRect.intersects(partlyVisible))
        XCTAssertFalse(view.document.ensureRectVisible(partlyVisible))
        XCTAssertTrue(view.document.ensureRectVisible(view.document.sheetFrames[5]))
    }
}

@MainActor
final class SheetImageCacheTests: XCTestCase {
    private func image() -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    func testEvictsLeastRecentlyUsedButNeverPinned() {
        let cache = SheetImageCache(maxEntries: 2)
        let ids = (0..<4).map { _ in UUID() }
        cache.addPins([ids[0]])
        for id in ids { cache.store(image(), for: .init(itemID: id, bucket: 256)) }
        XCTAssertNotNil(cache.image(for: .init(itemID: ids[0], bucket: 256)), "pinned")
        XCTAssertNil(cache.image(for: .init(itemID: ids[1], bucket: 256)), "oldest unpinned")
        XCTAssertNotNil(cache.image(for: .init(itemID: ids[3], bucket: 256)))
        cache.retain(itemIDs: [ids[3]])
        XCTAssertNotNil(cache.image(for: .init(itemID: ids[0], bucket: 256)), "retain keeps pinned")
        XCTAssertNil(cache.image(for: .init(itemID: ids[2], bucket: 256)))
    }
}

/// The asset strip's state: the filters that narrow it, and the
/// strip view that applies it.
@MainActor
final class AssetStripTests: XCTestCase {
    private func photo(_ id: String, usage: String = "Page 1", unused: Bool = false,
                       rating: Int? = nil, flag: PhotoFlag? = nil, color: AssetColorLabel? = nil,
                       captured: String? = nil, marks: Set<AssetViewOptions.Mark> = Set(AssetViewOptions.Mark.allCases), provider: SourceProvider = .linked) -> AssetItem {
        AssetItem(.photo(.init(aspectRatio: 1.5, rating: rating, flag: flag, color: color, marks: marks, captured: captured)), source: id, name: id, fileName: "\(id).jpg", provider: provider, usage: usage, isUnused: unused, path: "/tmp/\(id).jpg")
    }

    private func text(_ id: String, usage: String = "Page 2", unused: Bool = false) -> AssetItem {
        AssetItem(.text(.init(excerpt: "…", words: 12)), source: id, name: id, fileName: "\(id).md", provider: .package, usage: usage, isUnused: unused, path: "/tmp/\(id).md")
    }

    private func makeStrip() -> (window: NSWindow, strip: AssetStripView) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                               styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(NSWindow.Level.normal.rawValue - 1)
        let strip = AssetStripView(frame: NSRect(x: 0, y: 0, width: 900, height: AssetStripView.stripHeight))
        window.contentView = strip
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, strip)
    }

    func testFilters() {
        let lightroom: Set<AssetViewOptions.Mark> = [.stars, .flag, .color]
        let flagged = photo("flagged", flag: .pick, marks: lightroom), starred = photo("starred", rating: 5, color: .red, marks: lightroom), rejected = photo("rejected", rating: 2, flag: .reject, marks: lightroom)
        let plain = photo("plain", marks: [], provider: .package)
        let state = AssetState(photos: [photo("spare", usage: "Not placed", unused: true), flagged, starred, rejected, plain],
                               texts: [text("placed"), text("spare", usage: "Not placed", unused: true)])
        let ids = { (filter: AssetFilter) in state.photos.filter(filter.matches).map(\.source) }
        XCTAssertEqual(ids(.all).count, 5)
        XCTAssertFalse(AssetFilter.all.isActive)
        XCTAssertTrue(AssetFilter.unused.isActive)
        XCTAssertEqual(ids(.unused), ["spare"])
        XCTAssertEqual(ids(.placed), ["flagged", "starred", "rejected", "plain"])
        // A mark filter asks only photos whose provider declares the mark: the plain package photo stays shown,
        // as photoFilterPredicate keeps other sources' photos.
        XCTAssertEqual(ids(AssetFilter(flag: .picked)), ["flagged", "plain"])
        XCTAssertEqual(ids(AssetFilter(flag: .notRejected)), ["spare", "flagged", "starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(flag: .rejected)), ["rejected", "plain"])
        XCTAssertEqual(ids(AssetFilter(minRating: 2)), ["starred", "rejected", "plain"])
        XCTAssertEqual(ids(AssetFilter(minRating: 3)), ["starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(colors: [.red, .blue])), ["starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(placement: .placed, sources: [.package])), ["plain"])
        XCTAssertEqual(AssetFilter(placement: .unused, minRating: 3).summary(for: .photo), "Unused · ★★★+")
        XCTAssertEqual(state.texts.filter(AssetFilter.unused.matches).map(\.source), ["spare"])
        // Marks are photo properties; a text matches whatever mark filter is set.
        XCTAssertEqual(state.texts.filter(AssetFilter(minRating: 5).matches).count, 2)
        XCTAssertEqual(AssetFilter.orderedSources([.photos, .package, .lightroom]), [.package, .lightroom, .photos])
    }

    func testSearchSortAndGrouping() {
        func dated(_ id: String, title: String, captured: String?, importIndex: Int) -> AssetItem {
            AssetItem(.photo(.init(captured: captured)), source: id, name: title, fileName: "\(id).jpg", provider: .package, usage: "Page 1", isUnused: false, importIndex: importIndex)
        }
        let photos = [dated("c", title: "Ölberg 10", captured: "2025-08-02T09:00:00", importIndex: 0),
                      dated("a", title: "Beach 2", captured: nil, importIndex: 1),
                      dated("b", title: "beach 10", captured: "2025-08-01T18:30:00", importIndex: 2),
                      dated("d", title: "Harbour", captured: "2025-08-02T07:15:00", importIndex: 3)]
        let hidden = AssetItem(.text(.init(excerpt: "The ferry docked late", words: 4)), source: "t2", name: "Arrival", fileName: "b-arrival.md", provider: .package, importIndex: 0)
        let first = AssetItem(.text(.init(excerpt: "Hiking up", words: 2)), source: "t1", name: "Day two", fileName: "a-day.md", provider: .package, importIndex: 1)
        let state = AssetState(photos: photos, texts: [first, hidden])
        let view = AssetViewOptions.standard
        let list = { (search: String, view: AssetViewOptions) in
            AssetListing.photos(state, filter: .all, search: search, view: view).map(\.source)
        }

        // Capture time first, undated last; name in Finder order, numbers by value; import order as given.
        XCTAssertEqual(list("", view), ["b", "d", "c", "a"])
        var byName = view
        byName.photoSort = .name
        XCTAssertEqual(list("", byName), ["a", "b", "d", "c"])
        var byImport = view
        byImport.photoSort = .importOrder
        XCTAssertEqual(list("", byImport), ["c", "a", "b", "d"])

        // Search: every word, any field, case and diacritics ignored.
        XCTAssertEqual(list("beach", view), ["b", "a"])
        XCTAssertEqual(list("olberg", view), ["c"])
        XCTAssertEqual(list("beach 10", view), ["b"])
        XCTAssertEqual(list("c.jpg", view), ["c"])
        XCTAssertEqual(list("nothing", view), [])
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "ferry", view: view).map(\.source), ["t2"])

        var texts = view
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "", view: texts).map(\.source), ["t2", "t1"])
        texts.textSort = .name
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "", view: texts).map(\.source), ["t1", "t2"])

        let groups = AssetListing.groupedByDay(AssetListing.photos(state, filter: .all, search: "", view: view))
        XCTAssertEqual(groups.map(\.day), ["2025-08-01", "2025-08-02", nil])
        XCTAssertEqual(groups.map { $0.photos.map(\.source) }, [["b"], ["d", "c"], ["a"]])
        XCTAssertEqual(groups.last?.label, "No date")
        XCTAssertNotNil(AssetListing.captureLabel("2025-08-02T09:00:00"))
        XCTAssertNil(AssetListing.captureLabel(nil))
    }

    func testTimeGapGroupingSplitsWhereTheGapIsLonger() {
        func shot(_ id: String, _ captured: String?) -> AssetItem {
            photo(id, captured: captured)
        }
        let photos = [shot("a", "2025-08-01T10:00:00"), shot("b", "2025-08-01T10:20:00"), shot("c", "2025-08-01T12:30:00"),
                      shot("d", "2025-08-01T20:00:00"), shot("e", nil)]
        let groupIDs = { (minutes: Int) in AssetListing.groupedByGap(photos, minutes: minutes).map { $0.photos.map(\.source) } }
        XCTAssertEqual(groupIDs(30), [["a", "b"], ["c"], ["d"], ["e"]], "a 30 minute gap")
        XCTAssertEqual(groupIDs(120), [["a", "b"], ["c"], ["d"], ["e"]], "2 h 10 min is more than 2 h")
        XCTAssertEqual(groupIDs(360), [["a", "b", "c"], ["d"], ["e"]], "6 hours")
        XCTAssertEqual(groupIDs(1440), [["a", "b", "c", "d"], ["e"]])
        let labels = AssetListing.groupedByGap(photos, minutes: 360).map(\.label)
        XCTAssertTrue(labels[0].contains("10:00"), "a gap group is named by its day and start time: \(labels)")
        XCTAssertEqual(labels.last, "No date")

        // Filtering keeps the hidden photos' place in their group and reports "n of total".
        let all = photos
        let groups = AssetListing.groups(all: all, shown: [all[0], all[2]], view: { var v = AssetViewOptions(); v.grouping = .gap; v.gapMinutes = 360; return v }())
        XCTAssertEqual(groups.map { $0.photos.map(\.source) }, [["a", "c"]])
        XCTAssertEqual(groups[0].total, 3)

        let (_, strip) = makeStrip()
        strip.model.apply(AssetState(photos: photos, texts: [], book: "gap-\(UUID().uuidString)"))
        var options = strip.model.viewOptions
        options.grouping = .gap
        options.gapMinutes = 30
        strip.model.setViewOptions(options)
        XCTAssertEqual(strip.model.sections.compactMap(\.label).count, 4)
        let viewTitles = strip.viewMenuItems().map(\.title)
        for title in ["30 Minutes", "2 Hours", "6 Hours", "Custom…"] {
            XCTAssertTrue(viewTitles.contains(title), title)
        }
        XCTAssertFalse(viewTitles.contains("Show Source Indicators"), "only once photos come from several sources")
    }

    func testTheCardsSayWhereTheirPartsAre() throws {
        let (_, strip) = makeStrip()
        let plain = text("plain")
        strip.model.apply(AssetState(photos: [], texts: [plain, AssetItem(.text(.init(excerpt: "We left early", words: 3)), source: "named", name: "A headline", fileName: "named.md", provider: .package)]))
        strip.model.setTab(.text)
        let cards = strip.cardParts
        XCTAssertEqual(cards["plain"]?.map(\.name), ["edit", "excerpt", "file", "line", "title"])
        XCTAssertEqual(cards["named"]?.first { $0.name == "line" }?.text, "3 words · Not placed")
        let card = NSRect(origin: .zero, size: try XCTUnwrap(strip.tileFrames.first).size)
        for part in try XCTUnwrap(cards["named"]) { XCTAssertTrue(card.contains(part.frame), part.name) }
    }

    func testStripAppliesStateTabsAndFilters() {
        let (_, strip) = makeStrip()
        XCTAssertEqual([nil, .nan, 20, 200.4, 4000].map(AssetStripView.bounded), [170, 170, 126, 200, 600])
        strip.model.apply(AssetState(photos: (0..<9).map { photo("p\($0)") },
                               texts: (0..<3).map { text("t\($0)") }))
        XCTAssertEqual(strip.model.visibleCount, 9)
        XCTAssertNil(strip.selectedID)

        strip.model.setTab(.text)
        XCTAssertEqual(strip.model.visibleCount, 3)
        strip.model.setFilter(.unused)
        XCTAssertEqual(strip.model.visibleCount, 0, "every starter text is placed")
        strip.model.setFilter(.all)
        XCTAssertEqual(strip.model.visibleCount, 3)
        strip.model.setTab(.photo)
        XCTAssertEqual(strip.model.visibleCount, 9)

        // A fresh snapshot reconfigures the strip in place or reloads it — either way the counts follow, and
        // the tab and filter the user chose survive the refresh.
        strip.model.apply(AssetState(photos: (0..<4).map { photo("q\($0)") }, texts: [text("t0")]))
        XCTAssertEqual(strip.model.visibleCount, 4)
        strip.model.apply(AssetState(photos: (0..<4).map { photo("q\($0)", usage: "Not placed", unused: true) },
                               texts: [text("t0")]))
        XCTAssertEqual(strip.model.visibleCount, 4, "the photo list reloads with the new usage")
        strip.model.setFilter(.unused)
        XCTAssertEqual(strip.model.visibleCount, 4, "the refreshed photos are all unused now")
    }
}

/// The layout previews the picker paints: decoded off the main thread and kept per spread, least recently
/// used first.
@MainActor
final class LayoutPreviewCacheTests: XCTestCase {
    private func png() -> Data {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    }
}

/// The parameter inspector (#536): `when` conditions across the two scopes, and the form that applies values in place.
@MainActor
final class ParameterInspectorTests: XCTestCase {
    private func field(_ key: ExactString, _ kind: Parameter.Kind = .string(maxLength: nil, isMarkdown: false), ofBook: Bool = false, value: Value, when: [ExactString: Value]? = nil) -> InspectorModel.Item {
        let target = ofBook ? ParameterAddress(sheet: nil, key: key) : ParameterAddress(sheet: "coast", page: nil, key: key)
        return .field(.init(target: target, parameter: Parameter(kind, label: key.text), label: key.text, value: value,
                     when: when.map { when in var condition = ControlCondition(); for (key, value) in when { condition[key.text] = [value] }; return condition }))
    }
    private let number = Parameter.Kind.number(min: nil, max: nil, isInteger: false)
    private let columns = InspectorModel.Family.Axis(label: "Columns", tag: "columns", current: "2", options: [
        .init(value: "1", label: "1", layout: "columns-1"), .init(value: "2", label: "2", layout: "columns-2")])

    private func form(axes: [InspectorModel.Family.Axis] = [], _ sheet: [InspectorModel.Item], values: [ExactString: Value] = [:], book: [InspectorModel.Item] = [], bookValues: [ExactString: Value] = [:]) -> InspectorForm {
        var form = InspectorForm()
        (form.spreadId, form.title, form.axes) = ("coast", "Spread settings", axes)
        func record(_ values: [ExactString: Value]) -> Record { var record = Record(); for (key, value) in values { record.set(key, value) }; return record }
        (form.sheet, form.book) = (.init(items: sheet, values: record(values)), .init(items: book, values: record(bookValues)))
        return form
    }

    func testApplyShowsFamilyAxesAndVisibleFieldsInOrder() {
        let view = ParameterInspector()
        XCTAssertEqual(view.state.axes.count, 0)
        XCTAssertEqual(view.visibleFieldKeys, [])
        view.apply(form(axes: [columns], [field("heading", value: .text("Hello")), field("gap", number, value: .number(4))], values: ["heading": .text("Hello")], book: [field("style", .options(["plain"]), ofBook: true, value: .text("plain"))]))
        XCTAssertEqual(view.state.axes.count, 1)
        XCTAssertEqual(view.visibleFieldKeys, ["heading", "gap"], "only this spread's settings show; the document field stays in the sidebar")
        XCTAssertEqual(view.state.spreadId, "coast")
    }

    func testWhenTogglesFieldsInPlaceWithoutRebuildingTheControls() {
        let view = ParameterInspector()
        let items = [field("mode", .options(["plain", "grid"]), value: .text("plain")), field("columns", number, value: .number(2), when: ["mode": .text("grid")])]
        view.apply(form(items, values: ["mode": .text("plain")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode"])
        let controls = view.settings

        // Same schema, new value: the field appears, and the very same controls are still on screen.
        view.apply(form(items, values: ["mode": .text("grid")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode", "columns"])
        XCTAssertTrue(view.settings === controls, "a value refresh keeps the controls")

        view.apply(form(items, values: ["mode": .text("plain")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode"])
    }

    func testConditionsOfTheSheetReadItsOwnValues() {
        let view = ParameterInspector()
        // The same key `bleed` is false for the spread and true for the book.
        view.apply(form([field("trim", number, value: .number(1), when: ["bleed": .bool(true)]), field("margin", number, value: .number(1), when: ["bleed": .bool(false)])], values: ["bleed": .bool(false)],
                        book: [field("printTrim", number, ofBook: true, value: .number(3), when: ["bleed": .bool(true)])], bookValues: ["bleed": .bool(true)]))
        XCTAssertEqual(view.visibleFieldKeys, ["margin"], "document-scope fields are left out of the inspector")
        XCTAssertEqual(view.state.book.values["bleed"], .bool(true), "the state still carries the book's values for the sidebar's Book settings")
    }

    func testASettingIsAppliedToBothPagesWithWhatWasTyped() throws {
        let view = ParameterInspector(), left = ParameterAddress(sheet: "coast", page: .left, key: "heading"), right = ParameterAddress(sheet: "coast", page: .right, key: "heading")
        func item(facing: Value?) -> InspectorModel.Item {
            .field(.init(target: left, parameter: Parameter(.string(maxLength: nil, isMarkdown: false), label: "Heading"), label: "Heading", value: .text("Hello"), facing: facing.map { .init(target: right, value: $0) }))
        }
        var applied: [(ParameterAddress, Value, Bool)] = []
        view.onApplyToBothPages = { applied.append(($1, $2, $3)) }
        view.apply(form([item(facing: .text("Hello"))]))
        let heading = try XCTUnwrap(view.settings.state(forKey: "heading"))
        XCTAssertFalse(heading.differsFromFacing)
        view.applyToBothPages(heading)
        XCTAssertEqual(applied.count, 0, "they are the same")
        view.apply(form([item(facing: .text("Other"))]))
        XCTAssertTrue(heading.differsFromFacing)
        XCTAssertTrue(view.settings.state(forKey: "heading") === heading, "the controls stay when the other page changes")
        view.applyToBothPages(heading)
        heading.text = "Typed"
        view.applyToBothPages(heading)
        XCTAssertEqual(applied.map(\.0), [right, right])
        XCTAssertEqual(applied.map(\.1), [.text("Hello"), .text("Typed")])
        XCTAssertEqual(applied.map(\.2), [false, true])
        view.apply(form([item(facing: nil)]))
        XCTAssertFalse(heading.differsFromFacing)
        view.applyToBothPages(heading)
        XCTAssertEqual(applied.count, 2)
    }

    func testAnEntryThatIsNotAllowedIsAppliedToNeitherPageAndStays() throws {
        let view = ParameterInspector()
        func item(_ key: ExactString, _ kind: Parameter.Kind, _ value: Value, facing: Value) -> InspectorModel.Item {
            .field(.init(target: ParameterAddress(sheet: "coast", page: .left, key: key), parameter: Parameter(kind, label: key.text), label: key.text, value: value,
                         facing: .init(target: ParameterAddress(sheet: "coast", page: .right, key: key), value: facing)))
        }
        var applied: [Value] = []
        view.onApplyToBothPages = { _, _, value, _ in applied.append(value) }
        view.apply(form([item("heading", .string(maxLength: 5, isMarkdown: false), .text("Hello"), facing: .text("Other")), item("columns", number, .number(2), facing: .number(3))]))
        let heading = try XCTUnwrap(view.settings.state(forKey: "heading")), columns = try XCTUnwrap(view.settings.state(forKey: "columns"))
        // While it is typed, and once the field has refused it.
        heading.text = "Too long"
        for _ in 0..<2 {
            view.applyToBothPages(heading)
            XCTAssertEqual(applied, [])
            XCTAssertEqual(heading.text, "Too long")
            XCTAssertTrue(heading.hasProblem)
            heading.submit()
        }
        heading.text = "Short"
        view.applyToBothPages(heading)
        XCTAssertEqual(applied, [.text("Short")])
        columns.text = "many"
        view.applyToBothPages(columns)
        XCTAssertEqual([applied.count, columns.hasProblem ? 1 : 0], [1, 1])
        XCTAssertEqual(columns.text, "many")
        // Left like that, the field shows the number of the book again.
        columns.submit()
        XCTAssertEqual(columns.text, "2")
        XCTAssertFalse(columns.hasProblem)
    }

    func testCommittingAControlReportsKeyValueAndScope() throws {
        let view = ParameterInspector()
        var reported: [(String, Value, String)] = []
        view.onChangeParameter = { target, value, _ in reported.append((target.key.text, value, target.scope)) }
        var chosen: [String] = []
        view.onChooseLayout = { chosen.append($0) }
        view.apply(form(axes: [columns], [field("heading", value: .text("Hello"))], book: [field("loud", .boolean, ofBook: true, value: .bool(false))]))

        let heading = try XCTUnwrap(view.settings.state(forKey: "heading"))
        XCTAssertEqual(heading.text, "Hello")
        heading.text = "Native"
        XCTAssertEqual(reported.count, 0)
        heading.submit()
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first?.0, "heading")
        XCTAssertEqual(reported.first?.1, .text("Native"))
        XCTAssertEqual(reported.first?.2, "spread")

        XCTAssertNil(view.settings.state(forKey: "loud"), "a setting of the book is in the sidebar")

        // A family axis names the layout of the option picked, and ignores the current one.
        let axis = try XCTUnwrap(view.state.axes.first)
        view.choose("1", on: axis)
        view.choose("2", on: axis)
        XCTAssertEqual(chosen, ["columns-1"], "choosing the current option switches nothing")
    }
}

final class SwappedPagesTests: XCTestCase {
    /// A sheet whose left page is red and whose right one is blue.
    private func preview() throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 10, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for (x, color) in [(0, CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)), (20, CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))] {
            context.setFillColor(color)
            context.fill(CGRect(x: x, y: 0, width: 20, height: 10))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("sheet.png")
        try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:])).write(to: url)
        return url
    }
    private func leftIsRed(_ image: CGImage) throws -> Bool {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 5, y: 5)?.usingColorSpace(.sRGB)).redComponent > 0.5
    }

    @MainActor
    func testAStandInShowsTheHalvesExchangedAndKeepsItsPicture() async throws {
        let url = try preview(), folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = SheetImageCache(), before = SheetItem(url: url)
        await cache.prepareReplacement(before, pixelWidth: 40)
        do {
            let standIn = try XCTUnwrap(SheetItem(swappingPagesOf: before))
            XCTAssertEqual(standIn.pixelSize, before.pixelSize)
            cache.exchange(before, for: standIn)
            XCTAssertFalse(try leftIsRed(XCTUnwrap(cache.nearestImage(for: standIn.id, bucket: 256))), "at once, from the picture there was")
            // The sheet is drawn: its file is another. The stand-in still has the old one.
            try Data().write(to: url, options: .atomic)
            let fresh = SheetImageCache()
            await fresh.prepareReplacement(standIn, pixelWidth: 40)
            XCTAssertFalse(try leftIsRed(XCTUnwrap(fresh.nearestImage(for: standIn.id, bucket: 256))), "decoded from the file")
            let back = try XCTUnwrap(SheetItem(swappingPagesOf: standIn))
            await fresh.prepareReplacement(back, pixelWidth: 40)
            XCTAssertTrue(try leftIsRed(XCTUnwrap(fresh.nearestImage(for: back.id, bucket: 256))), "swapped twice")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["sheet.png"], "no file is left behind")
        XCTAssertNil(SheetItem(swappingPagesOf: SheetItem(url: url, placeholderSize: CGSize(width: 4, height: 1))))
    }
}
