#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import XCTest

/// A book from its opening to its end, as a document of the app: its window, one document for one folder, and what is on the disk.
@MainActor
final class BookAppFlowsTests: AppTestCase {
    func testABookOpensOnceInAWindowWithItsChrome() async throws {
        let refusals = AppKitRefusals.all, folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow
        XCTAssertTrue(window is BookDocumentWindow)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual([window.title, document.shownTitle], ["Along the coast", "Along the coast"])
        XCTAssertEqual(window.titleVisibility, .visible)
        XCTAssertTrue(window.styleMask.isSuperset(of: [.titled, .closable, .miniaturizable, .resizable]))
        XCTAssertNotNil(window.toolbar)
        XCTAssertGreaterThanOrEqual(window.frame.width, window.minSize.width)
        XCTAssertEqual([window.isDocumentEdited, window.isReleasedWhenClosed], [false, false])
        XCTAssertFalse(window.isRestorable, "A check leaves nothing for the next launch. In the app of a user macOS keeps it (WindowRestorationAppTests)")
        XCTAssertEqual(window.representedURL?.path, folder.path)
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue, "Behind the windows of all other apps")
        XCTAssertFalse(NSApp.isActive)
        XCTAssertEqual(book.workspace.sheets?.ids.count, (try project(of: folder)["spreads"] as? [Any]).map { $0.count + (book.workspace.sheets?.ids.first == ".cover" ? 1 : 0) })

        let again = try await open(folder)
        XCTAssertTrue(again.document === document)
        XCTAssertEqual(controller.books.count, 1)
        XCTAssertEqual(AppKitRefusals.all, refusals, "AppKit wanted to do something with the folder by itself")
    }

    func testAnEditIsOnTheDiskWhenTheBookIsClosed() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow
        document.retitle("Another coast")
        try await wait(for: "the title in the window") { window.title == "Another coast" }
        try await close(document)
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(try project(of: folder)["title"] as? String, "Another coast")
        let next = try await open(folder)
        XCTAssertFalse(next.document === document)
        XCTAssertEqual(next.book.bookWindow.title, "Another coast")
    }
}
#endif
