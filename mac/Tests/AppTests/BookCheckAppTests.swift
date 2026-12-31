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
        if let target = stops[0].target { try await wait(for: "the sheet of the first place") { book.workspace.sheets?.ids[book.requested] == target } }

        let sheet = try XCTUnwrap(stops.compactMap(\.target).first)
        check.show(scope: sheet)
        XCTAssertTrue(["This spread", "This cover"].contains(check.state.heading))
        XCTAssertTrue(check.state.stops.allSatisfy { $0.target == sheet })
        XCTAssertEqual(check.state.positionText, "")
    }

    /// Every page of a book is drawn with the names of its texts. One that is linked has no path in the book (docs/decisions/0019-book-format-8-source-locations.md).
    func testABookWithALinkedTextInABoxIsDrawnAndChecked() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), original = self.folder.appendingPathComponent("Vault note.md")
        try Data("We left early.\n".utf8).write(to: original)
        _ = try await document.editing.locate("markdown:notebook", at: original.path)
        try await save(document)
        XCTAssertNotNil(((try project(of: folder)["texts"] as? [String: Any])?["notebook"] as? [String: Any])?["linked"])
        try menus(book.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the report", within: 90) { book.jobs.report != nil && !book.jobs.checking }
        XCTAssertEqual(book.jobs.report?.state, "ready", book.jobs.findings.map(\.message).joined(separator: "\n"))
        XCTAssertFalse(book.jobs.findings.contains { $0.code == "text-source-missing" })
        let at = try XCTUnwrap(book.workspace.sheets?.ids.firstIndex(of: "notebook"))
        book.goToSheet(at)
        try await wait(for: "its sheet") { book.workspace.sheets?.ids[book.requested] == "notebook" && book.expectedEditorFrame(for: at) == book.editorContainer?.frame }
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
