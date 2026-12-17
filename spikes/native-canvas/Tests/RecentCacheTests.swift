import XCTest
import CoreGraphics
@testable import NativeCanvas

final class RecentCacheTests: XCTestCase {
    private func makeImage(width: Int = 16, height: Int = 16) -> CGImage {
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    private func makeKey(bucket: Int = 256) -> SheetImageCache.Key {
        SheetImageCache.Key(itemID: UUID(), bucket: bucket)
    }

    func testDefaultBehaviorEvictsOnRetainAndEntryCap() {
        let image = makeImage()
        let retainCache = SheetImageCache(recentPreviewsEnabled: false)
        let kept = makeKey()
        let other = makeKey()
        retainCache.store(image, for: kept)
        retainCache.store(image, for: other)
        retainCache.retain(itemIDs: [kept.itemID])
        XCTAssertNotNil(retainCache.image(for: kept))
        XCTAssertNil(retainCache.image(for: other))

        let cache = SheetImageCache(recentPreviewsEnabled: false, maxEntries: 3)
        let keys = (0..<4).map { _ in makeKey() }
        for key in keys {
            cache.store(image, for: key)
        }
        XCTAssertNil(cache.image(for: keys[0]))
        XCTAssertNotNil(cache.image(for: keys[1]))
        XCTAssertNotNil(cache.image(for: keys[2]))
        XCTAssertNotNil(cache.image(for: keys[3]))
    }

    func testRecentCacheRetainsExtraPreviewsAcrossRetain() {
        let image = makeImage()
        let cache = SheetImageCache(
            recentPreviewsEnabled: true,
            maxEntries: 1,
            maxRecentEntries: 2,
            maxRecentBytes: .max
        )
        let keys = (0..<3).map { _ in makeKey() }
        for key in keys {
            cache.store(image, for: key)
        }
        // All three are recent; the count bound evicts the oldest one.
        XCTAssertNil(cache.image(for: keys[0]))
        XCTAssertNotNil(cache.image(for: keys[1]))
        XCTAssertNotNil(cache.image(for: keys[2]))

        // Calling retain for a different visible sheet no longer evicts the
        // recently used previews within the recent bounds.
        cache.retain(itemIDs: [makeKey().itemID])
        XCTAssertNotNil(cache.image(for: keys[1]))
        XCTAssertNotNil(cache.image(for: keys[2]))
    }

    func testRecentCachePrioritizesRetainedPreviewsOverRecentPool() {
        let image = makeImage()
        let cache = SheetImageCache(
            recentPreviewsEnabled: true,
            maxEntries: 1,
            maxRecentEntries: 2,
            maxRecentBytes: .max
        )
        let priority = makeKey()
        let recent = (0..<3).map { _ in makeKey() }
        cache.store(image, for: priority)
        cache.retain(itemIDs: [priority.itemID])
        for key in recent {
            cache.store(image, for: key)
        }
        XCTAssertNotNil(cache.image(for: priority))
        XCTAssertNil(cache.image(for: recent[0]))
        XCTAssertNotNil(cache.image(for: recent[1]))
        XCTAssertNotNil(cache.image(for: recent[2]))
    }

    func testRecentCacheDemotesFormerPriorityPreviewsIntoRecentPool() {
        let image = makeImage()
        let cache = SheetImageCache(
            recentPreviewsEnabled: true,
            maxEntries: 2,
            maxRecentEntries: 4,
            maxRecentBytes: .max
        )
        let first = makeKey()
        let second = makeKey()
        cache.store(image, for: first)
        cache.store(image, for: second)
        cache.retain(itemIDs: [first.itemID, second.itemID])
        cache.retain(itemIDs: [makeKey().itemID])
        XCTAssertNotNil(cache.image(for: first))
        XCTAssertNotNil(cache.image(for: second))
    }

    func testRecentCacheEnforcesByteBoundWithoutEvictingPriority() {
        let image = makeImage()
        let cost = image.bytesPerRow * image.height
        let cache = SheetImageCache(
            recentPreviewsEnabled: true,
            maxEntries: 2,
            maxRecentEntries: 100,
            maxRecentBytes: cost * 2
        )
        let priority = makeKey()
        let recent = (0..<3).map { _ in makeKey() }
        cache.store(image, for: priority)
        cache.retain(itemIDs: [priority.itemID])
        for key in recent {
            cache.store(image, for: key)
        }
        XCTAssertNotNil(cache.image(for: priority))
        XCTAssertNil(cache.image(for: recent[0]))
        XCTAssertNotNil(cache.image(for: recent[1]))
        XCTAssertNotNil(cache.image(for: recent[2]))
    }
}
