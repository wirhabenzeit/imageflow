#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowUI
import XCTest

/// The Book check's panel over the window of a book (mac/checks/book-check.mjs).
@MainActor
final class BookCheckAppTests: AppTestCase {
    func testThePanelShowsTheReportAndGoesThroughIt() async throws {
        let (_, book) = try await open(starterBook()), check = book.check
        XCTAssertFalse(check.isShown)
        try menus(book.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the report in the panel", within: 90) { check.isShown && book.jobs.report != nil && !book.jobs.checking }
        let panel = try XCTUnwrap(check.panel)
        XCTAssertTrue(panel.parent === book.bookWindow)
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.normal.rawValue)
        check.refresh()
        XCTAssertEqual(check.state.heading, book.jobs.rows.countsText, "The panel counts as the badge does")
        XCTAssertEqual(check.state.rows.count(.error) + check.state.rows.count(.warning), book.jobs.errorCount + book.jobs.warningCount)

        // The starter has photos that are too small for print.
        let stops = check.state.stops
        XCTAssertGreaterThan(stops.count, 1)
        check.state.step(forward: true)
        XCTAssertEqual(check.state.positionText, "1 of \(stops.count)")
        if let target = stops[0].target { try await wait(for: "the sheet of the first place") { book.sidebar.state?.ids[book.requested] == target } }

        let sheet = try XCTUnwrap(stops.compactMap(\.target).first)
        check.show(scope: sheet)
        XCTAssertTrue(["This spread", "This cover"].contains(check.state.heading))
        XCTAssertTrue(check.state.stops.allSatisfy { $0.target == sheet })
        XCTAssertEqual(check.state.positionText, "")
    }

    func testTheBadgeOpensAndClosesThePanel() async throws {
        let (document, book) = try await open(starterBook()), check = book.check
        book.goToSheet(2)
        check.toggle()
        let panel = try XCTUnwrap(check.panel)
        XCTAssertTrue(panel.isVisible)
        XCTAssertNil(check.state.scope, "The whole book, as no cover is selected")
        check.toggle()
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.parent)
        check.toggle()
        XCTAssertTrue(check.panel === panel, "It is the same one")
        try await close(document)
        XCTAssertFalse(panel.isVisible, "It goes with the book")
    }
}
#endif
