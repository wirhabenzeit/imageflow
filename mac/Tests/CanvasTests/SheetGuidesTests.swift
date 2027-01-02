import AppKit
import XCTest
@testable import ImageFlowMacViews

@MainActor
final class SheetGuidesTests: XCTestCase {
    /// The colours of the guides mean something in print, so Increase Contrast keeps them, and sets them off from a picture of the same colour.
    func testAGuideIsSeenOnAPictureOfItsColourWithIncreaseContrast() throws {
        let view = SheetGuidesView(frame: NSRect(x: 0, y: 0, width: 100, height: 100)), window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        for kind in [SheetGuide.Kind.trim, .safe, .fold] {
            view.guides = [SheetGuide(kind: kind, rect: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))]
            for scale in [1, 2] {
                for isIncreased in [false, true] {
                    view.increasesContrast = isIncreased
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100 * scale, pixelsHigh: 100 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0))
                    bitmap.size = view.bounds.size
                    view.cacheDisplay(in: view.bounds, to: bitmap)
                    // Across the left line, where the dashes of the safe area are, too. On a 1x display a 1pt stroke on an integer coordinate splits 50/50 across two pixels.
                    let colors = (17 * scale ..< 24 * scale).flatMap { x in (30 * scale ..< 50 * scale).compactMap { bitmap.colorAt(x: x, y: $0) } }.filter { $0.alphaComponent > 0.4 }
                    let white = colors.filter { min($0.redComponent, $0.greenComponent, $0.blueComponent) > 0.9 }
                    XCTAssertEqual(!white.isEmpty, isIncreased, "\(kind) at \(scale)x")
                    XCTAssertTrue(colors.contains { max($0.redComponent, $0.greenComponent) - min($0.redComponent, $0.greenComponent) > 0.3 }, "\(kind) has its colour at \(scale)x")
                }
            }
        }
    }
}
