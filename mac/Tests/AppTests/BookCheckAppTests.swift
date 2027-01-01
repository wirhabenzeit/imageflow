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

/// What is being typed while the book is checked: a check by itself leaves it alone, and one that the user asks for has it.
@MainActor
final class CheckWhileTypingAppTests: DrawnBookTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "notebook", "weather"] }

    /// A book that has been checked, and is about to be again as it has another title. Its notebook is in the Inspector.
    private func changed() async throws -> (document: BookDocument, book: BookWindowController) {
        let (document, book) = try await open(starterBook())
        try await drawn(book)
        try await select("notebook", in: book)
        try await wait(for: "the first check", within: 90) { book.jobs.report != nil && !book.jobs.checking }
        let isEdited = await book.editing.retitle("Another title")
        XCTAssertTrue(isEdited)
        return (document, book)
    }
    private func number(_ document: BookDocument) async -> Int { await document.session.current.number }
    private func checkedByItself(_ book: BookWindowController) async throws {
        try await wait(for: "a check by itself", within: 60) { book.jobs.checking }
        try await wait(for: "its end", within: 90) { !book.jobs.checking }
        XCTAssertEqual(book.jobs.report?.state, "ready")
    }
    /// The heading of the notebook as the book has it.
    private func heading(_ document: BookDocument) async throws -> String? {
        let contents = await document.session.current.snapshot.project, project = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let notebook = (project["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == "notebook" }
        return ((((notebook?["pages"] as? [String: Any])?["left"] as? [String: Any])?["params"] as? [String: Any])?["heading"]) as? String
    }

    func testACheckByItselfLeavesAFieldOfTheInspectorAndOneThatIsAskedForEntersIt() async throws {
        let (document, book) = try await changed(), form = book.inspector.sections.parameters, before = await number(document)
        XCTAssertTrue(form.beginTyping(key: "heading", text: " typed"))
        let typed = try XCTUnwrap(book.inspector.uncommittedParameter?.value)
        try await wait(for: "the field has the keys") { book.bookWindow.firstResponder is NSTextView }
        let focus = book.bookWindow.firstResponder
        try await checkedByItself(book)
        XCTAssertEqual(book.inspector.uncommittedParameter?.value, typed)
        XCTAssertTrue(book.bookWindow.firstResponder === focus)
        let after = await number(document)
        XCTAssertEqual(after, before, "Nothing was entered")

        // Entered by the user, it is an edit like any other, and checked.
        book.inspector.commitPending()
        try await wait(for: "it is in the book") { try await self.heading(document) == "From the notebook typed" }
        try await checkedByItself(book)

        XCTAssertTrue(form.beginTyping(key: "heading", text: " again"))
        try menus(book.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the check has it", within: 90) { try await self.heading(document) == "From the notebook typed again" && !book.jobs.checking }
        XCTAssertNil(book.inspector.uncommittedNotice)
    }

    /// As the search of the assets is: nothing of it goes into the book, and a word may be half composed in it.
    func testACheckByItselfLeavesAFieldThatIsNoneOfTheBooks() async throws {
        let (document, book) = try await changed(), window = book.bookWindow, field = NSTextField(string: ""), before = await number(document)
        window.contentView?.addSubview(field)
        defer { field.removeFromSuperview() }
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("boats ", replacementRange: editor.selectedRange())
        editor.setMarkedText("ni", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let selection = editor.selectedRange()
        try await checkedByItself(book)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertEqual([editor.string, NSStringFromRange(editor.selectedRange()), NSStringFromRange(editor.markedRange())], ["boats ni", NSStringFromRange(selection), "{6, 2}"])
        let after = await number(document)
        XCTAssertEqual(after, before)
    }
}
#endif
