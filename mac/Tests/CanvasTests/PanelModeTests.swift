import AppKit
import XCTest
@testable import ImageFlowCanvas

final class PanelModeTests: XCTestCase {
    /// A divider drag passes through the modes like Electron's `draggedMode`.
    func testDraggingSnapsThroughTheModes() {
        let cases: [(CGFloat, PanelMode, CGFloat)] = [
            (300, .expanded, 300), (150, .expanded, 150), (112, .expanded, 150),
            (110, .compact, 72), (40, .compact, 72), (35, .hidden, 0), (0, .hidden, 0),
        ]
        for (extent, mode, snapped) in cases {
            let result = PanelMode.dragged(extent: extent, minimum: 150)
            XCTAssertEqual(result.mode, mode, "extent \(extent)")
            XCTAssertEqual(result.extent, snapped, "extent \(extent)")
        }
    }

    func testMeasuredExtentNamesTheMode() {
        XCTAssertEqual(PanelMode.measured(0), .hidden)
        XCTAssertEqual(PanelMode.measured(72.4), .compact)
        XCTAssertEqual(PanelMode.measured(210), .expanded)
    }
}
