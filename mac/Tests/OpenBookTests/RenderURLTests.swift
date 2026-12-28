import ImageFlowOpenBook
import XCTest

/// Which book and which spread an address of the pages names.
final class RenderURLTests: XCTestCase {
    func testRevisionOfARenderAddress() {
        XCTAssertEqual(RenderURL.revision("https://render.example/render/abc?view=sheet&spread=xyz"), "abc")
        XCTAssertEqual(RenderURL.revision("https://render.example/render/abc/pages/16"), "abc")
        XCTAssertNil(RenderURL.revision("https://editor.example/editor/"), "the editor is no render address")
        XCTAssertNil(RenderURL.revision("/render/"), "an address without a revision names no book")
    }

    func testSpreadOfAnAddress() {
        XCTAssertEqual(RenderURL.spread("https://render.example/render/abc?view=sheet&spread=xyz"), "xyz")
        XCTAssertEqual(RenderURL.spread("https://render.example/render/abc?spread=a%2Bb"), "a+b", "a plus sign is decoded")
        XCTAssertNil(RenderURL.spread("https://render.example/render/abc?view=sheet"))
    }
}
