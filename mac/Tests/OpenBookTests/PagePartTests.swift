import CoreGraphics
@testable import ImageFlowOpenBook
import XCTest

final class PagePartTests: XCTestCase {
    private let sheet = CGRect(x: 0, y: 0, width: 1200, height: 520.5)

    /// A frame as the page would paint it: gray, with the marks.
    private func frame(_ part: PagePart, _ color: [Int]) -> [UInt8] {
        var bytes = [UInt8](repeating: 100, count: part.width * part.height * 4)
        for mark in part.painted {
            for y in Int(mark.minY)..<min(part.height, Int(mark.maxY.rounded(.up))) { for x in Int(mark.minX)..<min(part.width, Int(mark.maxX.rounded(.up))) { for one in 0..<3 { bytes[(y * part.width + x) * 4 + 2 - one] = UInt8(color[one]) } } }
        }
        return bytes
    }
    private func isPlain(_ image: CGImage) throws -> Bool {
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        return data.allSatisfy { $0 == 100 }
    }

    func testAPartIsWholePixelsOfTheSheetAndItsFrameWholePoints() throws {
        for (width, scale) in [(1700.0, 2.0), (2623.4, 2), (5400, 1), (1301, 1), (2000, 2)] {
            for asked in [CGRect(x: 0.31, y: 0.2, width: 0.3, height: 0.2), CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 0.6, y: 0.7, width: 0.4, height: 0.3)] {
                let part = try XCTUnwrap(PagePart(asked, of: sheet, pixelWidth: width, deviceScale: scale)), what = "\(width) \(asked)"
                XCTAssertTrue(part.part.insetBy(dx: -1.1 / width, dy: -1.1 / width * 3).contains(asked), what)
                XCTAssertEqual(part.part.minX * width, (part.part.minX * width).rounded(), accuracy: 1e-6, what)
                XCTAssertEqual(part.width % Int(scale), 0, what)
                XCTAssertTrue(CGRect(x: 0, y: 0, width: part.width, height: part.height).contains(part.wanted), what)
                for (mark, painted) in zip(part.marks, part.painted) {
                    XCTAssertEqual(mark.minX * scale, (mark.minX * scale).rounded(), accuracy: 1e-6, "On whole device pixels")
                    XCTAssertGreaterThanOrEqual(painted.width, 3.999, what)
                    XCTAssertTrue(CGRect(x: -0.01, y: -0.01, width: Double(part.width) + 0.02, height: Double(part.height) + 0.02).contains(painted), what)
                }
                let color = PagePart.color(3), pixels = frame(part, color)
                XCTAssertTrue(part.isShown(pixels, width: part.width, height: part.height, color: color), what)
                XCTAssertFalse(part.isShown(pixels, width: part.width, height: part.height, color: PagePart.color(4)), "The part before")
                XCTAssertFalse(part.isShown(pixels, width: part.width, height: part.height - 2, color: color), "Another size")
                let image = try XCTUnwrap(part.image(pixels))
                XCTAssertEqual(CGSize(width: image.width, height: image.height), part.wanted.size)
                XCTAssertTrue(try isPlain(image), "No mark is left in the picture: \(what)")
            }
        }
    }

    /// The last row of pixels ends where the sheet does, or the part would never be enough at the bottom, and be drawn again without end.
    func testAPartUpToTheEdgeReachesItAtEveryWidth() throws {
        for sheet in [sheet, CGRect(x: 0, y: 0, width: 1733, height: 1181.3)] {
            for width in stride(from: 2500.0, to: 9000, by: 3.7) {
                let part = try XCTUnwrap(PagePart(CGRect(x: 0.8, y: 0.85, width: 0.2, height: 0.15), of: sheet, pixelWidth: width, deviceScale: 2)).part
                XCTAssertEqual(part.maxX, 1, accuracy: 1e-9, "\(width)")
                XCTAssertEqual(part.maxY, 1, accuracy: 1e-9, "\(width)")
            }
        }
    }

    func testAFrameWithOneMarkIsNotIt() throws {
        let part = try XCTUnwrap(PagePart(CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5), of: sheet, pixelWidth: 7000, deviceScale: 2)), color = PagePart.color(1)
        var pixels = frame(part, color)
        for at in pixels.count / 2..<pixels.count { pixels[at] = 100 }
        XCTAssertFalse(part.isShown(pixels, width: part.width, height: part.height, color: color))
    }

    func testThereIsNoPartWithoutRoom() {
        XCTAssertNil(PagePart(CGRect(x: 0, y: 0, width: 1, height: 1), of: sheet, pixelWidth: 14400, deviceScale: 2), "90 million pixels")
        XCTAssertNil(PagePart(CGRect(x: 1, y: 0, width: 0, height: 1), of: sheet, pixelWidth: 7000, deviceScale: 2))
        XCTAssertNil(PagePart(CGRect(x: 0, y: 0, width: 1, height: 1), of: CGRect(x: 0, y: 0, width: 5, height: 5), pixelWidth: 5, deviceScale: 1))
    }
}
