#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowUI
import XCTest

/// The commands of the Assets menu go through the responder chain to the one that carries them out (`AssetOperationsController`), which says itself whether it can.
@MainActor
final class AssetCommandRoutingAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "coast"] }

    private static let commands = ["Import…", "Import from Photos…", "Import Selected from Lightroom Classic…", "Copy Imported Files into Book", "Retry", "Locate…", "Locate Folder…", "Copy into Book…", "Copy All into Book…"]
    private static let always = ["Import…", "Import from Photos…", "Import Selected from Lightroom Classic…", "Copy Imported Files into Book"]

    private func targets(_ window: NSWindow) throws -> [AnyObject?] { try Self.commands.map { try menus(window).target(of: menus(window).item("Assets", $0)) } }
    private func offered(_ window: NSWindow) throws -> [String] { try Self.commands.filter { try menus(window).offers("Assets", $0) } }

    func testTheyReachTheirOwnerWhateverHasTheFocus() async throws {
        let (document, book) = try await open(starterBook()), window = book.bookWindow
        try await wait(for: "the live sheet") { book.editorShowsSheet }
        // The window itself neither takes them nor says anything of them.
        for name in Self.commands { XCTAssertFalse(book.responds(to: try menus(window).item("Assets", name).action), name) }

        let field = NSTextField(string: "")
        window.contentView?.addSubview(field)
        defer { field.removeFromSuperview() }
        let places: [(String, NSView)] = [("canvas", book.canvas.document), ("field", field), ("page", try XCTUnwrap(book.browser))]
        for (name, view) in places {
            XCTAssertTrue(window.makeFirstResponder(view), name)
            XCTAssertTrue(try targets(window).allSatisfy { $0 === book.assetOperations }, name)
            XCTAssertEqual(try offered(window), Self.always, name)
        }
        book.sidebar.focus()
        XCTAssertTrue(book.sidebar.hasFocus)
        XCTAssertTrue(try targets(window).allSatisfy { $0 === book.assetOperations }, "sidebar")
        _ = window.makeFirstResponder(nil)
        XCTAssertTrue(try targets(window).allSatisfy { $0 === book.assetOperations }, "window")

        // Sent as a click does, it is carried out once, and the item says how things are now.
        XCTAssertEqual(try menus(window).item("Assets", "Copy Imported Files into Book").state, .on)
        XCTAssertTrue(window.makeFirstResponder(field))
        try menus(window).choose("Assets", "Copy Imported Files into Book")
        await document.editing.whenDone()
        try await wait(for: "files are linked") { book.assets?.importMode == .link }
        XCTAssertEqual(try menus(window).item("Assets", "Copy Imported Files into Book").state, .off)
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
    }

    func testEachWindowHasItsOwnWithItsOwnSelection() async throws {
        let outside = folder.appendingPathComponent("outside.md")
        try Data("A linked text.\n".utf8).write(to: outside)
        let (document, one) = try await open(starterBook()), two = try XCTUnwrap(document.makeWindow())
        two.showWindow(nil)
        try await wait(for: "the other window", within: 60) { two.allows(.newSpread) && two.assets != nil }
        let other = try await open(starterBook("Other")).book
        one.assetOperations.importFiles(paths: [outside.path], mode: .link)
        try await wait(for: "both list the text") { [one, two].allSatisfy { $0.assets?.texts.contains { $0.provider == .linked && $0.isAvailable } == true } }
        let text = try XCTUnwrap(one.assets?.texts.first { $0.provider == .linked })

        for book in [one, two, other] { XCTAssertTrue(try targets(book.bookWindow).allSatisfy { $0 === book.assetOperations }) }
        // Copying all is of the book, copying what is chosen of the window.
        XCTAssertEqual(try [one, two, other].map { try menus($0.bookWindow).offers("Assets", "Copy All into Book…") }, [true, true, false])
        one.assetStrip.model.setTab(.text)
        one.assetStrip.select(ids: [text.source])
        two.assetStrip.model.setTab(.photo)
        two.assetStrip.select(ids: [])
        XCTAssertEqual(try [one, two, other].map { try menus($0.bookWindow).offers("Assets", "Copy into Book…") }, [true, false, false])
        two.assetStrip.model.setTab(.text)
        two.assetStrip.select(ids: [text.source])
        one.assetStrip.select(ids: [])
        XCTAssertEqual(try [one, two, other].map { try menus($0.bookWindow).offers("Assets", "Copy into Book…") }, [false, true, false])

        // The question is asked where the command was given.
        try menus(two.bookWindow).choose("Assets", "Copy into Book…")
        try await wait(for: "the question") { two.bookWindow.attachedSheet != nil }
        XCTAssertNil(one.bookWindow.attachedSheet)
        two.bookWindow.endSheet(try XCTUnwrap(two.bookWindow.attachedSheet), returnCode: .alertSecondButtonReturn)
        try await wait(for: "no question") { two.bookWindow.attachedSheet == nil }

        // A window that goes takes its own with it, and the others keep theirs.
        two.bookWindow.performClose(nil)
        try await wait(for: "one window") { document.books.count == 1 }
        XCTAssertTrue(try targets(one.bookWindow).allSatisfy { $0 === one.assetOperations })
        XCTAssertEqual(try offered(one.bookWindow), Self.always + ["Copy All into Book…"])
    }

    func testNothingIsOfferedInABookThatIsOpenForReadingOnly() async throws {
        let place = try starterBook(), files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: place.path)
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place.path) }
        let opened: NSDocument? = try await withCheckedThrowingContinuation { answer in
            controller.openDocument(withContentsOf: place, display: true) { document, _, error in if let error { answer.resume(throwing: error) } else { answer.resume(returning: document) } }
        }
        let document = try XCTUnwrap(opened as? BookDocument), book = try XCTUnwrap(document.book), window = book.bookWindow
        XCTAssertTrue(document.session.isReadOnly)
        try await wait(for: "its assets") { book.assets != nil }
        for view in [book.canvas.document, nil] as [NSView?] {
            _ = window.makeFirstResponder(view)
            XCTAssertTrue(try targets(window).allSatisfy { $0 === book.assetOperations })
            XCTAssertEqual(try offered(window), [])
        }
        XCTAssertEqual(try menus(window).item("Assets", "Copy Imported Files into Book").state, .on, "It still says how things are")
        XCTAssertThrowsError(try menus(window).choose("Assets", "Import…"))
        XCTAssertNil(window.attachedSheet)
        // To look at them changes nothing.
        XCTAssertTrue(try menus(window).offers("Assets", "Manage Assets…"))
    }
}
#endif
