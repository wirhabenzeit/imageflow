#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowAppSupport
import ImageFlowMacViews
import ImageFlowUI
import XCTest

/// The books that were open when the app quit, opened again by macOS: what is kept of a window, and that the book comes back through its session and never through AppKit.
///
/// A check keeps no state and is given none, so the tests ask as macOS does, with the state in an archive.
@MainActor
final class WindowRestorationAppTests: AppTestCase {
    private var refusals: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        XCTAssertFalse(controller.restoresBooks, "A check does not open the books of the user")
        controller.restoresBooks = true
        refusals = AppKitRefusals.all
    }
    override func tearDown() async throws {
        if folder != nil {
            controller.restoresBooks = false
            XCTAssertEqual(AppKitRefusals.all, refusals, "AppKit wanted to do something with a book by itself")
        }
        try await super.tearDown()
    }

    // MARK: Whose windows are kept

    func testOnlyTheAppOfAUserKeepsItsWindows() throws {
        func isKept(_ arguments: [String], isCheck: Bool = false, iCloud: String? = nil) throws -> Bool {
            let launch = try DocumentLaunch(["ImageFlow"] + arguments, support: { URL(fileURLWithPath: "/Support", isDirectory: true) })
            return BookDocumentController.isOfUser(launch, isCheck: isCheck, iCloud: iCloud)
        }
        XCTAssertTrue(try isKept([]))
        XCTAssertTrue(try isKept([], iCloud: "Production"))
        XCTAssertTrue(try isKept(["--book", "/Books/One.imageflow"]))
        XCTAssertFalse(try isKept([], isCheck: true))
        XCTAssertFalse(try isKept(["--copies", "/Copies"]), "Disposable copies")
        XCTAssertFalse(try isKept(["--settings", "/Settings"]), "A trial")
        XCTAssertFalse(try isKept(["--state", "/State"]), "Separate state folder")
        XCTAssertFalse(try isKept(["--user-data", "/Data"]), "Separate --user-data profile must not reopen real books")
        XCTAssertFalse(try isKept(["--user-data", "/Data"], iCloud: "Production"), "Separate --user-data profile in release")
        XCTAssertFalse(try isKept(["--user-data", "/Data"], iCloud: "Development"), "It has the ID of the installed app")
    }

    func testABookWindowNamesWhoOpensItAgainAndACheckKeepsNone() async throws {
        let window = try await open(starterBook()).book.bookWindow
        XCTAssertEqual(window.identifier?.rawValue, "ImageFlow.BookWindow")
        XCTAssertTrue(window.restorationClass === BookDocumentController.self)
        XCTAssertFalse(window.isRestorable, "Also where books may be opened again")
    }

    // MARK: Opened again

    func testABookComesBackOnTheSheetItWasLeftOn() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), ids = try XCTUnwrap(book.workspace.sheets?.ids), last = ids.count - 1
        XCTAssertGreaterThan(last, 1, "One that a book does not open on by itself")
        XCTAssertNotEqual(book.requested, last)
        // The canvas gets its sheets with the first preview.
        try await wait(for: "the sheets") { book.canvas.document.sheets.count == ids.count }
        book.goToSheet(last)
        XCTAssertEqual(book.selectedSpread, ids[last])
        let state = try kept(book)
        XCTAssertEqual(state, BookWindowState(book: try XCTUnwrap(document.fileURL), sheet: ids[last], layout: BookWindowLayout()))
        let archive = try archive(book)
        try await close(document)

        let answer = await restore(archive)
        XCTAssertNil(answer.error)
        let window = try XCTUnwrap(answer.window as? BookDocumentWindow), next = try XCTUnwrap(controller.books.first)
        XCTAssertFalse(next === document)
        XCTAssertTrue(next.book?.bookWindow === window)
        XCTAssertFalse(window.isVisible, "Restored windows stay unpresented until AppKit restores their saved frame and state")
        // AppKit orders the window in after restoring its state.
        window.orderFront(nil)
        XCTAssertEqual(try kept(XCTUnwrap(next.book)), state, "Also if the app quits before the book is drawn")
        let again = try await ready(next).book
        XCTAssertEqual(again.selectedSpread, ids[last])
        try await wait(for: "the sheet is in view") { !again.canvas.document.sheets.isEmpty && again.isSelectionVisible }
        XCTAssertEqual(again.canvas.document.selection, last)
        let session = await next.session.current.snapshot.folder
        XCTAssertEqual(session.path, folder.path)
        XCTAssertEqual(controller.books.count, 1)
    }

    func testTwoBooksComeBackAsEachWasArranged() async throws {
        let one = try await open(starterBook("One")), two = try await open(starterBook("Two")), usual = preferences.layout
        for (document, book) in [one, two] { try await wait(for: "the sheets") { !book.canvas.document.sheets.isEmpty && document.book === book } }
        one.book.sidebar.setMode(.compact)
        one.book.canvasShows.setLayout(grid: true, columns: 3)
        two.book.inspector.setMode(.hidden)
        two.book.assetsPane.set(.compact)
        XCTAssertTrue(one.book.assetsPane.edge.accessibilityPerformIncrement())
        // Focus Mode passes: the window comes back with the panels of before.
        two.book.toggleFocusMode()
        XCTAssertTrue(two.book.workspace.isFocusMode)
        XCTAssertFalse(one.book.workspace.isFocusMode)
        let layouts = [BookWindowLayout(modes: PanelModes(sidebar: .compact), assetsHeight: AssetStripView.stripHeight + PanelEdgeView.step, canvas: CanvasLayout(isGrid: true, columns: 3)), BookWindowLayout(modes: PanelModes(assets: .compact, inspector: .hidden))]
        XCTAssertEqual([one, two].map(\.book.workspace.layout), layouts)
        XCTAssertNotEqual(preferences.layout, usual)
        XCTAssertEqual(preferences.layout, layouts[1], "The next new window opens as the one arranged last")

        let archives = try [one, two].map { try archive($0.book) }
        for (document, _) in [one, two] { try await close(document) }
        let kept = preferences.layout
        for (archive, layout) in zip(archives, layouts) {
            let answer = await restore(archive)
            let window = try XCTUnwrap(answer.window), document = try XCTUnwrap(controller.books.first { $0.book?.bookWindow === window }), book = try XCTUnwrap(document.book)
            XCTAssertEqual(try self.kept(book).layout, layout, "Also if the app quits before the book is drawn")
            window.orderFront(nil)
            try await ready(document)
            XCTAssertEqual(book.workspace.layout, layout)
            XCTAssertFalse(book.workspace.isFocusMode)
            XCTAssertEqual([book.sidebar.mode, book.assetsPane.mode, book.inspector.mode], [layout.modes.sidebar, layout.modes.assets, layout.modes.inspector])
            XCTAssertEqual([book.sidebar.model.isCompact, book.assetStrip.compact], [layout.modes.sidebar == .compact, layout.modes.assets == .compact])
            if let height = layout.assetsHeight { XCTAssertEqual(book.assetStrip.frame.height, height, accuracy: 1) }
            XCTAssertEqual(book.canvas.document.columns, layout.canvas.isGrid ? layout.canvas.columns : 1)
        }
        XCTAssertEqual(preferences.layout, kept, "Opening a window again is no choice for the next one")
    }

    func testAWindowKeptWithoutALayoutOrWithOneThatCannotBeReadOpensAsANewOne() async throws {
        let folder = try starterBook(), data = archive { coder in
            BookWindowState(book: folder, sheet: nil).encode(with: coder)
            coder.encode(Data("{".utf8) as NSData, forKey: "ImageFlow.layout")
        }
        XCTAssertNil(try XCTUnwrap(BookWindowState(NSKeyedUnarchiver(forReadingFrom: data))).layout)
        let answer = await restore(data)
        XCTAssertNotNil(answer.window)
        let again = try await ready(XCTUnwrap(controller.books.first)).book
        XCTAssertEqual(again.workspace.layout, BookWindowLayout())
    }

    func testABookWithoutThatSheetOpensOnItsFirst() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), first = book.selectedSpread
        try await close(document)
        let answer = await restore(try archive(BookWindowState(book: folder, sheet: "gone")))
        XCTAssertNotNil(answer.window)
        let again = try await ready(XCTUnwrap(controller.books.first)).book
        XCTAssertEqual(again.selectedSpread, first)
        XCTAssertEqual(try kept(again).sheet, first)
    }

    func testAMovedBookIsKeptAtItsNewPlace() async throws {
        let place = try starterBook("Alpha"), renamed = folder.appendingPathComponent("Renamed.imageflow"), (document, book) = try await open(place)
        let problem: (any Error)? = await withCheckedContinuation { answer in document.move(to: renamed) { answer.resume(returning: $0) } }
        XCTAssertNil(problem)
        XCTAssertEqual(try kept(book).book.path, renamed.path)
    }

    func testABookRenamedWhileClosedStillComesBack() async throws {
        let original = try starterBook("BeforeRename"), renamed = folder.appendingPathComponent("AfterRename.imageflow")
        let (document, book) = try await open(original), ids = try XCTUnwrap(book.workspace.sheets?.ids), last = ids.count - 1
        try await wait(for: "the sheets") { book.canvas.document.sheets.count == ids.count }
        book.goToSheet(last)
        let archive = try archive(book)
        try await close(document)

        try FileManager.default.moveItem(at: original, to: renamed)
        let answer = await restore(archive)
        XCTAssertNil(answer.error)
        let window = try XCTUnwrap(answer.window as? BookDocumentWindow), next = try XCTUnwrap(controller.books.first)
        XCTAssertFalse(window.isVisible)
        window.orderFront(nil)
        let again = try await ready(next).book
        XCTAssertEqual(again.selectedSpread, ids[last])
        let session = await next.session.current.snapshot.folder
        XCTAssertEqual(session.path, renamed.path)
    }

    func testABookMovedToTrashWhileClosedIsNotRestored() async throws {
        let original = try starterBook("WillTrash")
        let (document, book) = try await open(original)
        let archive = try archive(book)
        try await close(document)

        let trash = folder.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appendingPathComponent("WillTrash.imageflow")
        try FileManager.default.moveItem(at: original, to: trashed)

        let answer = await restore(archive)
        XCTAssertNil(answer.window)
        XCTAssertEqual((answer.error as? CocoaError)?.code, .fileNoSuchFile)
        let reopened = await reopen(trashed)
        XCTAssertNil(reopened.document)
        XCTAssertEqual((reopened.error as? CocoaError)?.code, .fileNoSuchFile)
        nothingIsLeft()
    }

    func testAnOpenBookKeepsItsWindowAndItsSheet() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), sheet = book.selectedSpread, last = try XCTUnwrap(book.workspace.sheets?.ids.last)
        XCTAssertNotEqual(sheet, last)
        let answer = await restore(try archive(BookWindowState(book: folder, sheet: last)))
        XCTAssertNil(answer.error)
        XCTAssertTrue(answer.window === book.bookWindow)
        XCTAssertEqual(book.selectedSpread, sheet, "What the user has chosen since")
        XCTAssertEqual(controller.books.count, 1)
        XCTAssertTrue(controller.books.first === document)
    }

    func testBothWaysOfAppKitAtOnceAreOneOpening() async throws {
        let folder = try starterBook(), archive = try archive(BookWindowState(book: folder, sheet: nil))
        // On the main actor both, where a document cannot leave.
        let window = Task { await self.restore(archive) }
        let document = Task {
            let answer = await self.reopen(folder)
            return (id: answer.document.map(ObjectIdentifier.init), error: answer.error)
        }
        let (restored, reopened) = await (window.value, document.value)
        XCTAssertNil(restored.error)
        XCTAssertNil(reopened.error)
        let open = try XCTUnwrap(controller.books.first)
        XCTAssertEqual(reopened.id, ObjectIdentifier(open))
        XCTAssertTrue(open.book?.bookWindow === restored.window)
        XCTAssertEqual(controller.books.count, 1)
        try await ready(open)
    }

    func testReopeningADocumentIsOpeningItInItsSession() async throws {
        let folder = try starterBook(), first = await reopen(folder)
        XCTAssertNil(first.error)
        let document = try XCTUnwrap(first.document as? BookDocument)
        XCTAssertFalse(first.wasOpen)
        let session = await document.session.current.snapshot.folder
        XCTAssertEqual(session.path, folder.path)
        try await ready(document)
        let again = await reopen(folder)
        XCTAssertTrue(again.document === document)
        XCTAssertTrue(again.wasOpen)
        XCTAssertEqual(controller.books.count, 1)
    }

    // MARK: Not opened again

    func testABookThatIsGoneIsLeftOut() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), archive = try archive(book)
        try await close(document)
        try FileManager.default.removeItem(at: folder)
        let answer = await restore(archive)
        XCTAssertNil(answer.window)
        XCTAssertEqual((answer.error as? CocoaError)?.code, .fileNoSuchFile)
        let reopened = await reopen(folder)
        XCTAssertNil(reopened.document)
        XCTAssertEqual((reopened.error as? CocoaError)?.code, .fileNoSuchFile)
        nothingIsLeft()
    }

    func testABookThatCannotBeReadIsLeftOutWithoutAWord() async throws {
        let folder = try starterBook(), windows = visible()
        try Data("{".utf8).write(to: folder.appendingPathComponent("project.json"))
        let answer = await restore(try archive(BookWindowState(book: folder, sheet: nil)))
        XCTAssertNil(answer.window)
        XCTAssertNotNil(answer.error)
        XCTAssertEqual(visible(), windows, "No alert")
        nothingIsLeft()
    }

    func testAFileWhereABookWasIsNone() async throws {
        let file = folder.appendingPathComponent("Book.imageflow")
        try Data().write(to: file)
        let answer = await restore(try archive(BookWindowState(book: file, sheet: nil)))
        XCTAssertNil(answer.window)
        XCTAssertEqual((answer.error as? CocoaError)?.code, .fileNoSuchFile)
        nothingIsLeft()
    }

    func testAnotherWindowAndAStateWithoutABookAreRefused() async throws {
        let folder = try starterBook()
        let other = await restore(try archive(BookWindowState(book: folder, sheet: nil)), as: NSUserInterfaceItemIdentifier("Other"))
        XCTAssertNil(other.window)
        XCTAssertEqual((other.error as? CocoaError)?.code, .userCancelled)
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        coder.encode("no place" as NSString, forKey: "ImageFlow.book")
        coder.finishEncoding()
        let empty = await restore(coder.encodedData)
        XCTAssertNil(empty.window)
        XCTAssertEqual((empty.error as? CocoaError)?.code, .userCancelled)
        nothingIsLeft()
    }

    func testARunThatIsNotTheUsersOwnOpensNoneAgain() async throws {
        controller.restoresBooks = false
        let folder = try starterBook(), answer = await restore(try archive(BookWindowState(book: folder, sheet: nil))), reopened = await reopen(folder)
        XCTAssertNil(answer.window)
        XCTAssertNil(reopened.document)
        XCTAssertEqual([answer.error, reopened.error].map { ($0 as? CocoaError)?.code }, [.userCancelled, .userCancelled])
        nothingIsLeft()
    }

    // MARK: As macOS does

    private func archive(_ encode: (NSKeyedArchiver) -> Void) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        encode(coder)
        coder.finishEncoding()
        return coder.encodedData
    }
    private func archive(_ state: BookWindowState) throws -> Data { archive { state.encode(with: $0) } }
    /// What the window's delegate gives AppKit to keep.
    private func archive(_ book: BookWindowController) throws -> Data {
        let window = book.bookWindow, keeper = try XCTUnwrap(window.delegate, "AppKit asks the delegate")
        return archive { keeper.window?(window, willEncodeRestorableState: $0) }
    }
    private func kept(_ book: BookWindowController) throws -> BookWindowState {
        try XCTUnwrap(BookWindowState(NSKeyedUnarchiver(forReadingFrom: archive(book))))
    }

    private func restore(_ archive: Data, as identifier: NSUserInterfaceItemIdentifier = BookWindowState.window) async -> (window: NSWindow?, error: (any Error)?) {
        await withCheckedContinuation { answer in
            do {
                let coder = try NSKeyedUnarchiver(forReadingFrom: archive)
                XCTAssertTrue(coder.requiresSecureCoding)
                BookDocumentController.restoreWindow(withIdentifier: identifier, state: coder) { answer.resume(returning: ($0, $1)) }
            } catch { answer.resume(returning: (nil, error)) }
        }
    }
    private func reopen(_ folder: URL) async -> (document: NSDocument?, wasOpen: Bool, error: (any Error)?) {
        await withCheckedContinuation { answer in
            controller.reopenDocument(for: folder, withContentsOf: folder, display: true) { answer.resume(returning: ($0, $1, $2)) }
        }
    }

    private func visible() -> [String] { NSApp.windows.filter(\.isVisible).map(\.title).sorted() }
    private func nothingIsLeft(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(controller.documents.count, 0, file: file, line: line)
        XCTAssertFalse(controller.isOpening, file: file, line: line)
        XCTAssertNil(NSApp.modalWindow, file: file, line: line)
        XCTAssertFalse(NSApp.windows.contains { $0.isVisible && $0 is BookDocumentWindow }, file: file, line: line)
    }
}
#endif
