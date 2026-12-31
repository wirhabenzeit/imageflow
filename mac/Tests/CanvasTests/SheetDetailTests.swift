import Foundation
import ImageFlowUI
@testable import ImageFlowMacViews
import XCTest

final class SheetDetailTests: XCTestCase {
    private let item = SheetItem(url: URL(fileURLWithPath: "/sheet.png"), pixelSize: CGSize(width: 2400, height: 1200))
    private let frame = CGRect(x: 100, y: 1000, width: 1000, height: 500)

    private func need(_ visible: CGRect, _ pixelScale: CGFloat) -> SheetDetailNeed? {
        SheetDetailNeed(index: 0, item: item, frame: frame, visible: visible, pixelScale: pixelScale)
    }

    func testAPreviewDoesUntilItIsStretchedPlainly() {
        XCTAssertNil(need(frame, 2))
        XCTAssertNil(need(frame, 3), "1.25 times its pixels")
        XCTAssertNotNil(need(frame, 3.1))
        XCTAssertNil(need(CGRect(x: 100, y: 0, width: 1000, height: 900), 8), "Out of view")
        XCTAssertNil(SheetDetailNeed(index: 0, item: SheetItem(url: item.url, placeholderSize: item.pixelSize), frame: frame, visible: frame, pixelScale: 8), "It has no preview yet")
    }

    func testThePartIsWhatIsInViewWithSomeRoomInsideTheSheet() throws {
        let need = try XCTUnwrap(need(CGRect(x: 0, y: 1100, width: 600, height: 100), 8))
        XCTAssertEqual(need.pixelWidth, 8000)
        XCTAssertEqual(need.visible, CGRect(x: 0, y: 0.2, width: 0.5, height: 0.2))
        XCTAssertEqual(need.part.minX, 0, "Not past the edge")
        XCTAssertEqual(need.part.maxX, 0.55, accuracy: 1e-9)
        XCTAssertEqual(need.part.minY, 0.18, accuracy: 1e-9)
        XCTAssertEqual(need.part.maxY, 0.42, accuracy: 1e-9)
    }

    func testADetailServesShortScrollsButNoLargerZoomAndNoOtherPreview() throws {
        let space = CGColorSpaceCreateDeviceGray()
        let image = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: 0)?.makeImage())
        let first = try XCTUnwrap(need(CGRect(x: 400, y: 1100, width: 200, height: 100), 8))
        let detail = SheetDetail(itemID: item.id, part: first.part, pixelWidth: first.pixelWidth, image: image)
        XCTAssertFalse(first.isMet(by: nil))
        XCTAssertTrue(first.isMet(by: detail))
        XCTAssertEqual(need(CGRect(x: 415, y: 1095, width: 200, height: 100), 8)?.isMet(by: detail), true)
        XCTAssertEqual(need(CGRect(x: 450, y: 1100, width: 200, height: 100), 8)?.isMet(by: detail), false)
        XCTAssertEqual(need(CGRect(x: 425, y: 1110, width: 100, height: 50), 16)?.isMet(by: detail), false)
        XCTAssertTrue(first.isMetAhead(by: detail))
        XCTAssertEqual(need(CGRect(x: 415, y: 1095, width: 200, height: 100), 8)?.isMetAhead(by: detail), false, "Less than half of the room is left")
        XCTAssertFalse(first.isMet(by: SheetDetail(itemID: UUID(), part: first.part, pixelWidth: first.pixelWidth, image: image)))
    }
}
