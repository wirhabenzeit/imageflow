import AppKit
import XCTest
import ImageFlowBookCore
@testable import ImageFlowCanvas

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

    func testResizeKeepsTheViewportOnTheSameSpot() throws {
        let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 800, height: 500), sheets: 12)
        view.document.ensureRectVisible(view.document.sheetFrames[6], padding: 10)
        XCTAssertTrue(view.documentVisibleRect.intersects(view.document.sheetFrames[6]))
        let before = try XCTUnwrap(view.document.viewportAnchor(in: view))
        view.setFrameSize(NSSize(width: 640, height: 500))
        let after = try XCTUnwrap(view.document.viewportAnchor(in: view))
        XCTAssertEqual(before.sheetIndex, after.sheetIndex)
        XCTAssertEqual(before.v, after.v, accuracy: 0.005)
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

    func testEditingASheetTallerThanTheViewportZoomsToFit() {
        let (_, view) = makeCanvas(NSRect(x: 100, y: 200, width: 800, height: 350), sheets: 6)
        view.focusSheetForEditing(2)
        XCTAssertTrue(view.sheetFitsInViewport(2))
        XCTAssertLessThan(view.magnification, 1)
    }

    /// Focusing a huge sheet lowers the zoom-out floor to reach its fit; that reduction is temporary and the
    /// default floor returns once the user zooms back in or the viewport grows back.
    func testLoweredMinMagnificationIsRestored() {
        let (window, view) = makeCanvas(NSRect(x: 0, y: 0, width: 800, height: 130), sheets: 6)
        XCTAssertEqual(view.minMagnification, 0.25)
        view.focusSheetForEditing(2)
        XCTAssertLessThan(view.magnification, 0.25)
        XCTAssertLessThanOrEqual(view.minMagnification, view.magnification, "the floor must allow the fit")

        // Zooming back in past the default restores the floor.
        view.magnify(by: 4, atWindowPoint: CGPoint(x: 400, y: 65))
        XCTAssertGreaterThan(view.magnification, 0.25)
        XCTAssertEqual(view.minMagnification, 0.25, accuracy: 0.0001)

        // A refocus that needs a lower floor lowers it again…
        window.setContentSize(NSSize(width: 800, height: 130))
        view.focusSheetForEditing(2)
        XCTAssertLessThan(view.minMagnification, 0.25)
        // …and the viewport growing back restores the default without any zoom change.
        window.setContentSize(NSSize(width: 800, height: 900))
        XCTAssertEqual(view.minMagnification, 0.25, accuracy: 0.0001)
    }

    /// Zoomed out below fit-width, the spreads sit in the middle of the viewport rather than against its left edge.
    func testZoomedOutDocumentIsCenteredHorizontally() {
        let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 800, height: 500), sheets: 6)
        view.magnify(by: -0.5, atWindowPoint: CGPoint(x: 400, y: 250))
        XCTAssertLessThan(view.magnification, 1)
        let clip = view.contentView.bounds
        let doc = view.document.frame
        XCTAssertGreaterThan(clip.width, doc.width)
        XCTAssertEqual(clip.minX, (doc.width - clip.width) / 2, accuracy: 0.5)
        XCTAssertEqual(clip.midX, doc.midX, accuracy: 0.5)
        // Back at fit-width nothing is offset.
        view.resetZoomToFit()
        XCTAssertEqual(view.contentView.bounds.minX, 0, accuracy: 0.5)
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

    func testReorderSlidesFromTheOldPositions() {
        let (_, view) = makeCanvas(NSRect(x: 0, y: 0, width: 800, height: 500), sheets: 4)
        let document = view.document
        let before = document.sheets.map(\.id)
        let frames = document.sheetFrames
        document.sheets.swapAt(0, 2)
        document.animateReorder(from: before)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            XCTAssertFalse(document.isAnimatingReorder)
            return
        }
        XCTAssertTrue(document.isAnimatingReorder)
        // At the start each moved sheet is drawn where it was.
        XCTAssertEqual(document.displayFrame(2).minY, frames[0].minY, accuracy: 2)
        XCTAssertEqual(document.displayFrame(0).minY, frames[2].minY, accuracy: 2)
        XCTAssertEqual(document.displayFrame(1), frames[1])
    }

    func testPlaceholderLayout() {
        let url = URL(fileURLWithPath: "/non-readable.psd")
        let item = SheetItem(url: url, placeholderSize: CGSize(width: 1600, height: 1000))
        XCTAssertFalse(item.isReadable)
        XCTAssertEqual(item.pixelSize, CGSize(width: 1600, height: 1000))
        XCTAssertEqual(item.aspectRatio, 1.6, accuracy: 0.0001)
        let fallback = SheetItem(url: url, placeholderSize: .zero)
        XCTAssertEqual(fallback.aspectRatio, 4.0 / 3.0, accuracy: 0.0001)
        XCTAssertFalse(SheetItem(url: URL(fileURLWithPath: "/missing.png")).isReadable)
    }

    func testPreviewOrder() {
        let visible = CGRect(x: 0, y: 100, width: 400, height: 200)
        let frames = [
            CGRect(x: 0, y: -300, width: 400, height: 100),
            CGRect(x: 0, y: 10, width: 400, height: 100),
            CGRect(x: 0, y: 120, width: 400, height: 100),
            CGRect(x: 0, y: 320, width: 400, height: 100),
        ]
        // Visible gaps first, the one nearest the viewport centre before others.
        XCTAssertEqual(nextPreviewIndex(excluding: [], selected: 2, frames: frames, visible: visible), 1)
        XCTAssertEqual(nextPreviewIndex(excluding: [], selected: 0, frames: frames, visible: visible), 2)
        // Then the selected sheet, then outwards from the viewport.
        XCTAssertEqual(nextPreviewIndex(excluding: [1], selected: 2, frames: frames, visible: visible), 2)
        XCTAssertEqual(nextPreviewIndex(excluding: [1, 2], selected: 2, frames: frames, visible: visible), 3)
        XCTAssertEqual(nextPreviewIndex(excluding: [1, 2], selected: 2, frames: frames, visible: frames[0]), 0)
        XCTAssertNil(nextPreviewIndex(excluding: [0, 1, 2, 3], selected: 2, frames: frames, visible: visible))
        // Out of view, a sheet without any preview comes before a nearer one that has an older one; in view it does not.
        XCTAssertEqual(nextPreviewIndex(excluding: [0, 1], selected: 0, frames: frames, visible: frames[0], lacking: [3]), 3)
        XCTAssertEqual(nextPreviewIndex(excluding: [], selected: 0, frames: frames, visible: visible, lacking: [0, 3]), 2)
    }
}

