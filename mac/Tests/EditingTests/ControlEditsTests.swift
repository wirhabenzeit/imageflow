import XCTest
import ImageFlowBookCore
import ImageFlowEditing

final class ControlEditsTests: XCTestCase {
    func testTheSheetAnEditIsAbout() {
        let book = [".cover", "a", "b", "c"]
        XCTAssertNil(SheetSelection.afterEdit(from: book, to: [".cover", "b", "a", "c"]), "only moved")
        XCTAssertEqual(SheetSelection.afterEdit(from: book, to: [".cover", "a", "new", "b", "c"]), "new")
        XCTAssertEqual(SheetSelection.afterEdit(from: book, to: [".cover", "b", "c"]), "b", "the one that follows")
        XCTAssertEqual(SheetSelection.afterEdit(from: book, to: [".cover", "a", "b"]), "b", "none follows")
        XCTAssertNil(SheetSelection.afterEdit(from: ["a"], to: []))
        XCTAssertNil(SheetSelection.afterEdit(from: book, to: ["a", "b", "c"]), "the cover goes with the format")
    }
    func testTheSheetUndoIsAbout() {
        XCTAssertEqual(SheetSelection.afterStep(from: ["a", "c"], to: ["a", "b", "c"]), "b")
        XCTAssertEqual(SheetSelection.afterStep(from: ["a", "b", "c"], to: ["a", "c"]), "a", "the one before")
        XCTAssertEqual(SheetSelection.afterStep(from: ["a", "b"], to: ["b"]), "b")
        XCTAssertNil(SheetSelection.afterStep(from: ["a", "b"], to: ["b", "a"]))
    }

    func testTheNamesOfMarkedParameters() {
        func address(_ path: String) -> ParameterAddress? { ParameterAddress(path: path, sheet: "a", page: .left) }
        XCTAssertEqual(address("heading"), ParameterAddress(sheet: "a", page: .left, key: "heading"))
        XCTAssertEqual(address("document.size"), ParameterAddress(sheet: nil, key: "size"))
        XCTAssertEqual(address("boxes.days-k3f9a2bq.framed"), ParameterAddress(sheet: "a", page: .left, owner: .box("days-k3f9a2bq"), key: "framed"))
        XCTAssertEqual(address("elements.map.zoom"), ParameterAddress(sheet: "a", page: .left, owner: .element("map"), key: "zoom"))
        for path in ["", "boxes.hero", "layout.x", "boxes.a.b.c"] { XCTAssertNil(address(path), path) }
    }
}
