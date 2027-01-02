#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import XCTest

/// The menu bar with a book and without one: its menus and shortcuts, what is offered, and what the commands do (mac/checks/menus.mjs).
@MainActor
final class BookMenusAppTests: AppTestCase {
    private static let always = [
        "ImageFlow › About ImageFlow": "", "ImageFlow › Settings…": "⌘,", "ImageFlow › Connect an Agent…": "", "ImageFlow › Hide ImageFlow": "⌘H", "ImageFlow › Hide Others": "⌥⌘H", "ImageFlow › Quit ImageFlow": "⌘Q",
        "File › New Book…": "⌘N", "File › Open…": "⌘O", "File › Close": "⌘W", "Edit › Delete": "",
        "Window › Minimize": "⌘M", "Window › Welcome to ImageFlow": "⇧⌘1", "Window › Templates": "", "Window › Synced Books": "⌃⌘4", "Help › ImageFlow Help": "⌘?", "Help › Acknowledgements": "",
    ]
    private static let ofBook = [
        "File › Save": "⌘S", "File › Duplicate…": "⇧⌘S", "File › Show in Finder": "", "File › Revert To › Last Opened…": "", "File › Export PDF…": "⌘E", "File › Export Proof…": "⌥⌘E", "File › Print…": "⌘P",
        "Book › New Spread": "⇧⌘N", "Book › Duplicate Spread": "⌘D", "Book › Delete Spread": "", "Book › Move Up": "⌥⌘↑", "Book › Move Down": "⌥⌘↓", "Book › Swap Pages": "⌥⌘S", "Edit › Find › Find…": "⌘F", "Edit › Find › Find and Replace…": "⌥⌘F", "Book › Check Book": "⇧⌘K",
        "Assets › Import…": "⇧⌘I", "Assets › Copy Imported Files into Book": "", "View › Hide Sidebar": "⌃⌘S", "View › Hide Inspector": "⌥⌘I", "View › Hide Assets": "⌥⌘3", "View › Zoom In": "⌘+", "View › Presentation": "⇧W",
    ]

    func testTheMenusFollowWhetherABookIsOpen() async throws {
        let without = ["ImageFlow", "File", "Edit", "View", "Window", "Help"]
        XCTAssertEqual(menus().titles, without)
        for (path, keys) in Self.always { XCTAssertEqual(try menus().shortcut(path), keys, path) }
        for (menu, title) in [("ImageFlow", "Settings…"), ("ImageFlow", "Connect an Agent…"), ("File", "New Book…"), ("File", "Open…"), ("File", "Manage Synced Books…"), ("Window", "Synced Books"), ("Help", "Keyboard Shortcuts")] {
            XCTAssertTrue(try menus().offers(menu, title), title)
        }
        XCTAssertFalse(try menus().items("File").contains { ["Save", "Export PDF…"].contains($0.title) })
        XCTAssertFalse(try menus().isOffered(menus().undo()), "There is nothing to undo without a book")

        let (document, book) = try await open(starterBook()), bar = menus(book.bookWindow)
        XCTAssertEqual(bar.titles, ["ImageFlow", "File", "Edit", "Book", "Assets", "View", "Window", "Help"])
        for (path, keys) in Self.always.merging(Self.ofBook, uniquingKeysWith: { $1 }) { XCTAssertEqual(try bar.shortcut(path), keys, path) }
        for (menu, title) in [("File", "Save"), ("File", "Duplicate…"), ("File", "Export PDF…"), ("Book", "New Spread"), ("Book", "Check Book"), ("Assets", "Import…"), ("Assets", "Manage Assets…")] {
            XCTAssertTrue(try bar.offers(menu, title), title)
        }
        XCTAssertEqual(try bar.items("View").filter { $0.title == "Enter Full Screen" && !$0.isHidden }.count, 1)
        XCTAssertTrue(try bar.items("Window").contains { $0.title == book.bookWindow.title }, "The window is in the Window menu")

        try await close(document)
        XCTAssertEqual(menus().titles, without)
    }

