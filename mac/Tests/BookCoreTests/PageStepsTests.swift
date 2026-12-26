import ImageFlowBookCore
import XCTest

final class PageStepsTests: XCTestCase {
    typealias Place = PageSteps.Place
    /// A cover, the opening page, two spreads and the closing page.
    private let book = PageSteps(halves: [[], [.right], [.left, .right], [.left, .right], [.left]])

    func testRightGoesFromPageToPageAndLeftTheSameWayBack() {
        var place = Place(sheet: 0), way: [Place] = []
        while let next = book.page(from: place, forward: true) { way.append(next); place = next }
        let there = [Place(sheet: 1, side: .right), Place(sheet: 2, side: .left), Place(sheet: 2, side: .right), Place(sheet: 3, side: .left), Place(sheet: 3, side: .right), Place(sheet: 4, side: .left)]
        XCTAssertEqual(way, there)
        var back: [Place] = []
        while let next = book.page(from: place, forward: false) { back.append(next); place = next }
        XCTAssertEqual(back, there.dropLast().reversed() + [Place(sheet: 0)])
    }
    func testAWholeSpreadHasItsNearPageFirst() {
        XCTAssertEqual(book.page(from: Place(sheet: 2), forward: true), Place(sheet: 2, side: .right))
        XCTAssertEqual(book.page(from: Place(sheet: 2), forward: false), Place(sheet: 1, side: .right))
    }
    func testUpAndDownGoFromSheetToSheet() {
        XCTAssertEqual(book.sheet(from: 2, down: true), Place(sheet: 3))
        XCTAssertNil(book.sheet(from: 0, down: false))
        XCTAssertNil(book.sheet(from: 4, down: true))
    }
    func testAnEndPageIsSelectedHoweverItWasReached() {
        XCTAssertEqual(book.side(of: 1, selected: .left), .right)
        XCTAssertNil(book.side(of: 0, selected: .left))
        XCTAssertEqual(book.side(of: 2, selected: .right), .right)
    }
}
