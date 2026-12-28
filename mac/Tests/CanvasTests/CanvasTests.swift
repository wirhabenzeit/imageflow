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
        _ = NSApplication.shared
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = CanvasScrollView(frame: rect)
        view.scrollerStyle = scrollerStyle
        window.contentView = view
        view.document.sheets = (0..<count).map { _ in SheetItem(url: URL(fileURLWithPath: "/missing.png")) }
        view.updateDocumentLayout(preservingViewport: false)
        return (window, view)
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

/// The sidebar's thumbnail store answers unreadable placeholders at once instead of reading them in the
/// background, and never remembers them as failed.
@MainActor
final class SidebarThumbnailStoreTests: XCTestCase {
}

/// Dragging the split divider re-frames the sidebar's table on every mouse-moved event: the row heights
/// must follow the new width in the same layout pass AppKit is about to draw, and the list must stay
/// pinned where it is instead of jumping to the raw scroll origin.
@MainActor
final class SidebarResizeTests: XCTestCase {
    private func makeSidebar(width: CGFloat, rows: Int)
        throws -> (window: NSWindow, list: ThumbnailSidebar, scrollView: NSScrollView, tableView: NSTableView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
                               styleMask: .borderless, backing: .buffered, defer: false)
        let list = ThumbnailSidebar(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        window.contentView = list
        let items = (0..<rows).map {
            SheetItem(url: URL(fileURLWithPath: "/sheet-\($0).png"),
                      placeholderSize: CGSize(width: 1500, height: 1000))
        }
        let state = SidebarState(ids: items.indices.map { "spread-\($0)" },
                                 movable: Array(repeating: false, count: rows),
                                 swappable: Array(repeating: false, count: rows), canUndo: true, canRedo: false)
        list.update(items: items, state: state, selection: 0)
        window.contentView?.layoutSubtreeIfNeeded()
        func table(in view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap { table(in: $0) }.first }
        let tableView = try XCTUnwrap(table(in: list))
        return (window, list, try XCTUnwrap(tableView.enclosingScrollView), tableView)
    }

    /// Row heights above the fold grow and shrink with the width, so restoring the raw scroll origin
    /// (the old behavior) lands on different content and the list visibly jumps. The spot under the
    /// viewport's top edge has to stay under it.
    func testResizeKeepsTheContentAtTheViewportTopPinned() throws {
        let (window, _, scrollView, tableView) = try makeSidebar(width: 210, rows: 10)
        let clipView = scrollView.contentView
        // Park the list partway down, the viewport's top edge inside a row.
        let parked = tableView.rect(ofRow: 4).minY - 7
        clipView.scroll(to: NSPoint(x: 0, y: parked))
        scrollView.reflectScrolledClipView(clipView)
        XCTAssertEqual(clipView.bounds.minY, parked, accuracy: 0.5)
        let anchorRow = tableView.row(at: NSPoint(x: 0, y: parked))
        let offset = clipView.bounds.minY - tableView.rect(ofRow: anchorRow).minY
        let oldAnchorRowTop = tableView.rect(ofRow: anchorRow).minY
        XCTAssertGreaterThan(anchorRow, 0, "parked inside a row below the first")

        window.setContentSize(NSSize(width: 310, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()

        XCTAssertNotEqual(tableView.rect(ofRow: anchorRow).minY, oldAnchorRowTop,
                          "the row heights must have followed the new width")
        XCTAssertEqual(clipView.bounds.minY - tableView.rect(ofRow: anchorRow).minY, offset, accuracy: 0.5,
                       "the same spot of the same row stays at the top edge of the viewport")
    }
}

/// The asset strip's state: the filters that narrow it, and the
/// strip view that applies it.
@MainActor
final class AssetStripTests: XCTestCase {
    private func photo(_ id: String, usage: String = "Page 1", unused: Bool = false,
                       rating: Int? = nil, flag: String? = nil) -> PhotoAsset {
        PhotoAsset(id: id, title: id, fileName: "\(id).jpg", thumbnailPath: nil, originalPath: "/tmp/\(id).jpg",
                   rating: rating, flag: flag, usage: usage, unused: unused, aspectRatio: 1.5)
    }

    private func text(_ id: String, usage: String = "Page 2", unused: Bool = false) -> TextAsset {
        TextAsset(id: id, title: id, fileName: "\(id).md", excerpt: "…", words: 12,
                  originalPath: "/tmp/\(id).md", usage: usage, unused: unused)
    }

    private func makeStrip() -> (window: NSWindow, strip: AssetStripView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                               styleMask: .borderless, backing: .buffered, defer: false)
        let strip = AssetStripView(frame: NSRect(x: 0, y: 0, width: 900, height: AssetStripView.stripHeight))
        window.contentView = strip
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, strip)
    }