    func testTheBookMenuActsOnTheSelectedSpread() async throws {
        let (_, book) = try await open(starterBook()), bar = menus(book.bookWindow)
        func ids() -> [String] { book.workspace.sheets?.ids ?? [] }
        func choose(_ title: String, _ what: String, _ isSo: () -> Bool) async throws {
            try bar.choose("Book", title)
            try await wait(for: what) { isSo() && book.allows(.newSpread) }
        }
        try await wait(for: "the sheets on the canvas") { book.canvas.document.sheetFrames.count > 2 }
        book.goToSheet(0)
        XCTAssertFalse(try bar.offers("Book", "Move Up"), "The first sheet cannot go up")
        book.goToSheet(2)
        try await wait(for: "a spread that can be copied") { try bar.offers("Book", "Duplicate Spread") }

        let before = ids()
        try await choose("Duplicate Spread", "a copy after the spread") { ids().count == before.count + 1 && book.requested == 3 }
        let copy = ids()[3]
        XCTAssertFalse(before.contains(copy))
        try await choose("Move Up", "the copy one further up") { ids()[2] == copy && book.requested == 2 }
        try await choose("Move Down", "the copy down again") { ids()[3] == copy && book.requested == 3 }
        try await choose("Delete Spread", "the copy is gone") { ids() == before }

        let undo = try bar.undo()
        XCTAssertTrue(undo.title.hasPrefix("Undo "), "It says what it takes back: " + undo.title)
        try bar.choose(undo)
        try await wait(for: "the copy is back") { ids().contains(copy) }
    }