@MainActor
final class SheetImageCacheTests: XCTestCase {
    private func image() -> CGImage {
        let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    func testBuckets() {
        XCTAssertEqual(SheetImageCache.bucket(forPixelWidth: 1), 256)
        XCTAssertEqual(SheetImageCache.bucket(forPixelWidth: 700), 768)
        XCTAssertEqual(SheetImageCache.bucket(forPixelWidth: 9000), 2400)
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

    func testNearestImagePrefersLarger() {
        let cache = SheetImageCache(maxEntries: 8)
        let id = UUID()
        let small = image(), large = image()
        cache.store(small, for: .init(itemID: id, bucket: 512))
        cache.store(large, for: .init(itemID: id, bucket: 1024))
        XCTAssertTrue(cache.nearestImage(for: id, bucket: 768) === large)
        XCTAssertNil(cache.nearestImage(for: UUID(), bucket: 768))
    }

    /// At the default minimum magnification many sheets can be visible at once; retaining more sheets than
    /// `maxEntries` must not evict any of them, or every draw would re-request and decode against eviction.
    func testRetainingMoreThanMaxEntriesNeverEvictsRetainedSheets() {
        let cache = SheetImageCache(maxEntries: 6)
        let ids = (0..<10).map { _ in UUID() }
        cache.retain(itemIDs: Set(ids))
        for id in ids { cache.store(image(), for: .init(itemID: id, bucket: 256)) }
        for (index, id) in ids.enumerated() {
            XCTAssertNotNil(cache.image(for: .init(itemID: id, bucket: 256)),
                           "visible sheet \(index) was evicted while retained")
        }
        // Sheets the canvas stops retaining are evicted again.
        cache.retain(itemIDs: [ids[9]])
        XCTAssertNil(cache.image(for: .init(itemID: ids[0], bucket: 256)))
        XCTAssertNotNil(cache.image(for: .init(itemID: ids[9], bucket: 256)))
    }

    /// `kCGImageSourceThumbnailMaxPixelSize` constrains the longest edge, so a portrait sheet's request has to
    /// be scaled by its aspect ratio or it decodes narrower than the bucket and draws blurry.
    func testPortraitDecodeSizeScalesToTargetWidth() {
        let portrait = SheetItem(url: URL(fileURLWithPath: "/portrait.png"),
                                  placeholderSize: CGSize(width: 1000, height: 2000))
        // 768 * 2000 / 1000: the height takes the whole budget, leaving the target 768 pixels of width.
        XCTAssertEqual(SheetImageCache.decodeSize(portrait, bucket: 768), 1536)
        // Never more than the source's longest edge, so small portrait sheets are not upscaled.
        XCTAssertEqual(SheetImageCache.decodeSize(portrait, bucket: 2400), 2000)
        let landscape = SheetItem(url: URL(fileURLWithPath: "/landscape.png"),
                                  placeholderSize: CGSize(width: 2000, height: 1000))
        XCTAssertEqual(SheetImageCache.decodeSize(landscape, bucket: 768), 768)
        XCTAssertEqual(SheetImageCache.decodeSize(landscape, bucket: 4096), 2000)
    }

    /// A finished scroll animation must not unpin sheets a second, still-running animation depends on.
    func testPinsAreRefCountedAcrossScopes() {
        let cache = SheetImageCache(maxEntries: 1)
        let pinned = UUID(), a = UUID(), b = UUID()
        let pinnedKey = SheetImageCache.Key(itemID: pinned, bucket: 256)
        cache.addPins([pinned])
        cache.addPins([pinned])
        cache.store(image(), for: pinnedKey)
        cache.store(image(), for: .init(itemID: a, bucket: 256))
        // One holder gave its pin back; the other still needs the sheet decoded.
        cache.removePins([pinned])
        cache.store(image(), for: .init(itemID: b, bucket: 256))
        XCTAssertNotNil(cache.image(for: pinnedKey), "one pin scope still holds the sheet")
        // The last holder released: the sheet can be evicted again.
        cache.removePins([pinned])
        cache.store(image(), for: .init(itemID: UUID(), bucket: 256))
        XCTAssertNil(cache.image(for: pinnedKey))
    }
}

/// The sidebar's thumbnail store answers unreadable placeholders at once instead of reading them in the
/// background, and never remembers them as failed.
@MainActor
final class SidebarThumbnailStoreTests: XCTestCase {
    func testUnreadableItemsCompleteImmediatelyWithoutFailing() {
        let store = SidebarThumbnailStore()
        let item = SheetItem(url: URL(fileURLWithPath: "/missing-sheet.png"))
        XCTAssertFalse(item.isReadable)
        let finished = expectation(description: "request completed")
        store.request(item: item) { image in
            XCTAssertNil(image)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
        XCTAssertFalse(store.hasFailed(item.id))
    }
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
        list.update(items: items, state: state, selection: 0, busy: false)
        window.contentView?.layoutSubtreeIfNeeded()
        let scrollView = try XCTUnwrap(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let tableView = try XCTUnwrap(scrollView.documentView as? NSTableView)
        return (window, list, scrollView, tableView)
    }

    /// The cell's only plain subview is the thumbnail card; the other one is the label stack.
    private func artworkHeight(of cell: NSView) -> CGFloat {
        cell.subviews.first { !($0 is NSStackView) }?.frame.height ?? -1
    }

    /// Heights updated one runloop turn late (the old async `noteHeightOfRows`) draw as wobble during a
    /// divider drag: each event paints the new width with the old heights first and corrects it after.
    func testResizeUpdatesHeightsInTheSameLayoutPass() throws {
        let (window, _, _, tableView) = try makeSidebar(width: 210, rows: 6)
        // Artwork 121pt — (210 - 28) / 1.5 rounded — plus 35pt of labels, with 2pt gaps between rows.
        XCTAssertEqual(tableView.rect(ofRow: 1).minY - tableView.rect(ofRow: 0).minY, 158, accuracy: 0.6)
        let cell = try XCTUnwrap(tableView.view(atColumn: 0, row: 0, makeIfNecessary: true))
        tableView.layoutSubtreeIfNeeded()
        XCTAssertEqual(artworkHeight(of: cell), 121, accuracy: 0.6)

        window.setContentSize(NSSize(width: 310, height: 400))
        window.contentView?.layoutSubtreeIfNeeded()

        // (310 - 28) / 1.5 = 188pt of artwork: the rows and the existing cell have already caught up.
        XCTAssertEqual(tableView.rect(ofRow: 1).minY - tableView.rect(ofRow: 0).minY, 225, accuracy: 0.6)
        XCTAssertEqual(artworkHeight(of: cell), 188, accuracy: 0.6)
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

/// The asset strip's state: decoding the document service's payload, the filters that narrow it, and the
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

    func testDecodeReadsFullAndSparsePayloads() throws {
        let full = """
        {"photos":[{"id":"sunset","title":"The peaks at sunset","fileName":"sunset.jpg","thumbnailPath":"/t.jpg",
                    "originalPath":"/o.jpg","rating":3,"flag":"pick","usage":"Cover","unused":false,"aspectRatio":1.5,
                    "keywords":["Senja","sunrise"],"caption":"The last light on the ridge"},
                   {"id":"hiker","title":"A walker","fileName":"hiker.jpg","rating":null,"flag":null,
                    "usage":"Not placed","unused":true,"aspectRatio":null}],
         "texts":[{"id":"arrival","title":"Arriving","fileName":"arrival.md","excerpt":"We arrived…","words":2,
                   "originalPath":null,"usage":"Page 4","unused":false}]}
        """
        let state = try JSONDecoder().decode(AssetState.self, from: Data(full.utf8))
        XCTAssertEqual(state.photos.count, 2)
        XCTAssertEqual(state.photos[0].flag, "pick")
        XCTAssertEqual(state.photos[0].rating, 3)
        XCTAssertFalse(state.photos[0].unused)
        XCTAssertEqual(state.photos[0].keywords, ["Senja", "sunrise"])
        XCTAssertEqual(state.photos[0].caption, "The last light on the ridge")
        XCTAssertNil(state.photos[1].rating)
        XCTAssertNil(state.photos[1].flag)
        XCTAssertTrue(state.photos[1].unused)
        XCTAssertNil(state.photos[1].aspectRatio)
        XCTAssertNil(state.photos[1].keywords)
        XCTAssertNil(state.photos[1].caption)
        XCTAssertEqual(state.texts[0].words, 2)
        XCTAssertNil(state.texts[0].originalPath)

        // The optional fields tolerate missing keys as well as explicit nulls, so a smaller payload still
        // materializes.
        let sparse = """
        {"photos":[{"id":"p","title":"P","fileName":"p.jpg","usage":"","unused":true}],
         "texts":[{"id":"t","title":"T","fileName":"t.md","excerpt":"","words":0,"usage":"","unused":true}]}
        """
        let empty = try JSONDecoder().decode(AssetState.self, from: Data(sparse.utf8))
        XCTAssertNil(empty.photos[0].thumbnailPath)
        XCTAssertTrue(empty.photos[0].unused)
        XCTAssertNil(empty.photos[0].keywords)
        XCTAssertNil(empty.texts[0].originalPath)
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

    func testProviderKeywordsAndCaptionSearch() {
        // What a photo's provider reported: keywords (Apple Photos' addon reads them) and a caption (either
        // provider). The strip's search reaches them like any other field, under the same every-word rule.
        func provided(_ id: String, keywords: [String]? = nil, caption: String? = nil) -> PhotoAsset {
            var asset = PhotoAsset(id: id, title: "Title \(id)", fileName: "\(id).jpg", thumbnailPath: nil,
                                   originalPath: nil, rating: nil, flag: nil, usage: "Page 1", unused: false, aspectRatio: nil)
            asset.keywords = keywords
            asset.caption = caption
            return asset
        }
        let state = AssetState(photos: [
            provided("k", keywords: ["Senja", "sunrise"]),
            provided("c", caption: "The breakwater in a rising wind"),
            provided("p", keywords: ["Porträt"]),
            provided("n"),
        ], texts: [])
        let list = { (search: String) in
            AssetListing.photos(state, filter: .all, search: search, view: .standard).map(\.id)
        }
        XCTAssertEqual(list("senja"), ["k"])
        XCTAssertEqual(list("SUNRISE"), ["k"], "case ignored")
        XCTAssertEqual(list("senja sunrise"), ["k"], "every word of one photo's fields")
        XCTAssertEqual(list("breakwater"), ["c"], "the caption matches")
        XCTAssertEqual(list("portrat"), ["p"], "diacritics ignored")
        XCTAssertEqual(list("portrat sunrise"), [], "one photo must carry every word")
        XCTAssertEqual(list("senja k.jpg"), ["k"], "title, file name and keywords together")
        XCTAssertEqual(list(""), ["k", "c", "p", "n"])
    }

    func testViewOptionsDecodeTolerantly() throws {
        let stored = try JSONDecoder().decode(AssetViewOptions.self, from: Data(#"{"photoSort":"name","tileScale":4,"future":1}"#.utf8))
        XCTAssertEqual(stored.photoSort, .name)
        XCTAssertEqual(stored.textSort, .importOrder)
        XCTAssertEqual(stored.height, 164, "the value of the earlier size slider, clamped")
        let roundTrip = try JSONDecoder().decode(AssetViewOptions.self, from: JSONEncoder().encode(stored))
        XCTAssertEqual(roundTrip, stored)
    }

    func testStripSearchMenusAndGrouping() {
        let (_, strip) = makeStrip()
        var photos = (0..<4).map { photo("p\($0)") }
        photos[0].captured = "2025-08-01T10:00:00"
        photos[1].captured = "2025-08-02T10:00:00"
        photos[1].places = [AssetPlace(label: "Page 3", sheet: 2)]
        photos[2].places = [AssetPlace(label: "Page 3", sheet: 2), AssetPlace(label: "Cover", sheet: 0)]
        strip.apply(AssetState(photos: photos, texts: [text("t0", unused: true)], book: "test-\(UUID().uuidString)"))
        XCTAssertEqual(strip.visibleCount, 4)

        strip.setSearch("p1")
        XCTAssertEqual(strip.displayedIDs, ["p1"])
        strip.setSearch("")
        XCTAssertEqual(strip.visibleCount, 4)

        var options = strip.viewOptions
        options.grouping = .day
        strip.setViewOptions(options)
        XCTAssertEqual(strip.sectionLabels.count, 3, "two days and the undated")
        XCTAssertEqual(strip.displayedIDs, ["p0", "p1", "p2", "p3"])

        // The Filter popover offers placement and Clear Filters, no mark sections for photos without declared
        // marks and no Done; a choice filters live while it stays open, and shows as a chip in the bar.
        strip.openFilterPopover()
        let filterTitles = strip.filterPopoverTitles()
        XCTAssertTrue(filterTitles.contains("Unused"), filterTitles.joined(separator: " | "))
        XCTAssertTrue(filterTitles.contains("[Clear Filters]"), "disabled while nothing is filtered")
        XCTAssertFalse(filterTitles.contains("Picked"))
        XCTAssertFalse(filterTitles.contains("Done"))
        XCTAssertTrue(strip.chooseInFilterPopover(titled: "Unused"))
        XCTAssertEqual(strip.visibleCount, 0)
        XCTAssertTrue(strip.activeFilter.isActive)
        XCTAssertEqual(strip.chipTitles.count, 1)
        XCTAssertTrue(strip.chipTitles[0].hasPrefix("Unused"))
        XCTAssertTrue(strip.removeChip(labeled: "Unused"))
        XCTAssertEqual(strip.visibleCount, 4)
        XCTAssertTrue(strip.chipTitles.isEmpty)
        strip.closeFilterPopover()
        strip.clearFilters()
        XCTAssertEqual(strip.visibleCount, 4)

        // The context menu: Go to the one page, or a Go To submenu for several.
        var went: Int?
        strip.onGoTo = { went = $0 }
        strip.select(ids: ["p1"])
        let single = strip.contextMenu()
        XCTAssertNotNil(single?.items.first { $0.title == "Go to Page 3" })
        (single?.items.first { $0.title == "Go to Page 3" } as? AssetMenuItem)?.fire()
        XCTAssertEqual(went, 2)
        strip.select(ids: ["p2"])
        XCTAssertEqual(strip.contextMenu()?.items.first { $0.title == "Show Placements" }?.submenu?.items.map(\.title), ["Page 3", "Cover"])
        strip.select(ids: ["p0", "p3"])
        XCTAssertEqual(strip.selectedIDs, ["p0", "p3"])
        XCTAssertEqual(strip.contextMenu()?.items.first?.title, "Quick Look 2 Items")

        strip.compact = true
        XCTAssertEqual(strip.preferredHeight, AssetStripView.compactHeight)
        XCTAssertTrue(strip.sectionLabels.isEmpty, "no day headers in the compact row")
        XCTAssertEqual(strip.visibleCount, 4)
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

    func testFilesTab() throws {
        let json = """
        {"photos":[],"texts":[],"files":[{"id":"fl-1","fileName":"route.gpx","originalPath":null,"usage":"Book settings","unused":false,"provider":"package"},
                                         {"id":"fl-2","fileName":"alpine.gpx","originalPath":null,"usage":"","unused":true,"provider":"linked"}],
         "fileTypes":[".gpx"]}
        """
        let decoded = try JSONDecoder().decode(AssetState.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.fileList.map(\.fileName), ["route.gpx", "alpine.gpx"])
        XCTAssertTrue(decoded.offersFiles)
        XCTAssertFalse(AssetState.empty.offersFiles)
        XCTAssertEqual(AssetListing.files(decoded, filter: .all, search: "").map(\.id), ["fl-2", "fl-1"], "Finder's name order")
        XCTAssertEqual(AssetListing.files(decoded, filter: .unused, search: "").map(\.id), ["fl-2"])
        XCTAssertEqual(AssetListing.files(decoded, filter: .all, search: "route").map(\.id), ["fl-1"])

        let (_, strip) = makeStrip()
        XCTAssertFalse(strip.tabTitles.contains { $0.hasPrefix("Files") }, "no Files tab without files")
        strip.apply(decoded)
        XCTAssertTrue(strip.tabTitles.contains { $0.hasPrefix("Files") }, strip.tabTitles.joined(separator: " | "))
        strip.setTab(.file)
        XCTAssertEqual(strip.visibleCount, 2)

    }

    func testTheHeightThatTheEdgeIsDraggedTo() throws {
        let book = "height-" + UUID().uuidString, (_, strip) = makeStrip(), state = AssetState(photos: [photo("a")], texts: [], book: book)
        defer { UserDefaults.standard.removeObject(forKey: "AssetStrip.view." + book) }
        var asked = 0
        strip.onPreferredHeightChanged = { asked += 1 }
        strip.apply(state)
        XCTAssertEqual([strip.preferredHeight, CGFloat(asked)], [AssetStripView.stripHeight, 0])
        strip.setPanelHeight(300, isOver: false)
        XCTAssertEqual([strip.preferredHeight, CGFloat(asked)], [300, 1])
        for (height, bounded) in [(10, AssetStripView.minimumHeight), (5000, AssetStripView.maximumHeight), (240, 240)] as [(CGFloat, CGFloat)] {
            strip.setPanelHeight(height, isOver: true)
            XCTAssertEqual(strip.preferredHeight, bounded)
        }
        // Another window of the same book, later.
        let (_, later) = makeStrip()
        var isTold = false
        later.onPreferredHeightChanged = { isTold = true }
        later.apply(state)
        XCTAssertEqual(later.preferredHeight, 240)
        XCTAssertTrue(isTold)
        XCTAssertFalse(later.viewMenuItems().contains { $0.title.contains("Thumbnails") })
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

/// The layout picker's state: decoding the document service's payload, and the picker view that applies it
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

    func testDecodeReadsFullAndSparsePayloads() throws {
        let full = """
        {"spreadId":"coast","page":null,"current":"opener","previewKey":"k1",
         "batchRenderURL":"http://127.0.0.1:1234/render/r1?view=layouts&spread=coast",
         "choices":[{"id":"opener","label":"Chapter opener","allowed":true,"span":"spread","consequence":"","aspectRatio":1.5},
                    {"id":"grid","label":"Grid","allowed":false,"span":"page","consequence":"Reflows the pages","aspectRatio":0.75}]}
        """
        let decoded = try JSONDecoder().decode(LayoutsState.self, from: Data(full.utf8))
        XCTAssertEqual(decoded.spreadId, "coast")
        XCTAssertNil(decoded.page)
        XCTAssertEqual(decoded.current, "opener")
        XCTAssertEqual(decoded.previewKey, "k1")
        XCTAssertEqual(decoded.choices.count, 2)
        XCTAssertEqual(decoded.choices[0].id, "opener")
        XCTAssertTrue(decoded.choices[0].allowed)
        XCTAssertEqual(decoded.choices[1].label, "Grid")
        XCTAssertFalse(decoded.choices[1].allowed)
        XCTAssertEqual(decoded.choices[1].span, "page")
        XCTAssertEqual(decoded.choices[1].consequence, "Reflows the pages")
        XCTAssertEqual(decoded.choices[1].aspectRatio, 0.75)

        // A split sheet names the page its choices apply to, and a blank page has no current layout.
        let sparse = """
        {"spreadId":"dunes","page":"left","current":null,"previewKey":"k2",
         "batchRenderURL":"http://127.0.0.1:1234/render/r2?view=layouts&spread=dunes&page=left",
         "choices":[{"id":"__blank__","label":"Blank page","allowed":true,"span":"page","consequence":"","aspectRatio":0.75}]}
        """
        let empty = try JSONDecoder().decode(LayoutsState.self, from: Data(sparse.utf8))
        XCTAssertEqual(empty.page, "left")
        XCTAssertNil(empty.current)
        XCTAssertEqual(empty.choices.map(\.id), ["__blank__"])
        XCTAssertEqual(LayoutsState.empty.choices, [])
        XCTAssertEqual(LayoutsState.empty.spreadId, "")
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

    func testAnotherSheetsTilesNeverCountAsThoseOfTheNewChoices() {
        let (_, picker) = makePicker()
        picker.apply(state(choices: [choice("a"), choice("b")], current: "a", previewKey: "k1"),
                     images: ["a": image(), "b": image()])
        XCTAssertEqual(picker.renderedTileCount, 2)
        picker.apply(state(choices: [choice("x")], current: "x", previewKey: "k9", spreadId: "dunes"), images: nil)
        XCTAssertEqual(picker.state.spreadId, "dunes")
        XCTAssertEqual(picker.state.choices.map(\.id), ["x"])
        XCTAssertEqual(picker.renderedTileCount, 0, "another page's previews do not depict these choices")
        XCTAssertEqual(picker.looks, ["x": .empty])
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

    func testTilesOfAnotherSheetDoNotStayForLong() {
        let (_, picker) = makePicker()
        picker.apply(state(choices: [choice("a")], current: "a", previewKey: "k1"), images: ["a": image()])
        picker.apply(state(choices: [choice("a")], current: "a", previewKey: "k2", spreadId: "dunes"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .earlier])
        RunLoop.main.run(until: Date().addingTimeInterval(LayoutPickerView.patience + 0.2))
        XCTAssertEqual(picker.looks, ["a": .placeholder])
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

    func testDecodeStoresAndAnswersTheBatch() async {
        let cache = LayoutPreviewCache(capacity: 8)
        XCTAssertNil(cache.cached(for: "none"), "an untouched key has nothing cached")
        let decoded = await cache.decodeAndStore(["a": png(), "b": png()], for: "k1")
        XCTAssertEqual(Set(decoded.keys), ["a", "b"])
        XCTAssertEqual(cache.cached(for: "k1")?.keys.sorted(), ["a", "b"], "the decoded batch is stored")
    }

    func testEvictsLeastRecentlyUsedBeyondCapacity() async {
        let cache = LayoutPreviewCache(capacity: 2)
        for key in ["k1", "k2", "k3"] {
            _ = await cache.decodeAndStore(["a": png()], for: key)
        }
        XCTAssertNil(cache.cached(for: "k1"), "the oldest batch was evicted")
        XCTAssertNotNil(cache.cached(for: "k2"))
        XCTAssertNotNil(cache.cached(for: "k3"))
        // Reading k2 makes it the most recently used one, so k3 becomes the next victim.
        _ = cache.cached(for: "k2")
        _ = await cache.decodeAndStore(["a": png()], for: "k4")
        XCTAssertNil(cache.cached(for: "k3"))
        XCTAssertNotNil(cache.cached(for: "k2"))
        XCTAssertNotNil(cache.cached(for: "k4"))
    }

    func testABatchWithoutItsMapsIsShownAndDrawnOnceMore() async {
        let cache = LayoutPreviewCache(capacity: 1)
        _ = await cache.decodeAndStore(["map": png()], for: "k1", isOwed: true)
        XCTAssertNotNil(cache.cached(for: "k1"))
        XCTAssertTrue(cache.isOwed("k1"))
        _ = await cache.decodeAndStore(["map": png()], for: "k1")
        XCTAssertFalse(cache.isOwed("k1"), "it has them now")
        _ = await cache.decodeAndStore(["map": png()], for: "k1", isOwed: true)
        _ = await cache.decodeAndStore(["a": png()], for: "k2")
        XCTAssertFalse(cache.isOwed("k1"), "a batch that is gone is owed nothing")
    }

    func testAnEmptyBatchIsNotStored() async {
        let cache = LayoutPreviewCache(capacity: 2)
        let undecodable = await cache.decodeAndStore(["a": Data([1, 2, 3])], for: "bad")
        XCTAssertTrue(undecodable.isEmpty, "a tile that fails to decode is dropped")
        XCTAssertNil(cache.cached(for: "bad"), "nothing decoded, nothing cached — it renders again instead")
        // An empty preview key never identifies a spread's artwork either.
        let keyless = await cache.decodeAndStore(["a": png()], for: "")
        XCTAssertFalse(keyless.isEmpty)
        XCTAssertNil(cache.cached(for: ""))
    }
}

/// The parameter inspector (#536): the JSON values and states the document service sends, `when` conditions
/// across the two scopes, and the form that applies them in place.
@MainActor
final class ParameterInspectorTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func field(_ key: String, kind: String = "string", scope: String = "spread", value: ParameterValue = .null,
                       options: [ParameterOption]? = nil, when: [String: [ParameterValue]]? = nil) -> ParameterField {
        ParameterField(key: key, scope: scope, label: key.capitalized, description: nil, kind: kind, value: value,
                       defaultValue: nil, min: nil, max: nil, step: nil, unit: nil, options: options, multiline: nil,
                       when: when)
    }

    private func family(current: String = "2") -> FamilyChoiceGroup {
        FamilyChoiceGroup(family: "columns", label: "Columns", tag: "columns", current: current, options: [
            FamilyChoiceOption(value: "1", label: "1", definition: "columns-1"),
            FamilyChoiceOption(value: "2", label: "2", definition: "columns-2"),
        ])
    }

    private func state(spread: String = "coast", families: [FamilyChoiceGroup] = [], sections: [ParameterSection],
                       values: [String: ParameterValue], documentValues: [String: ParameterValue]? = nil) -> InspectorState {
        InspectorState(spreadId: spread, page: nil, title: "Spread settings", readOnly: false, familyChoices: families,
                       sections: sections, values: values, documentValues: documentValues)
    }

    private func form(spread: String = "coast", families: [FamilyChoiceGroup] = [], sections: [ParameterSection],
                      values: [String: ParameterValue], documentValues: [String: ParameterValue]? = nil) -> InspectorForm {
        InspectorForm(state(spread: spread, families: families, sections: sections, values: values, documentValues: documentValues))
    }

    private func makeInspector(width: CGFloat = 260) -> (NSWindow, ParameterInspectorView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = ParameterInspectorView(frame: NSRect(x: 0, y: 0, width: width, height: 500))
        window.contentView = view
        window.contentView?.layoutSubtreeIfNeeded()
        return (window, view)
    }

    // MARK: Values

    func testParameterValueDecodesEachJSONKind() throws {
        let values = try decode([ParameterValue].self, #"[true,false,1,0,2.5,"text","1",null]"#)
        XCTAssertEqual(values, [.bool(true), .bool(false), .number(1), .number(0), .number(2.5),
                                .string("text"), .string("1"), .null])
        // A JSON true is a boolean and never the number 1, and a string that looks numeric stays a string.
        XCTAssertNotEqual(values[0], values[2])
        XCTAssertNotEqual(values[6], values[2])
    }

    func testParameterValueEncodesBackToItsJSONKind() throws {
        let data = try JSONEncoder().encode([ParameterValue.bool(true), .number(3), .string("x"), .null])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"[true,3,"x",null]"#)
        XCTAssertEqual(ParameterValue.bool(true).jsonObject as? Bool, true)
        XCTAssertEqual(ParameterValue.number(2.5).jsonObject as? Double, 2.5)
        XCTAssertEqual(ParameterValue.string("a").jsonObject as? String, "a")
        XCTAssertTrue(ParameterValue.null.jsonObject is NSNull)
    }

    func testParameterValueReadsParsedJSONScalars() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(#"{"a":true,"b":1,"c":"s","d":null,"e":[1],"f":0.5}"#.utf8)) as? [String: Any])
        XCTAssertEqual(ParameterValue(jsonObject: object["a"]!), .bool(true))
        XCTAssertEqual(ParameterValue(jsonObject: object["b"]!), .number(1))
        XCTAssertEqual(ParameterValue(jsonObject: object["c"]!), .string("s"))
        XCTAssertEqual(ParameterValue(jsonObject: object["d"]!), .null)
        XCTAssertEqual(ParameterValue(jsonObject: object["f"]!), .number(0.5))
        XCTAssertNil(ParameterValue(jsonObject: object["e"]!), "a list is not a parameter value")
    }

    // MARK: Conditions

    func testAConditionNeedsEveryKeyToListItsValue() throws {
        // As the document service sends conditions and values.
        func shows(_ when: [String: [ParameterValue]]?) throws -> Bool {
            let form = InspectorForm(state(sections: [ParameterSection(title: nil, description: nil, when: nil, fields: [field("x", when: when)])],
                                           values: ["mode": .string("grid"), "bleed": .bool(true), "count": .number(3)]))
            return try InspectorModel.meets(XCTUnwrap(form.sheet.items.first).when, form.sheet.values)
        }
        XCTAssertTrue(try shows(nil))
        XCTAssertTrue(try shows([:]))
        XCTAssertTrue(try shows(["mode": [.string("grid"), .string("strip")]]))
        XCTAssertFalse(try shows(["mode": [.string("strip")]]))
        XCTAssertTrue(try shows(["bleed": [.bool(true)], "count": [.number(3)]]))
        XCTAssertFalse(try shows(["bleed": [.bool(true)], "count": [.number(4)]]), "one key that does not match hides the field")
        XCTAssertFalse(try shows(["bleed": [.number(1)]]), "true is not the number 1")
        XCTAssertFalse(try shows(["missing": [.null]]), "a key the values lack never matches")
    }

    // MARK: State

    func testInspectorStateDecodesWithAndWithoutDocumentValues() throws {
        let json = """
        {"spreadId":"coast","page":null,"title":"Spread settings","readOnly":false,
         "familyChoices":[{"family":"columns","label":"Columns","tag":"count","current":"2",
           "options":[{"value":"1","label":"1","definition":"columns-1"},{"value":"2","label":"2","definition":"columns-2"}]}],
         "sections":[{"title":null,"description":null,"when":null,"fields":[
           {"key":"gap","scope":"spread","label":"Gap","description":null,"kind":"number","value":4,"defaultValue":4,
            "min":0,"max":20,"step":1,"unit":"mm","when":null},
           {"key":"style","scope":"document","label":"Style","description":"Look","kind":"enum","value":"plain",
            "defaultValue":"plain","options":[{"value":"plain","label":"Plain"},{"value":"bold","label":"Bold"}],
            "when":{"bleed":[true]}},
           {"key":"cover","scope":"spread","label":"Cover","description":null,"kind":"file","value":null,
            "defaultValue":null,"when":null}]}],
         "values":{"gap":4,"bleed":false},"documentValues":{"style":"plain","bleed":true}}
        """
        let decoded = try decode(InspectorState.self, json)
        XCTAssertEqual(decoded.spreadId, "coast")
        XCTAssertNil(decoded.page)
        XCTAssertEqual(decoded.title, "Spread settings")
        XCTAssertFalse(decoded.readOnly)
        XCTAssertEqual(decoded.familyChoices.first?.options.map(\.definition), ["columns-1", "columns-2"])
        XCTAssertEqual(decoded.familyChoices.first?.current, "2")
        let fields = try XCTUnwrap(decoded.sections.first?.fields)
        XCTAssertEqual(fields.map(\.key), ["gap", "style", "cover"])
        XCTAssertEqual(fields[0].value, .number(4))
        XCTAssertEqual(fields[0].unit, "mm")
        XCTAssertEqual(fields[1].options?.map(\.label), ["Plain", "Bold"])
        XCTAssertEqual(fields[1].when, ["bleed": [.bool(true)]])
        XCTAssertEqual(fields[2].value, .null)
        XCTAssertEqual(decoded.values["bleed"], .bool(false))
        XCTAssertEqual(decoded.documentValues?["bleed"], .bool(true))
        let form = InspectorForm(decoded)
        XCTAssertEqual(form.sheet.items.fields.map(\.target.editPath), ["gap", "cover"])
        XCTAssertEqual(form.book.items.fields.map(\.target.editPath), ["document.style"], "the same key in two scopes stays two fields")
        XCTAssertEqual(form.book.values["bleed"], .bool(true))

        // A service that predates the book's own values omits them; document conditions then read `values`.
        let sparse = try decode(InspectorState.self, """
        {"spreadId":"dunes","page":"left","title":"Page settings","readOnly":true,"familyChoices":[],"sections":[],
         "values":{"gap":2}}
        """)
        XCTAssertNil(sparse.documentValues)
        XCTAssertEqual(sparse.page, "left")
        XCTAssertTrue(sparse.readOnly)
        XCTAssertEqual(InspectorForm(sparse).book.values["gap"], .number(2))
    }

    func testInspectorStateDecodesInsideAReplyEnvelope() throws {
        let reply = try decode(ResponseLine<SheetInspector>.self, """
        {"kind":"response","id":7,"result":{"sheet":2,"inspector":{"spreadId":"coast","page":null,"title":"Spread settings",
         "readOnly":false,"familyChoices":[],"sections":[],"values":{},"documentValues":{}},"revision":"r1"}}
        """)
        XCTAssertEqual(reply.result?.inspector.spreadId, "coast")
        XCTAssertEqual(reply.result?.inspector.documentValues, [:])
    }

    // MARK: View

    func testApplyShowsFamilyAxesAndVisibleFieldsInOrder() {
        let (_, view) = makeInspector()
        XCTAssertEqual(view.familyChoiceCount, 0)
        XCTAssertEqual(view.visibleFieldKeys, [])
        let sections = [
            ParameterSection(title: nil, description: nil, when: nil, fields: [
                field("heading", value: .string("Hello")), field("gap", kind: "number", value: .number(4)),
            ]),
            ParameterSection(title: "Book", description: nil, when: nil, fields: [
                field("style", kind: "enum", scope: "document", value: .string("plain"),
                      options: [ParameterOption(value: "plain", label: "Plain")]),
            ]),
        ]
        view.apply(form(families: [family()], sections: sections, values: ["heading": .string("Hello")]))
        XCTAssertEqual(view.familyChoiceCount, 1)
        XCTAssertEqual(view.visibleFieldKeys, ["heading", "gap"], "only this spread's settings show; the document field stays in the sidebar")
        XCTAssertEqual(view.state.spreadId, "coast")
    }

    func testWhenTogglesFieldsInPlaceWithoutRebuildingTheControls() {
        let (_, view) = makeInspector()
        let sections = [ParameterSection(title: nil, description: nil, when: nil, fields: [
            field("mode", kind: "enum", value: .string("plain"),
                  options: [ParameterOption(value: "plain", label: "Plain"), ParameterOption(value: "grid", label: "Grid")]),
            field("columns", kind: "number", value: .number(2), when: ["mode": [.string("grid")]]),
        ])]
        view.apply(form(sections: sections, values: ["mode": .string("plain")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode"])
        let stack = controlStackIdentity(of: view)

        // Same schema, new value: the field appears, and the very same controls are still on screen.
        view.apply(form(sections: sections, values: ["mode": .string("grid")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode", "columns"])
        XCTAssertEqual(controlStackIdentity(of: view), stack, "a value refresh keeps the controls")

        view.apply(form(sections: sections, values: ["mode": .string("plain")]))
        XCTAssertEqual(view.visibleFieldKeys, ["mode"])
    }

    func testDocumentConditionsReadDocumentValuesAndSpreadOnesReadSpreadValues() {
        let (_, view) = makeInspector()
        // The same key `bleed` is false for the spread and true for the book: each scope sees its own.
        let sections = [
            ParameterSection(title: nil, description: nil, when: nil, fields: [
                field("trim", kind: "number", scope: "spread", value: .number(1), when: ["bleed": [.bool(true)]]),
                field("margin", kind: "number", scope: "spread", value: .number(1), when: ["bleed": [.bool(false)]]),
            ]),
            ParameterSection(title: "Book", description: nil, when: nil, fields: [
                field("printTrim", kind: "number", scope: "document", value: .number(3), when: ["bleed": [.bool(true)]]),
                field("printMargin", kind: "number", scope: "document", value: .number(3), when: ["bleed": [.bool(false)]]),
            ]),
            ParameterSection(title: "Hidden", description: nil, when: ["bleed": [.bool(false)]], fields: [
                field("never", kind: "number", scope: "document", value: .number(3)),
            ]),
        ]
        view.apply(form(sections: sections, values: ["bleed": .bool(false)], documentValues: ["bleed": .bool(true)]))
        XCTAssertEqual(view.visibleFieldKeys, ["margin"], "document-scope fields are left out of the inspector")
        XCTAssertEqual(view.state.book.values["bleed"], .bool(true),
                       "the state still carries the book's values for the sidebar's Book settings")

        // Without document values the book's conditions read the spread's, as a service that predates them sends.
        view.apply(form(sections: sections, values: ["bleed": .bool(false)]))
        XCTAssertEqual(view.visibleFieldKeys, ["margin"])
    }

    func testASchemaChangeRebuildsAndAnotherSpreadStartsAtTheTop() {
        let (_, view) = makeInspector()
        let first = [ParameterSection(title: nil, description: nil, when: nil, fields: [field("a", value: .string("1"))])]
        let second = [ParameterSection(title: nil, description: nil, when: nil, fields: [field("b", value: .string("2")), field("c")])]
        view.apply(form(spread: "coast", sections: first, values: [:]))
        XCTAssertEqual(view.visibleFieldKeys, ["a"])
        let stack = controlStackIdentity(of: view)
        view.apply(form(spread: "dunes", families: [family()], sections: second, values: [:]))
        XCTAssertEqual(view.visibleFieldKeys, ["b", "c"])
        XCTAssertEqual(view.familyChoiceCount, 1)
        XCTAssertNotEqual(controlStackIdentity(of: view), stack, "another schema builds new controls")
        view.apply(.empty)
        XCTAssertEqual(view.visibleFieldKeys, [])
        XCTAssertEqual(view.familyChoiceCount, 0)
    }

    func testCommittingAControlReportsKeyValueAndScope() throws {
        let (_, view) = makeInspector()
        var reported: [(String, Value, String)] = []
        view.onChangeParameter = { target, value, _ in reported.append((target.key.text, value, target.scope)) }
        var chosen: [String] = []
        view.onChooseLayout = { chosen.append($0) }
        let sections = [ParameterSection(title: nil, description: nil, when: nil, fields: [
            field("heading", value: .string("Hello")),
            field("loud", kind: "boolean", scope: "document", value: .bool(false)),
        ])]
        view.apply(form(families: [family(current: "2")], sections: sections, values: [:]))

        let text = try XCTUnwrap(allSubviews(of: view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        XCTAssertEqual(text.stringValue, "Hello")
        text.stringValue = "Native"
        _ = text.target?.perform(text.action, with: text)
        XCTAssertEqual(reported.count, 1)
        XCTAssertEqual(reported.first?.0, "heading")
        XCTAssertEqual(reported.first?.1, .text("Native"))
        XCTAssertEqual(reported.first?.2, "spread")

        // Document fields are not in the inspector's form; their controls still commit with scope "document" when
        // the sidebar's Book settings builds them through the shared SettingsBox.
        XCTAssertNil(allSubviews(of: view).compactMap { $0 as? NSSwitch }.first)
        let bookField = field("loud", kind: "boolean", scope: "document", value: .bool(false))
        let settings = form(sections: [ParameterSection(title: "Book", description: nil, when: nil, fields: [bookField])], values: [:]).book
        let bookBox = SettingsBox(settings.items)
        var bookReported: [(Value, String)] = []
        bookBox.onCommit = { control, value in bookReported.append((value, control.field.target.scope)) }
        bookBox.show(settings, files: nil, enabled: true, basis: nil)
        let toggle = try XCTUnwrap(allSubviews(of: bookBox.stack).compactMap { $0 as? NSSwitch }.first)
        toggle.state = .on
        _ = toggle.target?.perform(toggle.action, with: toggle)
        XCTAssertEqual(bookReported.count, 1)
        XCTAssertEqual(bookReported.first?.0, .bool(true))
        XCTAssertEqual(bookReported.first?.1, "document")

        // A family axis names the layout definition of the option picked, and ignores the current one.
        let axis = try XCTUnwrap(allSubviews(of: view).compactMap { $0 as? NSSegmentedControl }.first)
        axis.selectedSegment = 0
        _ = axis.target?.perform(axis.action, with: axis)
        XCTAssertEqual(chosen, ["columns-1"])
        axis.selectedSegment = 1
        _ = axis.target?.perform(axis.action, with: axis)
        XCTAssertEqual(chosen, ["columns-1"], "choosing the current option switches nothing")
    }

    func testReadOnlyStateDisablesTheControls() throws {
        let (_, view) = makeInspector()
        let sections = [ParameterSection(title: nil, description: nil, when: nil, fields: [field("heading", value: .string("Hi"))])]
        var next = state(families: [family()], sections: sections, values: [:])
        view.apply(InspectorForm(next))
        let text = try XCTUnwrap(allSubviews(of: view).compactMap { $0 as? NSTextField }.first { $0.isEditable })
        XCTAssertTrue(text.isEnabled)
        next = InspectorState(spreadId: next.spreadId, page: nil, title: next.title, readOnly: true,
                              familyChoices: next.familyChoices, sections: next.sections, values: next.values)
        view.apply(InspectorForm(next))
        XCTAssertFalse(text.isEnabled)
        XCTAssertFalse(try XCTUnwrap(allSubviews(of: view).compactMap { $0 as? NSSegmentedControl }.first).isEnabled)
    }

    // MARK: Helpers

    /// The identity of the first input control the form built (a field, a segmented control, a switch), to
    /// tell a rebuild from an in-place refresh.
    private func controlStackIdentity(of view: NSView) -> ObjectIdentifier? {
        allSubviews(of: view).first { ($0 as? NSTextField)?.isEditable ?? ($0 is NSControl) }.map(ObjectIdentifier.init)
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + allSubviews(of: $0) }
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
