import AppKit
import ImageFlowBookCore
@testable import ImageFlowMacViews
@testable import ImageFlowUI
import XCTest

/// What the sidebar's tiles and the previews of the layout picker give back when the system runs short of memory.
@MainActor
final class SidebarCachePressureTests: XCTestCase {
    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func sheets(_ count: Int) throws -> [SheetItem] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image()).representation(using: .png, properties: [:]))
        return try (0..<count).map {
            let file = folder.appendingPathComponent("\($0).png")
            try png.write(to: file)
            return SheetItem(url: file)
        }
    }

    func testTheTilesUsedLastStayOnAWarningAndNoneWhenItIsCritical() async throws {
        let store = SidebarThumbnailStore(maxEntries: 4), sheets = try sheets(4)
        for sheet in sheets { await store.prepare(sheet) }
        XCTAssertNotNil(store.cachedImage(for: sheets[0].id), "used last")
        store.relieve(.warning)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [0, 3])
        store.relieve(.critical)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [])
        // A tile that comes into view later is read again.
        await store.prepare(sheets[1])
        XCTAssertNotNil(store.cachedImage(for: sheets[1].id))
    }

    func testAWarningAlsoCountsTheBytesOfTheTiles() async throws {
        let sheets = try sheets(4), first = SidebarThumbnailStore()
        await first.prepare(sheets[0])
        let decoded = try XCTUnwrap(first.cachedImage(for: sheets[0].id))
        let store = SidebarThumbnailStore(maxCost: 4 * decoded.bytesPerRow * decoded.height)
        for sheet in sheets { await store.prepare(sheet) }
        XCTAssertEqual(sheets.filter { store.cachedImage(for: $0.id) != nil }.count, 4)
        store.relieve(.warning)
        XCTAssertEqual(sheets.indices.filter { store.cachedImage(for: sheets[$0].id) != nil }, [2, 3])
    }

    func testTheLayoutPreviewsOfTheSpreadsUsedLastStayOnAWarningAndNoneWhenItIsCritical() throws {
        let cache = LayoutPreviewCache(capacity: 4), keys = ["a", "b", "c", "d"]
        for key in keys { cache.storeImages(["layout": try image()], for: key, isOwed: true) }
        XCTAssertNotNil(cache.cached(for: "a"), "used last")
        cache.relieve(.warning)
        XCTAssertEqual(keys.filter { cache.cached(for: $0) != nil }, ["a", "d"])
        XCTAssertEqual(keys.filter(cache.isOwed), ["a", "d"], "what is gone is drawn anew anyway")
        cache.relieve(.critical)
        XCTAssertEqual(keys.filter { cache.cached(for: $0) != nil }, [])
        XCTAssertEqual(keys.filter(cache.isOwed), [])
        cache.storeImages(["layout": try image()], for: "b")
        XCTAssertNotNil(cache.cached(for: "b"))
    }
}