    func testSwapPagesIsOfferedForASpreadWithTwoPages() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), bar = menus(book.bookWindow)
        func headings() throws -> [String?] {
            let pages = try XCTUnwrap((project(of: folder)["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == "notebook" }?["pages"] as? [String: [String: Any]])
            return ["left", "right"].map { (pages[$0]?["params"] as? [String: Any])?["heading"] as? String }
        }
        try await wait(for: "the sheets on the canvas") { book.canvas.document.sheetFrames.count > 2 }
        let ids = try XCTUnwrap(book.workspace.sheets?.ids)
        book.goToSheet(try XCTUnwrap(ids.firstIndex(of: "coast")))
        try await wait(for: "a spread of one piece") { book.selectedSpread == "coast" && book.allows(.newSpread) }
        XCTAssertFalse(try bar.offers("Book", "Swap Pages"))
        book.goToSheet(try XCTUnwrap(ids.firstIndex(of: "notebook")))
        try await wait(for: "a spread with two pages") { try bar.offers("Book", "Swap Pages") }
        let before = try headings()
        try bar.choose("Book", "Swap Pages")
        try await wait(for: "the step") { document.editing.canUndo }
        try await save(document)
        XCTAssertEqual(try headings(), before.reversed())
        XCTAssertNotEqual(before[0], before[1])
    }

    /// Find… is the search of the assets, except in a text that has a search of its own.
    func testFindIsTheSearchOfTheAssetsOrOfTheTextThatHasOne() async throws {
        let folder = try starterBook { project in project["texts"] = ["day": "texts/Day.md"] }
        try Data("We left early.".utf8).write(to: folder.appendingPathComponent("texts/Day.md"))
        let (_, book) = try await open(folder), window = book.bookWindow, bar = menus(window)
        func find(_ bar: MenuBar) throws { try bar.choose("Edit", "Find", "Find…") }
        book.assetsPane.set(.compact, animated: false)
        window.makeFirstResponder(book.sidebar.list)
        try find(bar)
        XCTAssertEqual(book.assetsPane.mode, .expanded, "The compact panel has no search field")
        try await wait(for: "the search field has the keys") { book.assetStrip.isSearching }
        let search = try XCTUnwrap(window.firstResponder as? NSTextView)
        search.insertText("harbour", replacementRange: search.selectedRange())
        XCTAssertEqual(book.assetStrip.model.searchText, "harbour")
        try find(bar)
        XCTAssertEqual([search.selectedRange().length, book.assetStrip.isSearching ? 1 : 0], [7, 1], "What it says is selected, for other words")

        // A field of the panels has no search of its own.
        let field = NSTextField(string: "Coast")
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        XCTAssertFalse(book.assetStrip.isSearching)
        try find(bar)
        try await wait(for: "the search field again") { book.assetStrip.isSearching }
        field.removeFromSuperview()

        book.textEditors.edit("day")
        try await wait(for: "the window of the text") { book.textEditors.windows["day"] != nil }
        let editor = try XCTUnwrap(book.textEditors.windows["day"]), text = editor.textView, scroll = try XCTUnwrap(text.enclosingScrollView)
        editor.window?.makeFirstResponder(text)
        XCTAssertFalse(scroll.isFindBarVisible)
        try find(menus(editor.window))
        XCTAssertTrue(scroll.isFindBarVisible, "The text's own search")
        XCTAssertFalse(try menus().offers("Edit", "Find", "Find…"), "Nothing is searched without a window")

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        window.beginSheet(sheet, completionHandler: nil)
        XCTAssertFalse(try bar.offers("Edit", "Find", "Find…"), "The question comes first")
        window.endSheet(sheet)
    }

    func testTheViewMenuSaysWhatAClickDoes() async throws {
        let (_, book) = try await open(starterBook()), bar = menus(book.bookWindow)
        for name in ["Sidebar", "Inspector", "Assets"] {
            try bar.choose("View", "Hide " + name)
            try await wait(for: "Show " + name) { try bar.items("View").contains { $0.title == "Show " + name } }
            try bar.choose("View", "Show " + name)
            try await wait(for: "Hide " + name) { try bar.items("View").contains { $0.title == "Hide " + name } }
        }
        for _ in 0..<30 where try bar.offers("View", "Zoom In") { try bar.choose("View", "Zoom In") }
        XCTAssertFalse(try bar.offers("View", "Zoom In"), "Zoom In is off at its limit")
        XCTAssertTrue(try bar.offers("View", "Zoom Out"))
    }

    func testCopyImportedFilesIsSavedWithTheBookAndUndone() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), bar = menus(book.bookWindow)
        func isOn() throws -> Bool { try bar.item("Assets", "Copy Imported Files into Book").state == .on }
        func mode() async throws -> String {
            try await save(document)
            return try project(of: folder)["importMode"] as? String ?? "copy"
        }
        let first = try isOn(), saved = try await mode()
        XCTAssertEqual(first, saved == "copy")
        try bar.choose("Assets", "Copy Imported Files into Book")
        try await wait(for: "the item is turned over") { try isOn() != first }
        let other = try await mode()
        XCTAssertNotEqual(other, saved)
        try bar.choose(bar.undo())
        try await wait(for: "Undo takes it back") { try isOn() == first }
        let last = try await mode()
        XCTAssertEqual(last, saved)
    }

    func testHelpHandsItsPagesToTheBrowser() async throws {
        let user = Answers()
        try await user.whileAsked { for title in ["ImageFlow Help", "Keyboard Shortcuts", "Template Authoring Guide", "Report an Issue…", "Acknowledgements"] { try menus().choose("Help", title) } }
        XCTAssertEqual(user.handed.map(\.words).dropLast(), [
            "https://imageflow.uk/guide/getting-started", "https://imageflow.uk/guide/workspace", "https://imageflow.uk/templates/", "https://github.com/wirhabenzeit/imageflow/issues/new",
        ])
        guard case .open(let file)? = user.handed.last else { return XCTFail("Nothing for the acknowledgements") }
        XCTAssertEqual(file.lastPathComponent, "Acknowledgements.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testTheMenusOpenTheWindowsOfTheApp() async throws {
        let settings = delegate.settings
        try menus().choose("ImageFlow", "Settings…")
        XCTAssertEqual([settings.window?.isVisible, settings.pane == .general], [true, true])
        try menus().choose("ImageFlow", "Connect an Agent…")
        XCTAssertEqual(settings.pane, .agents)
        try menus(settings.window).choose("File", "Close")
        XCTAssertEqual(settings.window?.isVisible, false)
        settings.select(.general)
        try menus().choose("Window", "Templates")
        XCTAssertEqual(delegate.library.window?.isVisible, true)
        try menus().choose("File", "New Book…")
        XCTAssertEqual(delegate.newBooks.window?.isVisible, true)
    }
}
#endif
