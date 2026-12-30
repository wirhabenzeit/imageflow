#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowUI
import XCTest

/// The first edit of a book of ImageFlow 1.1 in its window (docs/decisions/0019-book-format-8-source-locations.md).
@MainActor
final class ConversionAppTests: AppTestCase {
    private func files(_ folder: URL) throws -> [Data] { try ["project.json", "photos.json"].map { try Data(contentsOf: folder.appendingPathComponent($0)) } }
    private func answer(_ answer: ConversionQuestionState.Answer, _ book: BookWindowController) async throws {
        try await wait(for: "the question") { book.bookWindow.attachedSheet?.sheetState(ConversionQuestionState.self) != nil }
        book.conversionQuestion.state?.answer(answer)
        try await wait(for: "the sheet goes") { book.bookWindow.attachedSheet == nil && book.conversionQuestion.state == nil }
    }

    func testABookIsAskedAboutBeforeItsFirstEdit() async throws {
        let folder = try starterBook(isLegacy: true), before = try files(folder), (document, book) = try await open(folder), chrome = book.statusBar.chrome, menu = menus(book.bookWindow)
        XCTAssertTrue(try menu.offers("File", "Convert Book…"))
        XCTAssertFalse(chrome.isClosedToEditing)

        document.retitle("Edited")
        try await answer(.decline, book)
        try await wait(for: "the window says so") { chrome.isClosedToEditing }
        XCTAssertEqual(try files(folder), before)
        // Not asked again by an edit.
        document.retitle("Edited")
        try await wait(for: "the edit is refused") { book.editing.refusals.count == 2 }
        XCTAssertNil(book.bookWindow.attachedSheet)
        XCTAssertTrue(book.statusText.contains("File → Convert Book…"), book.statusText)

        chrome.onConvert()
        try await answer(.keepCopy, book)
        try await wait(for: "it can be edited") { !chrome.isClosedToEditing && !document.isLegacy }
        XCTAssertFalse(try menu.offers("File", "Convert Book…"))
        XCTAssertFalse(book.editing.canUndo, "The conversion is no step of Undo")
        document.retitle("Edited")
        try await wait(for: "the edit") { document.shownTitle == "Edited" }
        try await save(document)
        XCTAssertEqual(try project(of: folder)["schemaVersion"] as? Int, 8)
        let copy = folder.deletingLastPathComponent().appendingPathComponent("Book (ImageFlow 1.1).imageflow")
        XCTAssertEqual(try files(copy)[1], before[1])
        XCTAssertNotEqual(try project(of: copy)["schemaVersion"] as? Int, 8)
    }

    func testTheEditIsMadeAfterTheAnswer() async throws {
        let folder = try starterBook(isLegacy: true), (document, book) = try await open(folder)
        document.retitle("Edited")
        try await answer(.convert, book)
        try await wait(for: "the edit") { document.shownTitle == "Edited" }
        XCTAssertTrue(book.editing.canUndo)
        XCTAssertEqual(book.editing.refusals.count, 0, book.editing.refusals.words)
    }

    func testTheQuestionGoesWithItsWindow() async throws {
        let folder = try starterBook(isLegacy: true), before = try files(folder), (document, book) = try await open(folder)
        document.retitle("Edited")
        try await wait(for: "the question") { book.bookWindow.attachedSheet?.sheetState(ConversionQuestionState.self) != nil }
        document.close()
        try await wait(for: "the book is closed") { !controller.books.contains { $0 === document } }
        try await wait(for: "the question is over") { book.conversionQuestion.state == nil }
        XCTAssertEqual(try files(folder), before)
    }
}
#endif
