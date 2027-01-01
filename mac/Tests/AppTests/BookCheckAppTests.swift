#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
@testable import ImageFlowOpenBook
import ImageFlowUI
import PDFKit
import XCTest

/// The Book check's panel over the window of a book (mac/checks/book-check.mjs).
@MainActor
final class BookCheckAppTests: AppTestCase {
    func testThePanelShowsTheReportAndGoesThroughIt() async throws {
        let (_, book) = try await open(starterBook()), check = book.check
        XCTAssertFalse(check.isShown)
        try menus(book.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the report in the panel", within: 90) { check.isShown && book.editing.checks.report != nil && !book.editing.checks.checking }
        let panel = try XCTUnwrap(check.panel)
        XCTAssertTrue(panel.parent === book.bookWindow)
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.normal.rawValue)
        check.refresh()
        XCTAssertEqual(check.state.heading, book.editing.checks.rows.countsText, "The panel counts as the badge does")
        XCTAssertEqual(check.state.rows.count(.error) + check.state.rows.count(.warning), book.editing.checks.errorCount + book.editing.checks.warningCount)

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
        try await wait(for: "the report", within: 90) { book.editing.checks.report != nil && !book.editing.checks.checking }
        XCTAssertEqual(book.editing.checks.report?.state, "ready", book.editing.checks.findings.map(\.message).joined(separator: "\n"))
        XCTAssertFalse(book.editing.checks.findings.contains { $0.code == "text-source-missing" })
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
        try await wait(for: "the first check", within: 90) { book.editing.checks.report != nil && !book.editing.checks.checking }
        let isEdited = await book.editing.retitle("Another title")
        XCTAssertTrue(isEdited)
        return (document, book)
    }
    private func number(_ document: BookDocument) async -> Int { await document.session.current.number }
    private func checkedByItself(_ book: BookWindowController) async throws {
        try await wait(for: "a check by itself", within: 60) { book.editing.checks.checking }
        try await wait(for: "its end", within: 90) { !book.editing.checks.checking }
        XCTAssertEqual(book.editing.checks.report?.state, "ready")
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
        try await wait(for: "the check has it", within: 90) { try await self.heading(document) == "From the notebook typed again" && !book.editing.checks.checking }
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

/// Two windows of one book: it is checked and exported once for both, and each has its own panel, selection and questions.
@MainActor
final class TwoWindowJobsAppTests: DrawnBookTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "notebook", "weather"] }

    /// Both are drawn, and the book has been checked once.
    private func two() async throws -> (document: BookDocument, one: BookWindowController, other: BookWindowController) {
        let (document, one) = try await open(starterBook())
        try await drawn(one)
        let other = try XCTUnwrap(document.makeWindow())
        other.showWindow(nil)
        try await drawn(other)
        try await wait(for: "the first check", within: 90) { document.editing.checks.report != nil && !document.editing.checks.checking }
        XCTAssertEqual(document.editing.checks.made, 1, "A window more is no reason for a check")
        return (document, one, other)
    }
    /// The book stays open in the other one.
    private func closeWindow(_ window: BookWindowController, of document: BookDocument) async throws {
        window.bookWindow.performClose(nil)
        try await wait(for: "one window") { document.books.count == 1 }
    }
    private func retitle(_ document: BookDocument, _ title: String) async {
        let isEdited = await document.editing.retitle(title)
        XCTAssertTrue(isEdited)
    }

    func testOneCheckIsShownInBothWindowsAndEachHasItsOwnPanel() async throws {
        let (document, one, other) = try await two(), checks = document.editing.checks
        XCTAssertNotNil(one.checkBadge)
        XCTAssertEqual(one.checkBadge, other.checkBadge)
        await retitle(document, "Another title")
        try await wait(for: "the check of the edit", within: 60) { checks.made == 2 && !checks.checking }
        XCTAssertEqual(one.checkBadge, other.checkBadge)

        // Each panel has its own scope and place, and its window goes where it says.
        try menus(one.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the check that was asked for", within: 60) { checks.made == 3 && !checks.checking }
        XCTAssertTrue(one.check.isShown)
        XCTAssertFalse(other.check.isShown)
        let sheet = try XCTUnwrap(one.check.state.stops.compactMap(\.target).first { $0 != other.workspace.requestedSheetID }), elsewhere = other.workspace.requestedSheetID
        other.check.show(scope: sheet)
        try await wait(for: "both panels") { one.check.state.rows == checks.rows && other.check.state.stops.allSatisfy { $0.target == sheet } && !other.check.state.stops.isEmpty }
        XCTAssertNil(one.check.state.scope)
        one.check.state.onGo(try XCTUnwrap(one.check.state.stops.first { $0.target == sheet }))
        try await wait(for: "its sheet") { one.workspace.requestedSheetID == sheet }
        XCTAssertEqual(other.workspace.requestedSheetID, elsewhere)

        // Asked for in both at once, it is made once.
        one.jobs.runCheck()
        other.jobs.runCheck()
        XCTAssertTrue(one.checkBadge?.isChecking == true && other.checkBadge?.isChecking == true)
        try await wait(for: "the check of both", within: 60) { !checks.checking }
        XCTAssertEqual(checks.made, 4)

        // The window where it was asked for goes, and the other one gets the report.
        other.jobs.runCheck()
        try await wait(for: "a check", within: 60) { checks.made == 5 }
        try await closeWindow(other, of: document)
        XCTAssertFalse(other.check.isShown)
        XCTAssertTrue(one.check.isShown)
        try await wait(for: "its end", within: 60) { !checks.checking }
        XCTAssertEqual(checks.made, 5)
        await retitle(document, "A third title")
        try await wait(for: "the check of the edit, for the window that is left", within: 60) { checks.made == 6 && !checks.checking }
    }

    func testWhatIsTypedInTheOtherWindowWaitsForNoCheckAndIsInTheOneThatIsAskedFor() async throws {
        let (document, one, other) = try await two(), checks = document.editing.checks
        // A photo that is open on the page of the other window holds the check back. An edit ends what is open there, so that is opened after it.
        try await select("title", in: other)
        await retitle(document, "Another title")
        func page(_ script: String) async throws { _ = try await other.engine.evaluate(XCTUnwrap(other.browser), "String(\(script))") }
        try await page("void window.__imageflowSheetTest.select({ type: 'photo', id: 'hero' })")
        try await wait(for: "the photo is open there") { other.editorBridge.isEditingInPage }
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(checks.made, 1)
        XCTAssertTrue(other.editorBridge.isEditingInPage)
        try await page("window.__imageflowEditBar.action({ name: 'done' }).ok")
        try await wait(for: "the check, once that is over", within: 30) { checks.made == 2 && !checks.checking }

        // A field of its Inspector does not, and keeps the keys and what is in it.
        try await select("notebook", in: other)
        let form = other.inspector.sections.parameters
        XCTAssertTrue(form.beginTyping(key: "heading", text: " typed"))
        let typed = try XCTUnwrap(other.inspector.uncommittedParameter?.value)
        await retitle(document, "A third title")
        try await wait(for: "a check by itself", within: 60) { checks.made == 3 && !checks.checking }
        XCTAssertEqual(other.inspector.uncommittedParameter?.value, typed)

        // The one that is asked for in this window has it, and the other stays where it is.
        try menus(one.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the check", within: 90) { checks.made == 4 && !checks.checking }
        XCTAssertNil(other.inspector.uncommittedNotice)
        let contents = await document.session.current.snapshot.project
        XCTAssertTrue(String(decoding: contents, as: UTF8.self).contains("From the notebook typed"))
        XCTAssertEqual(other.workspace.requestedSheetID, "notebook")
        XCTAssertFalse(other.check.isShown)
        // What was entered for it is checked with it, and not once more.
        try await drawn(other)
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(checks.made, 4)
        try await closeWindow(other, of: document)
    }

    func testAnExportIsShownInBothWindowsAndEndsInTheOneThatAskedForIt() async throws {
        let (document, one, other) = try await two(), exports = document.editing.exports, place = folder.appendingPathComponent("print.pdf")
        try await select("notebook", in: other)
        XCTAssertTrue(other.inspector.sections.parameters.beginTyping(key: "heading", text: " Zanzibar"))
        try await wait(for: "a book that can be exported") { one.jobs.canExport(cover: false) }
        one.jobs.export(to: place)
        XCTAssertTrue(one.isExporting && other.isExporting, "Both can cancel it")
        XCTAssertFalse(other.jobs.canExport(cover: false), "One at a time")
        other.jobs.export(to: folder.appendingPathComponent("second.pdf"))
        XCTAssertEqual([one.jobs.exporting, other.jobs.exporting], [true, false])
        try await wait(for: "the pages are drawn", within: 60) { exports.progress?.text == "Rendering spreads…" }
        XCTAssertEqual(one.activeTask, other.activeTask)
        XCTAssertTrue(document.isUserAtWork, "No version of another Mac comes in meanwhile")
        // The window that did not ask for it goes without a question, and takes nothing along.
        try await closeWindow(other, of: document)
        try await wait(for: "the end of the export", within: 180) { !one.jobs.exporting }
        XCTAssertEqual(one.jobs.lastOutcome, "saved:" + place.path)
        XCTAssertEqual(other.jobs.lastOutcome, "")
        XCTAssertTrue(PDFDocument(url: place)?.string?.contains("Zanzibar") == true, "It was typed in the other window")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("second.pdf").path))
        XCTAssertFalse(exports.isRunning)
        XCTAssertFalse(document.isUserAtWork)
    }

    /// Whoever cancels it, and wherever it is by then, what is typed in the other window stays there, and keeps the keys.
    func testACancelledExportLeavesTheOtherWindowAlone() async throws {
        let (document, one, other) = try await two(), exports = document.editing.exports, place = folder.appendingPathComponent("print.pdf")
        try await select("notebook", in: other)
        XCTAssertTrue(other.inspector.sections.parameters.beginTyping(key: "heading", text: " Zanzibar"))
        try await wait(for: "the field has the keys") { other.bookWindow.firstResponder is NSTextView }
        let typed = try XCTUnwrap(other.inspector.uncommittedParameter?.value), keys = other.bookWindow.firstResponder
        func assertAlone(_ line: UInt = #line) async {
            XCTAssertEqual(other.inspector.uncommittedParameter?.value, typed, line: line)
            XCTAssertTrue(other.bookWindow.firstResponder === keys, line: line)
            let contents = await document.session.current.snapshot.project
            XCTAssertFalse(String(decoding: contents, as: UTF8.self).contains("Zanzibar"), line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), line: line)
        }

        // Just as the windows are about to enter what they hold.
        let settle = try XCTUnwrap(document.editing.settleWindows)
        document.editing.settleWindows = {
            exports.cancel()
            try await settle()
        }
        one.jobs.export(to: place)
        try await wait(for: "its end") { !exports.isRunning }
        XCTAssertEqual(one.jobs.lastOutcome, "cancelled")
        await assertAlone()
        document.editing.settleWindows = settle

        // The window that asked is closed while the export waits for the sync.
        var resume: CheckedContinuation<Void, Never>?
        exports.willBegin = { await withCheckedContinuation { resume = $0 } }
        one.jobs.export(to: place)
        try await wait(for: "the wait for the sync") { resume != nil }
        one.bookWindow.performClose(nil)
        try await wait(for: "the question") { one.bookWindow.attachedSheet != nil }
        one.bookWindow.endSheet(try XCTUnwrap(one.bookWindow.attachedSheet), returnCode: .alertFirstButtonReturn)
        try await wait(for: "one window") { document.books.count == 1 }
        resume?.resume()
        try await wait(for: "its end") { !exports.isRunning }
        await assertAlone()
    }

    /// The bar in the Dock is of all that runs: a job of the book is in it once, until it has ended.
    func testAJobOfTheBookIsInTheDockOnceForAllItsWindows() async throws {
        let (document, _, other) = try await two(), job = document.editing.copyProgress
        XCTAssertNil(DockProgress.share)
        DockProgress.show("another job", (3, 4))
        defer { DockProgress.show("another job", nil) }
        job.now = (1, 4, .copying)
        try await wait(for: "both jobs") { DockProgress.share != 0.75 }
        // With the job twice it would be 5/12.
        XCTAssertEqual(DockProgress.share, 0.5)
        try await closeWindow(other, of: document)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(DockProgress.share, 0.5, "The window had no part in it")
        job.now = (2, 4, .copying)
        try await wait(for: "the next step") { DockProgress.share == 0.625 }
        try await close(document)
        XCTAssertEqual(DockProgress.share, 0.75, "The job ends with the book")
    }
}
#endif
