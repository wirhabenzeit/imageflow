#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import PDFKit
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

    // MARK: Exports and the Book check

    /// The text of the notebook, which two pages show, in its window. What is typed there is not saved by itself.
    private func openNotebook(linkedTo original: URL? = nil) async throws -> (document: BookDocument, book: BookWindowController, editor: TextEditorWindow, file: URL) {
        let folder = try starterBook(), (document, book) = try await open(folder)
        var file = folder.appendingPathComponent("texts/notebook.md")
        if let original {
            try FileManager.default.copyItem(at: file, to: original)
            file = original
            _ = try await document.editing.locate("markdown:notebook", at: original.path)
        }
        try await wait(for: "the first check", within: 90) { book.editing.checks.report != nil && !book.editing.checks.checking && !book.isDrawing && book.jobs.canExport(cover: false) }
        book.textEditors.saveDelay = .seconds(600)
        book.textEditors.edit("notebook")
        if original != nil {
            try await wait(for: "the question about the original") { book.bookWindow.attachedSheet != nil }
            try book.bookWindow.endSheet(XCTUnwrap(book.bookWindow.attachedSheet), returnCode: .alertFirstButtonReturn)
        }
        try await wait(for: "the window of the text") { book.textEditors.windows["notebook"] != nil }
        return (document, book, try XCTUnwrap(book.textEditors.windows["notebook"]), file)
    }
    /// Types a word where the pages show it.
    private func typeInNotebook(_ word: String, _ editor: TextEditorWindow) throws {
        let view = editor.textView, place = (view.string as NSString).range(of: "The red boathouses")
        XCTAssertNotEqual(place.location, NSNotFound)
        view.insertText(word + ". ", replacementRange: NSRange(location: place.location, length: 0))
        view.endUndoStep()
        XCTAssertEqual(editor.model.status, .edited)
    }
    private enum Job: String, CaseIterable { case print, proof, paper }
    /// The words of the PDF, or of what would be printed, or nil if there was none.
    private func export(_ job: Job, _ book: BookWindowController) async throws -> String? {
        let place = folder.appendingPathComponent(job.rawValue + "-" + UUID().uuidString + ".pdf")
        switch job {
        case .print: book.jobs.export(to: place)
        case .proof: book.jobs.exportProof(to: place)
        case .paper:
            let answers = Answers()
            try await answers.whileAsked {
                book.jobs.printProof()
                try await answer(true, toPrintIn: book)
                try await wait(for: "the end of the print", within: 180) { book.jobs.printing == nil }
            }
            return answers.printed.first?.document.string
        }
        try await wait(for: "the end of the export", within: 180) { !book.jobs.exporting && !book.jobs.lastOutcome.isEmpty }
        XCTAssertEqual(book.jobs.lastOutcome.hasPrefix("saved:"), FileManager.default.fileExists(atPath: place.path), book.jobs.lastOutcome)
        return PDFDocument(url: place)?.string
    }
    private func check(_ book: BookWindowController) async throws {
        try menus(book.bookWindow).choose("Book", "Check Book")
        try await wait(for: "the end of the check", within: 90) { !book.editing.checks.checking }
    }

    func testAnExportAndACheckHaveWhatIsStillTypedInATextWindow() async throws {
        let (document, book, editor, file) = try await openNotebook()
        for (job, word) in zip(Job.allCases, ["Zanzibar", "Timbuktu", "Kathmandu"]) {
            try typeInNotebook(word, editor)
            let words = try await export(job, book)
            XCTAssertEqual(words?.contains(word), true, "\(job): \(book.jobs.lastOutcome)")
            XCTAssertEqual(editor.model.status, .saved)
        }
        try typeInNotebook("Samarkand", editor)
        try await check(book)
        XCTAssertEqual(editor.model.status, .saved)
        XCTAssertEqual(book.editing.checks.report?.state, "ready")
        try await save(document)
        XCTAssertTrue(try onDisk(file).contains("Zanzibar. Timbuktu. Kathmandu. Samarkand. The red"))
    }

    func testAJobNamesATextWithAnotherVersionOutsideAndTouchesNeither() async throws {
        let (_, book, editor, file) = try await openNotebook(), report = book.editing.checks.report, theirs = try onDisk(file).replacingOccurrences(of: "The red boathouses", with: "Theirs. The red boathouses")
        let original = editor.textView.string
        try typeInNotebook("Zanzibar", editor)
        let mine = editor.textView.string
        try Data(theirs.utf8).write(to: file)
        try await wait(for: "the other version") { editor.model.status == .conflict }
        // With what was typed taken back nothing is unsaved, and the versions are two still.
        for typed in [original, mine] {
            editor.textView.insertText(typed, replacementRange: NSRange(location: 0, length: (editor.textView.string as NSString).length))
            editor.textView.endUndoStep()
            for job in Job.allCases {
                let words = try await export(job, book)
                XCTAssertNil(words)
                XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:“notebook.md” is not saved."), book.jobs.lastOutcome)
            }
            try await check(book)
            XCTAssertTrue(book.statusText.contains("“notebook.md” is not saved."), book.statusText)
            XCTAssertEqual(book.editing.checks.report, report, "No new one")
            XCTAssertEqual([try onDisk(file), editor.textView.string, editor.model.status.rawValue], [theirs, typed, "Changed outside ImageFlow"])
        }

        await editor.model.resolve(keepingTyped: true, seen: theirs)
        let words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Zanzibar"), true, book.jobs.lastOutcome)
        XCTAssertEqual(words?.contains("Theirs"), false)
    }

    /// The pages read a linked text again only when the system tells of it, which is later than an export asks.
    func testAnExportHasALinkedTextAsItWasJustSavedAndNamesOneThatCannotBe() async throws {
        let original = folder.appendingPathComponent("Vault note.md"), (_, book, editor, _) = try await openNotebook(linkedTo: original)
        for (job, word) in zip(Job.allCases, ["Zanzibar", "Timbuktu"]) {
            try typeInNotebook(word, editor)
            let words = try await export(job, book)
            XCTAssertEqual(words?.contains(word), true, "\(job): \(book.jobs.lastOutcome)")
        }
        let before = try onDisk(original)
        try typeInNotebook("Samarkand", editor)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: original.path)
        let none = try await export(.print, book)
        XCTAssertNil(none)
        XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:“Vault note.md” is not saved."), book.jobs.lastOutcome)
        XCTAssertEqual(editor.model.status, .failed)
        XCTAssertTrue(editor.textView.string.contains("Samarkand"))
        XCTAssertEqual(try onDisk(original), before)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
        let words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Samarkand"), true, book.jobs.lastOutcome)

        // Written by another program while the book is drawn, it is not in the PDF, and none is saved.
        let place = folder.appendingPathComponent("late.pdf")
        book.jobs.export(to: place)
        try await wait(for: "the pages are drawn", within: 60) { book.editing.exports.progress?.text == "Rendering spreads…" }
        try Data((onDisk(original) + "\nA last line.\n").utf8).write(to: original)
        try await wait(for: "the end of the export", within: 180) { !book.jobs.exporting }
        XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:The book changed during export."), book.jobs.lastOutcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
    }

    /// A file that is there and cannot be read holds nobody knows what. One that is away is the book's own copy.
    func testAnExportIsOfNoLinkedTextThatCannotBeRead() async throws {
        let original = folder.appendingPathComponent("Vault note.md"), (_, book, _, _) = try await openNotebook(linkedTo: original), report = book.editing.checks.report
        func change(_ word: String, isReadable: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
            try Data(onDisk(original).replacingOccurrences(of: "The red boathouses", with: word + ". The red boathouses").utf8).write(to: original)
            if !isReadable { try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: original.path) }
        }
        try change("Zanzibar", isReadable: false)
        for job in Job.allCases {
            let words = try await export(job, book)
            XCTAssertNil(words)
            XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:“Vault note.md” cannot be read as it is now."), book.jobs.lastOutcome)
        }
        try await check(book)
        XCTAssertTrue(book.statusText.contains("“Vault note.md” cannot be read as it is now."), book.statusText)
        XCTAssertEqual(book.editing.checks.report, report, "No new one")

        try change("Timbuktu", isReadable: true)
        var words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Timbuktu. The red"), true, book.jobs.lastOutcome)
        // While the book is drawn.
        let place = folder.appendingPathComponent("late.pdf")
        book.jobs.export(to: place)
        try await wait(for: "the pages are drawn", within: 60) { book.editing.exports.progress?.text == "Rendering spreads…" }
        try change("Samarkand", isReadable: false)
        try await wait(for: "the end of the export", within: 180) { !book.jobs.exporting }
        XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:The book changed during export."), book.jobs.lastOutcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))

        try FileManager.default.removeItem(at: original)
        words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Timbuktu. The red"), true, "The copy of what was read last. " + book.jobs.lastOutcome)
        XCTAssertEqual(words?.contains("Samarkand"), false)
    }

    /// It is there and holds something else than the book's copy, as one that cannot be read does.
    func testAnExportIsOfNoLinkedTextThatHasGrownTooLarge() async throws {
        let original = folder.appendingPathComponent("Vault note.md"), (_, book, _, _) = try await openNotebook(linkedTo: original), report = book.editing.checks.report
        let before = try onDisk(original), large = before.replacingOccurrences(of: "The red boathouses", with: "Zanzibar. The red boathouses") + String(repeating: "A line more.\n", count: 5 << 17)
        XCTAssertGreaterThan(large.utf8.count, 5 << 20)
        try Data(large.utf8).write(to: original)
        for job in Job.allCases {
            let words = try await export(job, book)
            XCTAssertNil(words)
            XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:“Vault note.md” cannot be read as it is now. It is larger than 5 MB"), book.jobs.lastOutcome)
        }
        try await check(book)
        XCTAssertTrue(book.statusText.contains("“Vault note.md” cannot be read as it is now. It is larger than 5 MB"), book.statusText)
        XCTAssertEqual(book.editing.checks.report, report, "No new one")

        try Data(before.replacingOccurrences(of: "The red boathouses", with: "Timbuktu. The red boathouses").utf8).write(to: original)
        var words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Timbuktu. The red"), true, book.jobs.lastOutcome)
        // While the book is drawn.
        let place = folder.appendingPathComponent("late.pdf")
        book.jobs.export(to: place)
        try await wait(for: "the pages are drawn", within: 60) { book.editing.exports.progress?.text == "Rendering spreads…" }
        try Data(large.utf8).write(to: original)
        try await wait(for: "the end of the export", within: 180) { !book.jobs.exporting }
        XCTAssertTrue(book.jobs.lastOutcome.hasPrefix("failed:The book changed during export."), book.jobs.lastOutcome)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))

        // One that is away is the book's own copy.
        try FileManager.default.removeItem(at: original)
        words = try await export(.print, book)
        XCTAssertEqual(words?.contains("Timbuktu. The red"), true, book.jobs.lastOutcome)
    }
}
#endif
