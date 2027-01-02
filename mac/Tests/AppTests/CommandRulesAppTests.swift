#if canImport(ImageFlow)
import ImageFlowPictures
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowUI
@testable import ImageFlowPanels
import XCTest

/// Whether something can be done is said alike by the menu bar, the toolbar, the menus of the panels, the keys and VoiceOver, and what is said is what happens (`UndoRouting`, `AssetCommandRules`, `SpreadCommandRules`).
@MainActor
final class CommandRulesAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "details", "closing"] }

    // MARK: Undo and Redo

    func testUndoIsOfTheFieldThatIsTypedInAlsoInTheToolbar() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), window = book.bookWindow, number = await document.session.current.number
        XCTAssertFalse(document.editing.canUndo)
        try await offers(false, false, book)

        // The search of the asset panel.
        let field = try XCTUnwrap(views(book.assetStrip).lazy.compactMap { $0 as? NSTextField }.first { $0.isEditable }, "No search field")
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.insertText("aurora", replacementRange: editor.selectedRange())
        try await offers(true, false, book)
        try await wait(for: "the search") { book.assetStrip.model.searchText == "aurora" }

        press("undo", book)
        XCTAssertEqual(editor.string, "")
        XCTAssertTrue(window.firstResponder === editor, "The field keeps the keys")
        try await offers(false, true, book)
        press("redo", book)
        XCTAssertEqual(editor.string, "aurora")
        try await offers(true, false, book)
        try menus(window).choose(menus(window).undo())
        XCTAssertEqual(editor.string, "")
        try await offers(false, true, book)

        // Without the field both are about the book again, which nobody has edited.
        _ = window.makeFirstResponder(nil)
        try await offers(false, false, book)
        let after = await document.session.current.number
        XCTAssertEqual(after, number)
        XCTAssertFalse(document.editing.canUndo || document.editing.canRedo)
    }

    func testUndoIsOfTheTextOnThePageAlsoInTheToolbar() async throws {
        // A text without formatting: one with it keeps steps of its own, and hears of Undo from a menu but not of Redo (src/inline-text-frame.ts), whoever sends it.
        let folder = try starterBook(), template = folder.appending(path: "template/index.tsx"), source = try String(contentsOf: template, encoding: .utf8)
        let plain = source.replacingOccurrences(of: "default: 'A book made in ImageFlow', markdown: 'inline'", with: "default: 'A book made in ImageFlow'")
        XCTAssertNotEqual(plain, source)
        try plain.write(to: template, atomically: true, encoding: .utf8)
        let (document, book) = try await open(folder), window = book.bookWindow
        // The template is none that ImageFlow knows now. The toolbar is off under the question.
        try await wait(for: "whether to trust the template") { book.trustQuestion.isAsking }
        book.trustQuestion.state?.decline()
        try await wait(for: "the answer") { window.attachedSheet == nil }
        func draft() async throws -> String { try await book.engine.evaluate(XCTUnwrap(book.browser), "JSON.stringify(window.__imageflowEditBar.getState().draft?.text ?? '')") ?? "" }
        try await select("title", book)
        let contents = book.inspector.sections.contents
        func isSubtitle(_ item: InspectorContentItem) -> Bool { if case .marked(let edits, _) = item.kind { edits.contains { $0.hasSuffix("subtitle") } } else { false } }
        try await wait(for: "the row of the subtitle") { contents.items.contains { isSubtitle($0) } }
        contents.onSelect?(try XCTUnwrap(contents.items.first { isSubtitle($0) }))
        try await wait(for: "the text is open") { book.editBarState.kind == .text && book.pageTyping }
        _ = window.makeFirstResponder(book.browser)
        let number = await document.session.current.number
        guard case .page = UndoRouting.resolve(in: window) else { return XCTFail("The page has the text") }
        XCTAssertFalse(document.editing.canUndo)
        // Only the page knows whether there is a step.
        try await offers(true, true, book)
        XCTAssertEqual(try menus(window).undo().title, "Undo")

        window.firstResponder?.insertText("typed ")
        try await wait(for: "the draft") { try await draft().contains("typed") }
        press("undo", book)
        try await wait(for: "the typing is gone") { try await !draft().contains("typed") }
        press("redo", book)
        try await wait(for: "the typing again") { try await draft().contains("typed") }
        try menus(window).choose(menus(window).undo())
        try await wait(for: "the typing is gone once more") { try await !draft().contains("typed") }
        let after = await document.session.current.number
        XCTAssertEqual(after, number, "No edit of the book was taken back")
    }

    func testEachWindowHasTheHistoryOfItsBook() async throws {
        let one = try await open(starterBook("One")), two = try await open(starterBook("Two"))
        try await sheetsShown(one.book)
        try await sheetsShown(two.book)
        try await offers(false, false, one.book)
        try await offers(false, false, two.book)
        let before = ids(one.book)
        one.book.ask(.duplicate, 2)
        try await wait(for: "the copy") { self.ids(one.book).count == before.count + 1 }
        try await offers(true, false, one.book)
        try await offers(false, false, two.book)
        XCTAssertEqual(try menus(one.book.bookWindow).undo().title, "Undo Spread duplicated")
        XCTAssertEqual(try menus(two.book.bookWindow).undo().title, "Undo")

        // A field in one of them is nothing to the other.
        let field = NSTextField(string: "")
        two.book.bookWindow.contentView?.addSubview(field)
        _ = two.book.bookWindow.makeFirstResponder(field)
        let editor = try XCTUnwrap(two.book.bookWindow.firstResponder as? NSTextView)
        editor.insertText("word", replacementRange: editor.selectedRange())
        try await offers(true, false, two.book)
        press("undo", one.book)
        try await wait(for: "the copy is gone") { self.ids(one.book) == before }
        try await offers(false, true, one.book)
        XCTAssertEqual(editor.string, "word")
        _ = two.book.bookWindow.makeFirstResponder(nil)
        field.removeFromSuperview()
        try await offers(false, false, two.book)
        XCTAssertEqual(ids(two.book), before)
    }

    // MARK: Spreads

    func testTheMenuBarTheSidebarAndTheRulesAgreeAndASpreadIsAskedAgain() async throws {
        let (document, book) = try await open(starterBook())
        try await sheetsShown(book)
        let sheets = ids(book)
        for sheet in [0, 1, 2, sheets.count - 1] {
            book.goToSheet(sheet)
            try agree(book, sheets[sheet])
        }
        XCTAssertEqual(sheets[0], ".cover")
        let number = await document.session.current.number
        for command in Self.commands where command != .newSpread { book.sidebar.perform(command, on: [".cover"]) }
        book.sidebar.perform(.move(after: nil), on: [sheets[2]])
        book.sidebar.perform(.move(after: "gone"), on: [sheets[2]])
        // As from a menu that was opened while the book had this spread.
        book.sidebar.perform(.delete, on: ["gone"])
        book.sidebar.model.onCommand?(.delete, [sheets[2], "gone"])
        book.sidebar.model.onCommand?(.chooseLayout("no-such-layout"), [sheets[2]])
        await document.editing.whenDone()
        let after = await document.session.current.number
        XCTAssertEqual(after, number)
        XCTAssertEqual(ids(book), sheets)
        XCTAssertEqual(document.editing.refusals.count, 0, "Nothing reached the book: " + document.editing.refusals.words)
    }

    /// Another window, a sync or an agent orders the sheets anew or deletes one, while several are selected and a menu is open.
    func testTheMenusStayWithTheirSpreadsInAnotherOrderAndWithoutOne() async throws {
        let (document, book) = try await open(starterBook()), list = book.sidebar.sheets
        try await sheetsShown(book)
        let before = ids(book), place = { (id: String) in try XCTUnwrap(self.ids(book).firstIndex(of: id), id) }
        book.goToSheet(try place("coast"))
        list.click(try place("details"), .toggles)
        try agree(book, "both")
        XCTAssertEqual(book.workspace.sheets(for: .delete), before.filter(["coast", "details"].contains))
        XCTAssertEqual(book.workspace.sheets(for: .newSpread), ["details"])

        let opened = try XCTUnwrap(book.sidebar.list.contextMenu(forRow: try place("coast")))
        book.editing.begin { await book.editing.edit([.moveSpread("details", after: "title")], label: "Moved elsewhere", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply) }
        try await wait(for: "the other order") { self.ids(book) != before }
        let after = ids(book)
        XCTAssertEqual(book.workspace.sheets(for: .delete), after.filter(["coast", "details"].contains), "In the order of the book now")
        try agree(book, "both in another order")

        // The menu that was open is still about these two.
        let item = try XCTUnwrap(opened.items.last { $0.title.hasPrefix("Delete") })
        XCTAssertEqual(item.title, "Delete 2 Spreads")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        try await wait(for: "both are gone") { self.ids(book) == after.filter { !["coast", "details"].contains($0) } }
        XCTAssertFalse(list.isGroup)
        try agree(book, "without them")

        // And once more it finds none of them, and takes no other.
        let number = await document.session.current.number
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        await document.editing.whenDone()
        let last = await document.session.current.number
        XCTAssertEqual(last, number)
    }

    /// VoiceOver keeps the element it is on. It stays that of its spread, whatever is moved, added or deleted around it.
    func testAnElementOfTheCanvasIsOfItsSpreadInAnotherOrderAndOfNoneWithoutIt() async throws {
        let (_, book) = try await open(starterBook()), canvas = book.canvas.document
        try await sheetsShown(book)
        try await wait(for: "the captions") { canvas.captions.count == self.ids(book).count }
        func elements() throws -> [NSAccessibilityElement] { try XCTUnwrap(canvas.accessibilityChildren() as? [NSAccessibilityElement]) }
        func label(_ id: String) throws -> String { canvas.captions[try XCTUnwrap(ids(book).firstIndex(of: id))].title }
        func change(_ command: SpreadCommand, _ id: String, line: UInt = #line) async throws {
            let before = ids(book)
            XCTAssertTrue(SpreadCommandRules.allows(command, on: [id], in: book.spreadContext), "\(command)", line: line)
            book.ask(command, try XCTUnwrap(before.firstIndex(of: id)))
            try await wait(for: "the sheets after \(command)", line: line) { self.ids(book) != before }
            try await sheetsShown(book)
        }
        let coast = try elements()[XCTUnwrap(ids(book).firstIndex(of: "coast"))]
        try await change(.moveDown, "coast")
        try await wait(for: "its name") { try coast.accessibilityLabel() == label("coast") }
        XCTAssertTrue(try elements()[XCTUnwrap(ids(book).firstIndex(of: "coast"))] === coast)
        XCTAssertTrue(coast.accessibilityPerformPress())
        XCTAssertEqual(book.selectedSpread, "coast")

        book.choose(try XCTUnwrap(ids(book).firstIndex(of: "title")))
        try await change(.duplicate, "details")
        XCTAssertTrue(coast.accessibilityPerformPress())
        XCTAssertEqual(book.selectedSpread, "coast")

        try await change(.delete, "coast")
        let selected = book.selectedSpread
        XCTAssertFalse(coast.accessibilityPerformPress())
        XCTAssertNil(coast.accessibilityLabel())
        XCTAssertEqual(book.selectedSpread, selected)
    }

    private static let commands: [SpreadCommand] = [.newSpread, .duplicate, .delete, .moveUp, .moveDown, .moveToStart, .moveToEnd, .swapPages]
    /// The Book menu, the buttons above the list and the menu of the selected sheet offer the same.
    private func agree(_ book: BookWindowController, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let header = book.sidebar.model.header
        for command in Self.commands {
            let item = NSMenuItem(title: "", action: #selector(BookWindowController.runSpreadCommand(_:)), keyEquivalent: "")
            item.representedObject = command
            XCTAssertEqual(book.validateMenuItem(item), book.allows(command), "\(what): \(command)", file: file, line: line)
        }
        for action in SidebarHeaderModel.Action.allCases { XCTAssertEqual(header.allows(action), book.allows(action.command), "\(what): \(action)", file: file, line: line) }
        guard let row = book.sidebar.sheets.currentIndex, let menu = book.sidebar.list.contextMenu(forRow: row) else { return }
        let several = book.workspace.sheets(for: .delete).count
        for (title, command) in [("New Spread", .newSpread), (SpreadCommandRules.title("Duplicate", for: several), .duplicate), ("Move Up", .moveUp), ("Move Down", .moveDown),
                                 ("Move to Start", .moveToStart), ("Move to End", .moveToEnd), (SpreadCommandRules.title("Delete", for: several), .delete)] as [(String, SpreadCommand)] {
            XCTAssertEqual(menu.items.first { $0.title == title }?.isEnabled, book.allows(command), "\(what): \(title)", file: file, line: line)
        }
    }

    // MARK: Assets

    func testLocateIsForAPhotoThatCannotBeHadAndNotForOneThatLoads() async throws {
        let (_, book) = try await open(starterBook()), strip = book.assetStrip
        let shown = try XCTUnwrap(book.assets)
        // As if they had been read from the book.
        func show(_ assets: AssetState) {
            book.assetSource.latest = assets
            strip.model.apply(assets)
        }
        func become(_ state: PictureReport.State) {
            var photos = shown.photos
            guard let index = photos.firstIndex(where: { $0.source == "hiker" }) else { return XCTFail("No such photo") }
            (photos[index].state, photos[index].repairs) = (state, [.locate, .locateFolder])
            show(AssetState(photos: photos, texts: shown.texts, files: shown.files, fileTypes: shown.fileTypes, book: shown.book, importMode: shown.importMode))
        }
        func repairs() -> [String] { (strip.contextMenu()?.items.map(\.title) ?? []).filter { ["Locate…", "Locate Folder…", "Retry"].contains($0) } }
        func menuRepairs() -> [Bool] {
            [#selector(AssetOperationsController.retrySources), #selector(AssetOperationsController.locateMissingAssets), #selector(AssetOperationsController.locateChosenAsset)]
                .map { book.assetOperations.validateMenuItem(NSMenuItem(title: "", action: $0, keyEquivalent: "")) }
        }
        var located: [String] = []
        strip.onCommand = { if $0 == .locate { located += $1.map(\.source) } }
        strip.model.setTab(.photo)
        strip.select(ids: ["hiker"])

        become(.pending)
        XCTAssertEqual(strip.selectedIDs, ["hiker"])
        XCTAssertEqual(repairs(), [], "It is loading")
        XCTAssertEqual(menuRepairs(), [false, false, false], "Menu bar Assets repair items stay disabled while loading")
        become(.unreadable)
        XCTAssertEqual(repairs(), ["Locate…", "Locate Folder…"])
        XCTAssertEqual(menuRepairs(), [true, true, true], "Menu bar Assets repair items enable on failure")
        let locate = try XCTUnwrap(strip.contextMenu()?.items.first { $0.title == "Locate…" } as? AssetMenuItem)
        locate.fire()
        XCTAssertEqual(located, ["hiker"])
        become(.available)
        XCTAssertEqual(repairs(), [], "It is back")
        XCTAssertEqual(menuRepairs(), [false, false, false], "Menu bar Assets repair items disable after recovery")
        locate.fire()
        XCTAssertEqual(located, ["hiker"], "The menu was open while the photo came back")

        // When a photo and a text share the same ID, menu validation and execution must use (kind, id) rather than colliding.
        var photos = shown.photos
        guard let index = photos.firstIndex(where: { $0.source == "hiker" }) else { return XCTFail("No such photo") }
        (photos[index].state, photos[index].repairs) = (.unreadable, [.locate, .locateFolder])
        let sameIDText = AssetItem(.text(.init(excerpt: "", words: 0)), source: "hiker", name: "Same ID text", fileName: "hiker.md", provider: .linked, state: .available, repairs: [.locate, .locateFolder])
        show(AssetState(photos: photos, texts: shown.texts + [sameIDText], files: shown.files, fileTypes: shown.fileTypes, book: shown.book, importMode: shown.importMode))
        strip.model.setTab(.photo)
        strip.select(ids: ["hiker"])
        XCTAssertEqual(menuRepairs(), [true, true, true], "Shared ID on another asset kind must not disable Locate… for the selected photo")

        // Flip: photo is available, text with the same ID is unreadable; selecting the text on the Texts tab enables Locate….
        photos[index].state = .available
        var brokenText = sameIDText
        brokenText.state = .missing
        show(AssetState(photos: photos, texts: shown.texts + [brokenText], files: shown.files, fileTypes: shown.fileTypes, book: shown.book, importMode: shown.importMode))
        strip.model.setTab(.text)
        strip.select(ids: ["hiker"])
        XCTAssertEqual(menuRepairs(), [true, true, true], "Selecting the broken text with a shared photo ID must enable Locate…")
    }

    /// ↩, VoiceOver and a drop do the same edit, each one step of Undo.
    func testAPhotoIsPlacedWithoutADrag() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), strip = book.assetStrip
        func page() throws -> NSDictionary {
            let spreads = try XCTUnwrap(project(of: folder)["spreads"] as? [[String: Any]]), details = try XCTUnwrap(spreads.first { $0["id"] as? String == "details" })
            return try XCTUnwrap((details["pages"] as? [String: Any])?["right"] as? NSDictionary)
        }
        /// One edit, what the page is then, and the page as it was after one step back.
        func placed(_ how: String, _ act: () throws -> Void) async throws -> NSDictionary {
            let before = try page(), number = await document.session.current.number
            XCTAssertFalse(document.editing.canUndo, how)
            try act()
            try await wait(for: how) { try !document.hasUnsavedEdits && page() != before }
            let after = try page(), now = await document.session.current.number
            XCTAssertEqual(now, number + 1, how + " is one edit")
            try await offers(true, false, book)
            press("undo", book)
            try await wait(for: "Undo of " + how) { try !document.hasUnsavedEdits && page() == before }
            XCTAssertFalse(document.editing.canUndo, how + " is one step of Undo")
            try await wait(for: "the page after " + how) { book.editorShowsSheet && book.pending == nil && !book.previews.hasChangesToDraw }
            return after
        }
        try await select("details", book)
        book.choosePage(.right)
        strip.model.setTab(.photo)
        // As a click, which gives the panel the keys.
        strip.select(ids: ["hiker"])
        strip.tiles.click("hiker")
        XCTAssertTrue(try XCTUnwrap(book.bookWindow.firstResponder as? NSView).isDescendant(of: strip))

        let byKey = try await placed("↩") { try self.returnKey(book) }
        XCTAssertEqual(((byKey["boxes"] as? [String: Any])?["third"] as? [String: Any])?["photo"] as? String, "hiker", "The first empty box: \(byKey)")

        // Any tile has the action, also one that is not selected.
        strip.tiles.clickBeside()
        XCTAssertEqual(strip.selectedIDs, [])
        try await wait(for: "the tile’s action") { self.placeAction("hiker", strip) != nil }
        let byVoiceOver = try await placed("the tile’s action") { try XCTUnwrap(self.placeAction("hiker", strip))() }
        XCTAssertEqual(byVoiceOver, byKey)

        try await wait(for: "where the boxes are") { book.livePlaces["details"]?.places.contains { $0.id == "third" } == true }
        let byDrop = try await placed("a drop") {
            let box = try XCTUnwrap(book.livePlaces["details"]?.places.first { $0.id == "third" }), sheet = book.canvas.document.sheetFrames[book.requested]
            let point = NSPoint(x: sheet.minX + (box.x + box.width / 2) * sheet.width, y: sheet.minY + (box.y + box.height / 2) * sheet.height)
            XCTAssertTrue(book.canvasDropped(.assets([DraggedAsset(kind: .photo, id: "hiker")]), at: book.canvas.document.convert(point, to: nil)))
        }
        XCTAssertEqual(byDrop, byKey)

        // A book for reading only has neither.
        strip.tiles.click("hiker")
        strip.isReadOnly = true
        try await wait(for: "no action") { self.placeAction("hiker", strip) == nil }
        let number = await document.session.current.number
        try returnKey(book)
        await document.editing.whenDone()
        let after = await document.session.current.number
        XCTAssertEqual(after, number)
        XCTAssertEqual(strip.contextMenu()?.items.first { $0.title == "Place on Current Spread" }?.isEnabled, false)
    }
}

