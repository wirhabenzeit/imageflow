import CoreGraphics
import XCTest
@testable import ImageFlowMacViews

/// Where the canvas puts its sheets.
final class SheetLayoutTests: XCTestCase {
    func testAGridLeavesNoGapForAHiddenSheet() {
        let (frames, height) = SheetLayout.frames(aspects: [2, 2, 4, 2], hidden: [0], columns: 2, width: 472)
        // Not even a rectangle that asks to be drawn.
        XCTAssertFalse(frames[0].intersects(CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        XCTAssertEqual(frames.dropFirst().map(\.origin), [CGPoint(x: 24, y: 30), CGPoint(x: 248, y: 30), CGPoint(x: 24, y: 160)])
        XCTAssertEqual(height, 290)
    }
}
