#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import XCTest

/// A text of a book in its own window (mac/checks/text-editor.mjs).
@MainActor
final class TextEditorAppTests: AppTestCase {
    /// A book with a text of these words, open in its window.
    private func openText(_ words: String) async throws -> (document: BookDocument, book: BookWindowController, editor: TextEditorWindow, file: URL) {
        let folder = try starterBook { project in project["texts"] = (project["texts"] as? [String: Any] ?? [:]).merging(["day": "texts/Day.md"]) { $1 } }
        let file = folder.appendingPathComponent("texts/Day.md")
        try Data(words.utf8).write(to: file)
        let (document, book) = try await open(folder)
        return (document, book, try await edit("day", book), file)
    }
    private func edit(_ id: String, _ book: BookWindowController) async throws -> TextEditorWindow {
        book.textEditors.edit(id)
        try await wait(for: "the window of the text") { book.textEditors.windows[id] != nil }
        return try XCTUnwrap(book.textEditors.windows[id])
    }
    private func type(_ words: String, _ editor: TextEditorWindow) {
        let view = editor.textView
        view.insertText(words, replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
        view.endUndoStep()
    }
    private func onDisk(_ file: URL) throws -> String { try String(contentsOf: file, encoding: .utf8) }

    func testTheWindowShowsTheTextAndItsMenusAreTheBooks() async throws {
        let (_, book, editor, _) = try await openText("---\ntitle: The first day\nplace: Bishkek\n---\n\n# Morning\n\nWe left **early**.\n\n- water\n- bread\n"), window = try XCTUnwrap(editor.window)
        XCTAssertEqual([window.title, window.subtitle, editor.model.status.rawValue], ["Day.md", book.bookWindow.title, "Saved"])
        XCTAssertTrue(window.isVisible)
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertEqual(editor.model.header.words, 6)
        XCTAssertEqual(editor.model.header.fields.map { [$0.name, $0.value] }, [["title", "The first day"], ["place", "Bishkek"]])

        let bar = menus(window)
        for (menu, title) in [("File", "Export PDF…"), ("File", "Show in Finder"), ("Book", "Check Book"), ("Assets", "Manage Assets…"), ("View", "Zoom to Fit")] { XCTAssertTrue(try bar.offers(menu, title), title) }
        try bar.choose("View", "Hide Sidebar")
        XCTAssertEqual(book.sidebar.mode, .hidden)
        try bar.choose("View", "Show Sidebar")
        XCTAssertEqual(book.sidebar.mode, .expanded)
        let same = try await edit("day", book)
        XCTAssertTrue(same === editor, "A text has one window")
    }

    func testWhatIsTypedIsSavedByItselfAndUndoneInTheBook() async throws {
        let before = "We left early.\n", (document, book, editor, file) = try await openText(before)
        type("Then it rained.", editor)
        XCTAssertEqual(editor.window?.isDocumentEdited, true)
        try await wait(for: "the save") { editor.model.status == .saved && editor.window?.isDocumentEdited == false }
        try await save(document)
        XCTAssertEqual(try onDisk(file), before + "Then it rained.")
        let bar = menus(book.bookWindow), undo = try bar.undo()
        XCTAssertEqual(undo.title, "Undo Edit text")
        try bar.choose(undo)
        try await wait(for: "the text as it was") { editor.textView.string == before }
        try await save(document)
        XCTAssertEqual(try onDisk(file), before)
    }

    func testTheWindowClosesOnceItsTextIsSaved() async throws {
        let (document, book, editor, file) = try await openText("One.\n"), window = try XCTUnwrap(editor.window)
        type("Two.", editor)
        window.performClose(nil)
        try await wait(for: "no window") { book.textEditors.windows["day"] == nil }
        XCTAssertFalse(window.isVisible)
        // Another one shows what was typed in the first.
        let next = try await edit("day", book)
        XCTAssertEqual(next.textView.string, "One.\nTwo.")
        type(" Three.", next)
        try await close(document)
        XCTAssertEqual(next.window?.isVisible, false, "It goes with the book")
        XCTAssertEqual(try onDisk(file), "One.\nTwo. Three.")
    }
}
#endif
