import AppKit
import XCTest
@testable import ImageFlowMacViews
@testable import ImageFlowUI

/// What the caches of decoded pictures give back when the system runs short of memory.
@MainActor
final class MemoryPressureTests: XCTestCase {
    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func files(_ count: Int) throws -> [URL] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image()).representation(using: .png, properties: [:]))
        return try (0..<count).map {
            let file = folder.appendingPathComponent("\($0).png")
            try png.write(to: file)
            return file
        }
    }

    private func key(_ id: UUID) -> SheetImageCache.Key { .init(itemID: id, bucket: 256) }

    func testAWarningLeavesTheSheetsThatACanvasOrAnAnimationHolds() throws {
        let cache = SheetImageCache(), shown = UUID(), pinned = UUID(), other = UUID()
        cache.retain(itemIDs: [shown], owner: ObjectIdentifier(self))
        cache.addPins([pinned])
        for id in [shown, pinned, other] { cache.store(try image(), for: key(id)) }
        cache.relieve(.warning)
        XCTAssertNotNil(cache.image(for: key(shown)))
        XCTAssertNotNil(cache.image(for: key(pinned)))
        XCTAssertNil(cache.image(for: key(other)))
    }

    /// The canvas does not say again which sheets it shows before it asks for them: they have to be kept once they are decoded.
    func testCriticalPressureEmptiesTheSheetsAndThoseOnShowComeBack() async throws {
        let cache = SheetImageCache(), item = SheetItem(url: try files(1)[0]), pinned = UUID()
        cache.retain(itemIDs: [item.id], owner: ObjectIdentifier(self))
        cache.addPins([pinned])
        for id in [item.id, pinned] { cache.store(try image(), for: key(id)) }
        cache.relieve(.critical)
        XCTAssertNil(cache.image(for: key(item.id)))
        XCTAssertNil(cache.image(for: key(pinned)))
        XCTAssertEqual(cache.pinnedItemIDs, [pinned])
        await withCheckedContinuation { done in
            XCTAssertNil(cache.request(item: item, bucket: 256) { done.resume() })
        }
        XCTAssertNotNil(cache.image(for: key(item.id)))
    }

    func testThumbnailsGoByAgeOnAWarningAndAllOfThemWhenItIsCritical() async throws {
        let cache = AssetThumbnailCache(maxEntries: 4), paths = try files(4).map(\.path)
        for path in paths { await withCheckedContinuation { done in _ = cache.request(path: path) { _ in done.resume() } } }
        XCTAssertNotNil(cache.cachedImage(for: paths[0]), "used last")
        cache.relieve(.warning)
        XCTAssertEqual(paths.filter { cache.cachedImage(for: $0) != nil }, [paths[0], paths[3]])
        cache.relieve(.critical)
        XCTAssertEqual(paths.filter { cache.cachedImage(for: $0) != nil }, [])
    }
}
