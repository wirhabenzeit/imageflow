import XCTest
@testable import ImageFlowDocument

final class SheetNamesTests: XCTestCase {
    private func row(_ id: String, _ layout: String, _ label: String? = nil) -> SheetNames.Row { .init(id: id, layout: layout, label: label ?? "The " + layout) }

    func testALabelNamesASheetUntilItsTemplateHasANameForIt() {
        var names = SheetNames()
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "photo")], revision: "1"), ["The month", "The photo"])
        XCTAssertTrue(names.take(["a": "January", "b": "The photo"], revision: "1"))
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "photo")], revision: "1"), ["January", "The photo"])
        XCTAssertFalse(names.take(["a": "January", "b": "The photo"], revision: "1"), "nothing new")
    }

    func testASheetKeepsItsNameWhereverItGoesAndLosesItWithItsLayout() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month"), row("b", "month")], revision: "1")
        _ = names.take(["a": "January", "b": "February"], revision: "1")
        XCTAssertEqual(names.names(of: [row("b", "month"), row("new", "month"), row("a", "photo")], revision: "2"), ["February", "The month", "The photo"])
        // Undo brings back the layout, and a sheet that was gone.
        XCTAssertEqual(names.names(of: [row("a", "month")], revision: "3"), ["January"])
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "4"), ["January", "February"])
    }

    func testTheLayoutOfTheRightPageCountsToo() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month", "Month / Photo")], revision: "1")
        _ = names.take(["a": "January"], revision: "1")
        XCTAssertEqual(names.names(of: [row("a", "month", "Month / Text")], revision: "2"), ["Month / Text"])
    }

    /// The names of an older book would go with layouts that the sheets have no more, those of a newer one with layouts that they do not have yet.
    func testNamesCountOnlyForTheBookTheyAreOf() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "photo")], revision: "2")
        XCTAssertFalse(names.take(["a": "January"], revision: "1"))
        XCTAssertFalse(names.take(["a": "March"], revision: "3"))
        XCTAssertEqual(names.names(of: [row("a", "month")], revision: "3"), ["March"])
    }

    func testASheetThatCouldNotBeNamedKeepsItsNameWhileTheOthersGetTheirs() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month"), row("b", "month")], revision: "1")
        XCTAssertTrue(names.take(["b": "February"], revision: "1"))
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "2"), ["The month", "February"])
        XCTAssertTrue(names.take(["a": "January"], revision: "2"))
        XCTAssertEqual(names.names(of: [row("a", "month"), row("b", "month")], revision: "3"), ["January", "February"])
    }

    /// Names that come before the list, and two edits whose names came as one.
    func testNamesWaitForTheListOfTheirBook() {
        var names = SheetNames()
        _ = names.names(of: [row("a", "month")], revision: "1")
        XCTAssertFalse(names.take(["a": "March"], revision: "3"))
        XCTAssertEqual(names.names(of: [row("a", "month")], revision: "2"), ["The month"])
        XCTAssertEqual(names.names(of: [row("a", "month")], revision: "3"), ["March"])
    }
}
