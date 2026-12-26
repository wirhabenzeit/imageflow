import CoreGraphics
import XCTest
@testable import ImageFlowCanvas

/// Where the canvas puts its sheets.
final class SheetLayoutTests: XCTestCase {
    func testOneColumnTakesTheWidth() {
        let (frames, height) = SheetLayout.frames(aspects: [2, 4], width: 448)
        XCTAssertEqual(frames, [CGRect(x: 24, y: 30, width: 400, height: 200), CGRect(x: 24, y: 260, width: 400, height: 100)])
        XCTAssertEqual(height, 390)
    }

    func testARowOfAGridIsTopAlignedAndAsHighAsItsHighestSheet() {
        let (frames, height) = SheetLayout.frames(aspects: [2, 4, 2], columns: 2, width: 472)
        XCTAssertEqual(frames.map(\.origin), [CGPoint(x: 24, y: 30), CGPoint(x: 248, y: 30), CGPoint(x: 24, y: 160)])
        XCTAssertEqual(frames.map(\.height), [100, 50, 100])
        XCTAssertEqual(height, 290)
    }

    func testAHiddenSheetHasNoPlaceAndLeavesNoGap() {
        let (frames, height) = SheetLayout.frames(aspects: [2, 2, 2], hidden: [0], columns: 2, width: 472)
        XCTAssertEqual(frames[0].size, .zero)
        XCTAssertFalse(frames[0].intersects(CGRect(x: 0, y: 0, width: 1000, height: 1000)))
        XCTAssertEqual(frames[1].origin, CGPoint(x: 24, y: 30))
        XCTAssertEqual(frames[2].origin, CGPoint(x: 248, y: 30))
        XCTAssertEqual(height, 160)
    }

    /// An editor over a sheet covers it exactly only at whole numbers.
    func testAGridForAnEditorStandsOnWholeNumbers() {
        for frame in SheetLayout.frames(aspects: [1.9, 1.9, 1.9, 1.9], columns: 3, width: 1001, integral: true).frames {
            XCTAssertEqual(frame, frame.integral)
        }
    }
}
