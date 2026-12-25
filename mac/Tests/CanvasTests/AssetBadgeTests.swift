import AppKit
import XCTest
@testable import ImageFlowCanvas

@MainActor
final class AssetBadgeTests: XCTestCase {
    /// The marks that stand in for an app's icon lie in the middle of their badge: the light pixels, as fractions of its size.
    func testTheMarksAreInTheMiddle() throws {
        for provider in ["lightroom", "photos"] {
            let badge = AssetSourceBadge(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
            badge.drawsMarks = true
            badge.configure(provider: provider)
            let side = 128, bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = NSSize(width: 16, height: 16)
            badge.cacheDisplay(in: badge.bounds, to: bitmap)
            var lit: [(Int, Int)] = []
            for x in 0..<side { for y in 0..<side where (bitmap.colorAt(x: x, y: y)?.brightnessComponent ?? 0) > 0.6 { lit.append((x, y)) } }
            for places in [lit.map(\.0), lit.map(\.1)] {
                let low = Double(try XCTUnwrap(places.min())) / Double(side), high = Double(try XCTUnwrap(places.max())) / Double(side)
                XCTAssertEqual((low + high) / 2, 0.5, accuracy: 0.08, provider)
                XCTAssertGreaterThan(low, 0.05, provider)
                XCTAssertGreaterThan(high - low, 0.3, provider)
            }
        }
    }
}
