import XCTest
@testable import ImageFlowAppSupport

final class SheetNamesTests: XCTestCase {
    private func row(_ id: String, _ layout: String, _ label: String? = nil) -> SheetNames.Row { .init(id: id, layout: layout, label: label ?? "The " + layout) }

    func testASheetKeepsItsNameWhereverItGoesAndLosesItWithItsLayout() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month"), row("b", "month")], revision: "1")
        _ = names.take(["a": "January", "b": "February"], revision: "1")
        XCTAssertEqual(names.names(of: [row("b", "month"), row("new", "month"), row("a", "photo")], revision: "2"), ["February", "The month", "The photo"])
        // Undo brings back the layout, and a sheet that was gone.
        XCTAssertEqual(names.names(of: [row("a", "month")], revision: "3"), ["January"])
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "4"), ["January", "February"])
    }

    func testASheetThatCouldNotBeNamedKeepsItsNameWhileTheOthersGetTheirs() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month"), row("b", "month")], revision: "1")
        XCTAssertTrue(names.take(["b": "February"], revision: "1"))
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "2"), ["The month", "February"])
        XCTAssertTrue(names.take(["a": "January"], revision: "2"))
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "3"), ["January", "February"])
    }
}