    func testFilters() {
        var flagged = photo("flagged", flag: "pick")
        flagged.properties = ["stars", "flag", "color"]
        var starred = photo("starred", rating: 5)
        starred.properties = ["stars", "flag", "color"]
        starred.color = "red"
        var rejected = photo("rejected", rating: 2, flag: "reject")
        rejected.properties = ["stars", "flag", "color"]
        var plain = photo("plain")
        plain.properties = []
        plain.provider = "package"
        let state = AssetState(photos: [photo("spare", usage: "Not placed", unused: true), flagged, starred, rejected, plain],
                               texts: [text("placed"), text("spare", usage: "Not placed", unused: true)])
        let ids = { (filter: AssetFilter) in state.photos.filter(filter.matches).map(\.id) }
        XCTAssertEqual(ids(.all).count, 5)
        XCTAssertFalse(AssetFilter.all.isActive)
        XCTAssertTrue(AssetFilter.unused.isActive)
        XCTAssertEqual(ids(.unused), ["spare"])
        XCTAssertEqual(ids(.placed), ["flagged", "starred", "rejected", "plain"])
        // A mark filter asks only photos whose provider declares the mark: the plain package photo stays shown,
        // as photoFilterPredicate keeps other sources' photos; a payload without `properties` declares all.
        XCTAssertEqual(ids(AssetFilter(flag: .picked)), ["flagged", "plain"])
        XCTAssertEqual(ids(AssetFilter(flag: .notRejected)), ["spare", "flagged", "starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(flag: .rejected)), ["rejected", "plain"])
        XCTAssertEqual(ids(AssetFilter(minRating: 2)), ["starred", "rejected", "plain"])
        XCTAssertEqual(ids(AssetFilter(minRating: 3)), ["starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(colors: [.red, .blue])), ["starred", "plain"])
        XCTAssertEqual(ids(AssetFilter(placement: .placed, sources: ["package"])), ["plain"])
        XCTAssertEqual(AssetFilter(placement: .unused, minRating: 3).summary(for: .photo), "Unused · ★★★+")
        XCTAssertEqual(state.texts.filter(AssetFilter.unused.matches).map(\.id), ["spare"])
        // Marks are photo properties; a text matches whatever mark filter is set.
        XCTAssertEqual(state.texts.filter(AssetFilter(minRating: 5).matches).count, 2)
        XCTAssertEqual(AssetFilter.orderedSources(["photos", nil, "package", "lightroom", "package"]),
                       ["package", "lightroom", "photos"])
    }

    func testSearchSortAndGrouping() {
        func dated(_ id: String, title: String, captured: String?, importIndex: Int) -> PhotoAsset {
            var asset = PhotoAsset(id: id, title: title, fileName: "\(id).jpg", thumbnailPath: nil, originalPath: nil,
                               rating: nil, flag: nil, usage: "Page 1", unused: false, aspectRatio: nil)
            asset.captured = captured
            asset.importIndex = importIndex
            return asset
        }
        let photos = [dated("c", title: "Ölberg 10", captured: "2025-08-02T09:00:00", importIndex: 0),
                      dated("a", title: "Beach 2", captured: nil, importIndex: 1),
                      dated("b", title: "beach 10", captured: "2025-08-01T18:30:00", importIndex: 2),
                      dated("d", title: "Harbour", captured: "2025-08-02T07:15:00", importIndex: 3)]
        var hidden = TextAsset(id: "t2", title: "Arrival", fileName: "b-arrival.md", excerpt: "The ferry docked late",
                           words: 4, originalPath: nil, usage: "", unused: true)
        hidden.importIndex = 0
        var first = TextAsset(id: "t1", title: "Day two", fileName: "a-day.md", excerpt: "Hiking up",
                              words: 2, originalPath: nil, usage: "", unused: true)
        first.importIndex = 1
        let state = AssetState(photos: photos, texts: [first, hidden])
        let view = AssetViewOptions.standard
        let list = { (search: String, view: AssetViewOptions) in
            AssetListing.photos(state, filter: .all, search: search, view: view).map(\.id)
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
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "ferry", view: view).map(\.id), ["t2"])

        var texts = view
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "", view: texts).map(\.id), ["t2", "t1"])
        texts.textSort = .name
        XCTAssertEqual(AssetListing.texts(state, filter: .all, search: "", view: texts).map(\.id), ["t1", "t2"])

        let groups = AssetListing.groupedByDay(AssetListing.photos(state, filter: .all, search: "", view: view))
        XCTAssertEqual(groups.map(\.day), ["2025-08-01", "2025-08-02", nil])
        XCTAssertEqual(groups.map { $0.photos.map(\.id) }, [["b"], ["d", "c"], ["a"]])
        XCTAssertEqual(groups.last?.label, "No date")
        XCTAssertNotNil(AssetListing.captureLabel("2025-08-02T09:00:00"))
        XCTAssertNil(AssetListing.captureLabel(nil))
    }

    func testTimeGapGroupingSplitsWhereTheGapIsLonger() {
        func shot(_ id: String, _ captured: String?) -> PhotoAsset {
            var asset = photo(id)
            asset.captured = captured
            return asset
        }
        let photos = [shot("a", "2025-08-01T10:00:00"), shot("b", "2025-08-01T10:20:00"), shot("c", "2025-08-01T12:30:00"),
                      shot("d", "2025-08-01T20:00:00"), shot("e", nil)]
        let groupIDs = { (minutes: Int) in AssetListing.groupedByGap(photos, minutes: minutes).map { $0.photos.map(\.id) } }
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
        XCTAssertEqual(groups.map { $0.photos.map(\.id) }, [["a", "c"]])
        XCTAssertEqual(groups[0].total, 3)

        let (_, strip) = makeStrip()
        strip.apply(AssetState(photos: photos, texts: [], book: "gap-\(UUID().uuidString)"))
        var options = strip.viewOptions
        options.grouping = .gap
        options.gapMinutes = 30
        strip.setViewOptions(options)
        XCTAssertEqual(strip.sectionLabels.count, 4)
        let viewTitles = strip.viewMenuItems().map(\.title)
        for title in ["30 Minutes", "2 Hours", "6 Hours", "Custom…"] {
            XCTAssertTrue(viewTitles.contains(title), title)
        }
        XCTAssertFalse(viewTitles.contains("Show Source Indicators"), "only once photos come from several sources")
    }

    func testStripAppliesStateTabsAndFilters() {
        let (_, strip) = makeStrip()
        XCTAssertEqual(strip.preferredHeight, 170)
        strip.apply(AssetState(photos: (0..<9).map { photo("p\($0)") },
                               texts: (0..<3).map { text("t\($0)") }))
        XCTAssertEqual(strip.visibleCount, 9)
        XCTAssertNil(strip.selectedID)

        strip.setTab(.text)
        XCTAssertEqual(strip.visibleCount, 3)
        strip.setFilter(.unused)
        XCTAssertEqual(strip.visibleCount, 0, "every starter text is placed")
        strip.setFilter(.all)
        XCTAssertEqual(strip.visibleCount, 3)
        strip.setTab(.photo)
        XCTAssertEqual(strip.visibleCount, 9)

        // A fresh snapshot reconfigures the strip in place or reloads it — either way the counts follow, and
        // the tab and filter the user chose survive the refresh.
        strip.apply(AssetState(photos: (0..<4).map { photo("q\($0)") }, texts: [text("t0")]))
        XCTAssertEqual(strip.visibleCount, 4)
        strip.apply(AssetState(photos: (0..<4).map { photo("q\($0)", usage: "Not placed", unused: true) },
                               texts: [text("t0")]))
        XCTAssertEqual(strip.visibleCount, 4, "the photo list reloads with the new usage")
        strip.setFilter(.unused)
        XCTAssertEqual(strip.visibleCount, 4, "the refreshed photos are all unused now")
    }
}

/// The layout picker's state: and the picker view that applies it
/// and its rendered preview tiles.
@MainActor
final class LayoutPickerTests: XCTestCase {
    private func choice(_ id: String, allowed: Bool = true, span: String = "spread") -> LayoutChoice {
        LayoutChoice(id: id, label: id, allowed: allowed, span: span, consequence: "", aspectRatio: 1.5)
    }