private extension CommandRulesAppTests {
    /// The toolbar, its button and the Edit menu of a window have the same.
    func offers(_ undo: Bool, _ redo: Bool, _ book: BookWindowController, line: UInt = #line) async throws {
        let bar = menus(book.bookWindow), chrome = book.chrome
        func button(_ id: String) -> Bool? { book.bookWindow.toolbar?.items.first { $0.itemIdentifier.rawValue == "imageflow." + id }?.isEnabled }
        func redoItem() throws -> NSMenuItem { try XCTUnwrap(bar.items("Edit").first { $0.action == #selector(BookDocumentWindow.redoBook(_:)) }) }
        try await wait(for: "Undo \(undo) and Redo \(redo) in the toolbar and the menu", within: 10, line: line) {
            try [chrome.canUndo, chrome.canRedo] == [undo, redo] && [button("undo"), button("redo")] == [undo, redo] && [bar.isOffered(bar.undo()), bar.isOffered(redoItem())] == [undo, redo]
        }
    }
    /// The button of the toolbar.
    func press(_ id: String, _ book: BookWindowController, line: UInt = #line) {
        guard let item = book.bookWindow.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == "imageflow." + id }), let action = item.action else { return XCTFail("No button " + id, line: line) }
        XCTAssertTrue(NSApp.sendAction(action, to: item.target, from: item), line: line)
    }

    func ids(_ book: BookWindowController) -> [String] { book.workspace.sheets?.ids ?? [] }
    func sheetsShown(_ book: BookWindowController) async throws {
        try await wait(for: "the sheets on the canvas") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == self.ids(book).count }
    }
    func select(_ id: String, _ book: BookWindowController) async throws {
        try await sheetsShown(book)
        book.choose(try XCTUnwrap(ids(book).firstIndex(of: id), id))
        try await wait(for: id + " in the page", within: 60) {
            book.editorShowsSheet && book.pending == nil && book.selectedSpread == id && book.inspector.sections.parameters.state.spreadId == id
        }
    }

    func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    func returnKey(_ book: BookWindowController) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.bookWindow.windowNumber, context: nil,
                                                   characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        try XCTUnwrap(book.bookWindow.firstResponder).keyDown(with: event)
    }
    /// What the action of the photo's tile for VoiceOver, Switch Control and Voice Control does; nil where the tile has none. SwiftUI makes the elements of accessibility only for a client
    /// of it, so the test asks the tile's model, which the view's action calls.
    func placeAction(_ photo: String, _ strip: AssetStripView) -> (() -> Void)? {
        for tile in strip.tiles.shown where tile.id.id == photo {
            if case .photo(let model) = tile.content, model.canPlace { return model.place }
        }
        return nil
    }
}
#endif
