import XCTest
@testable import ImageFlowBookCore

/// How several spreads move together, and what the commands say about a selection. The fixed ends of a book with
/// facing pages are the hard part: a move can be refused one place up and allowed to the start.
final class SpreadSelectionTests: XCTestCase {
    private let rule = PositionRule(hasFacingPages: true, hasSingleEnds: true)
    private let opening = Sheet.Footprint(span: .page, sides: [.right]), body = Sheet.Footprint(span: .spread, sides: nil), closing = Sheet.Footprint(span: .page, sides: [.left])
    private var book: [Sheet.Footprint] { [opening, body, body, body, closing] }

    private func order(_ selected: Set<Int>, _ direction: SpreadDirection, in book: [Sheet.Footprint]? = nil) -> [Int]? {
        MoveSpreads.order(book ?? self.book, selected: selected, direction, rule)
    }
    private func actions(_ selected: String...) -> SheetList.Actions {
        SpreadSelections(ids: (0..<5).map { ExactString("s\($0)") }, footprints: book, rule: rule).actions(for: Set(selected))
    }

    func testASelectionKeepsItsOrderAndLeavesTheEndsInPlace() {
        XCTAssertEqual(order([1, 2], .down), [0, 3, 1, 2, 4])
        XCTAssertEqual(order([2, 3], .up), [0, 2, 3, 1, 4])
        XCTAssertEqual(order([2, 3], .start), [0, 2, 3, 1, 4])
        XCTAssertEqual(order([1, 2], .end), [0, 3, 1, 2, 4])
        XCTAssertNil(order([0, 1], .down))
        XCTAssertNil(order([3, 4], .up))
        XCTAssertNil(order([], .end))
    }

    func testSeparatedSpreadsGatherAtAnEndWhereOneStepIsNotPossible() {
        let can = actions("s1", "s3")
        XCTAssertEqual([can.up, can.down, can.start, can.end], [false, false, true, true])
        XCTAssertEqual(order([1, 3], .start), [0, 1, 3, 2, 4])
        XCTAssertEqual(order([1, 3], .end), [0, 2, 1, 3, 4])
    }

    func testAMoveToOneEndDoesNotFallBackToTheOther() {
        XCTAssertFalse(actions("s0", "s2").end)
        XCTAssertFalse(actions("s2", "s4").start)
        XCTAssertNil(order([0, 2], .end))
        XCTAssertNil(order([2, 4], .start))
        // With one spread that is not selected there is no place inside.
        XCTAssertNil(order([0, 2], .end, in: Array(book.prefix(3))))
        XCTAssertNil(order([0, 2], .start, in: Array(book.suffix(3))))
    }

    func testASelectionThatIsGoneOrFixedHasFewerCommands() {
        XCTAssertFalse(actions("s0", "s2").duplicate)
        XCTAssertTrue(actions("s0", "s2").delete)
        XCTAssertEqual(actions("s2", "missing"), .init())
        XCTAssertEqual(actions(), .init())
    }
}