    private func state(choices: [LayoutChoice], current: String?, page: String? = nil,
                       previewKey: String = "key", spreadId: String = "coast") -> LayoutsState {
        LayoutsState(spreadId: spreadId, page: page, current: current, previewKey: previewKey,
                     batchRenderURL: "http://127.0.0.1:1234/render/rev?view=layouts&spread=\(spreadId)",
                     choices: choices)
    }

    private func image() -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    private func makePicker(width: CGFloat = 260) -> (NSWindow, LayoutPickerView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let picker = LayoutPickerView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        window.contentView = picker
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, picker)
    }

    func testStateAppliesChoicesAndImagesWithoutFlashing() {
        let (_, picker) = makePicker()
        XCTAssertEqual(picker.renderedTileCount, 0)
        picker.apply(state(choices: [choice("a"), choice("b")], current: "a", previewKey: "k1"), images: nil)
        XCTAssertEqual(picker.state.spreadId, "coast")
        XCTAssertEqual(picker.state.choices.map(\.id), ["a", "b"])
        XCTAssertEqual(picker.state.current, "a")
        XCTAssertEqual(picker.renderedTileCount, 0, "nothing has rendered yet")

        // A batch for the key the state names paints its tiles without a reload.
        picker.applyImages(["a": image()], for: "k1")
        XCTAssertEqual(picker.renderedTileCount, 1)
        // A batch for another key — the user switched sheets while it rendered — is ignored.
        picker.applyImages(["b": image()], for: "k0")
        XCTAssertEqual(picker.renderedTileCount, 1)

        // A refresh with the same choices reconfigures in place: tiles keep whatever they have painted.
        picker.apply(state(choices: [choice("a"), choice("b")], current: "b", previewKey: "k2"), images: nil)
        XCTAssertEqual(picker.state.current, "b")
        XCTAssertEqual(picker.renderedTileCount, 1, "a state refresh never drops painted tiles")
        // A cached batch paints every tile at once.
        picker.apply(state(choices: [choice("a"), choice("b")], current: "b", previewKey: "k2"),
                     images: ["a": image(), "b": image()])
        XCTAssertEqual(picker.renderedTileCount, 2)
    }

    func testTheTilesOfTheLastSheetStayUntilThoseOfTheNextReplaceThemAll() {
        let (_, picker) = makePicker()
        picker.apply(state(choices: [choice("a"), choice("b")], current: "a", previewKey: "k1"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .placeholder, "b": .placeholder], "nothing was there to keep")
        picker.applyImages(["a": image(), "b": image()], for: "k1")
        picker.apply(state(choices: [choice("a"), choice("b"), choice("c")], current: "b", previewKey: "k2", spreadId: "dunes"), images: nil)
        XCTAssertEqual(picker.state.current, "b")
        XCTAssertEqual(picker.looks, ["a": .earlier, "b": .earlier, "c": .empty])
        XCTAssertEqual(picker.renderedTileCount, 0, "they are not the previews of this sheet")
        // Two sheets on, before any preview came: still those that were on show.
        picker.apply(state(choices: [choice("a"), choice("c")], current: "a", previewKey: "k3", spreadId: "coves"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .earlier, "c": .empty])
        picker.applyImages(["a": image()], for: "k2")
        XCTAssertEqual(picker.looks, ["a": .earlier, "c": .empty], "of a sheet that is left")
        picker.applyImages(["a": image()], for: "k3")
        XCTAssertEqual(picker.looks, ["a": .preview, "c": .placeholder], "all at once: one that could not be drawn says so")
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
