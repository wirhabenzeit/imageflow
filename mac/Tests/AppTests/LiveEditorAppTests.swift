#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowLiveEditor
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowUI
import XCTest

/// What the app owns of the live editor (#809): what is typed and left at once, the backups of it, the picture of a sheet that leaves, and the menus and captions that the page only asks for.
/// The rules alone are in LiveEditorTests and BookDraftsTests, without a window.
@MainActor
final class LiveEditorAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "contents", "coast", "headlands"] }

    // MARK: What is typed and left at once (#590)

    /// Keys, and a click on another sheet in the same turn, sheet after sheet: each text is in the book as it was typed, as one step of Undo each.
    func testTextsTypedSheetAfterSheetAreAllInTheBookAndUndone() async throws {
        let (folder, document, book) = try await opened(), before = try (heading("title", folder), heading("coast", folder))
        for (sheet, text, next) in [("title", "One", "coast"), ("coast", "Two", "title"), ("title", "Three", "contents")] {
            try await show(sheet, book)
            try await openHeading(book)
            // All of it, and what is typed in its place.
            book.key("a", 0, .command)
            for letter in text { book.key(String(letter), 0) }
            try book.clickInList(next)
        }
        try await wait(for: "the last sheet") { isLive(book) && book.selectedSpread == "contents" }
        try await written(document)
        XCTAssertEqual(try [heading("title", folder), heading("coast", folder)], ["Three", "Two"])
        for (title, coast) in [("One", "Two"), ("One", before.1), (before.0, before.1)] {
            let number = await document.session.current.number
            document.undo()
            try await wait(for: "one step back") { await document.session.current.number != number }
            try await written(document)
            XCTAssertEqual(try [heading("title", folder), heading("coast", folder)], [title, coast])
        }
        XCTAssertFalse(document.editing.canUndo, "There are as many steps as texts")
    }

    /// An input method still composes when another sheet is clicked: what it shows is in the book, once.
    func testACompositionIsInTheBookWhenAnotherSheetIsClicked() async throws {
        let (folder, document, book) = try await opened()
        try await show("title", book)
        try await openHeading(book)
        book.key("a", 0, .command)
        book.key("x", 0)
        book.compose("にほ")
        try book.clickInList("coast")
        try await wait(for: "the other sheet") { isLive(book) && book.selectedSpread == "coast" }
        try await written(document)
        XCTAssertEqual(try heading("title", folder), "xにほ")
        document.undo()
        try await wait(for: "it is undone as one step") { !document.editing.canUndo && document.editing.canRedo }
    }

    /// The page is busy, and answers only once the user has gone through three sheets.
    func testATextIsInTheBookThoughThePageAnswersLate() async throws {
        let (folder, document, book) = try await opened()
        try await show("title", book)
        try await openHeading(book)
        try await book.run("setTimeout(() => { for (const end = Date.now() + 1500; Date.now() < end;); }, 0)")
        book.key("a", 0, .command)
        book.insert("Late")
        book.compose("に")
        for next in ["coast", "headlands", "contents"] { try book.clickInList(next) }
        try await wait(for: "the last sheet", within: 60) { isLive(book) && book.selectedSpread == "contents" }
        try await written(document)
        XCTAssertEqual(try heading("title", folder), "Lateに")
    }

    /// The book does not hear of the text: the sheet stays, with the editor open and the text in it, and has it once the book answers.
    func testATextThatCannotBeFinishedStaysInItsEditor() async throws {
        let (folder, document, book) = try await opened(), user = Answers(), before = try heading("title", folder)
        user.button = .alertThirdButtonReturn
        try await show("title", book)
        try await openHeading(book)
        try await answers(false, book)
        book.key("a", 0, .command)
        book.insert("Kept")
        try await user.whileAsked {
            try book.clickInList("coast")
            try await wait(for: "the user is asked", within: 60) { user.alerts.count == 1 }
        }
        try await wait(for: "the sheet stays") { book.selectedSpread == "title" && book.active == book.requested }
        let typed = try await draft(book)
        XCTAssertEqual(typed, "Kept")
        XCTAssertEqual(try heading("title", folder), before)
        try await answers(true, book)
        try book.clickInList("coast")
        try await wait(for: "the other sheet", within: 60) { isLive(book) && book.selectedSpread == "coast" }
        try await written(document)
        XCTAssertEqual(try heading("title", folder), "Kept")
    }

    // MARK: Backups

    /// The renderer ends right after a key, long before the backup is written by itself: the next editor of the text offers it, and the bar of the app puts it in.
    func testATextIsOfferedAgainWhenItsPageWasLost() async throws {
        let (folder, document, book) = try await opened(), before = try heading("title", folder)
        try await show("title", book)
        try await openHeading(book)
        book.key("a", 0, .command)
        book.insert("Rescued")
        try await wait(for: "the app has heard of it") { book.editBarState.draft?.text == "Rescued" }
        try XCTUnwrap(book.page).pageEnded()
        try await show("coast", book)
        try await show("title", book)
        XCTAssertEqual(try heading("title", folder), before, "The book does not have it by itself")
        try await openHeading(book)
        try await wait(for: "the bar offers it") { book.editorBridge.livePage?.recovered?.text == "Rescued" }
        let offered = try XCTUnwrap(book.editBar.settings.recovered)
        XCTAssertNotNil(EditBarNote(book.editBarState, offered), "The bar says so")
        book.editBar.settings.onRecovered?(offered, true)
        try await wait(for: "it is in the field") { try await self.draft(book) == "Rescued" }
        try book.clickInList("coast")
        try await wait(for: "the other sheet") { isLive(book) && book.selectedSpread == "coast" }
        try await written(document)
        XCTAssertEqual(try heading("title", folder), "Rescued")
        // The book has it: nobody is asked again.
        try await show("title", book)
        try await openHeading(book)
        XCTAssertNil(book.editorBridge.livePage?.recovered)
    }

    // MARK: The picture of a sheet that leaves (#539)

    /// The page is stuck while the picture is taken. It ends in time, and the page shows its editors again once it goes on.
    func testAPictureOfAStuckPageEndsInTimeAndLeavesThePageAsItWas() async throws {
        let (_, _, book) = try await opened()
        try await show("headlands", book)
        let page = try XCTUnwrap(book.editorBridge.livePage)
        try await book.run("setTimeout(() => { for (const end = Date.now() + 1500; Date.now() < end;); }, 0)")
        let began = ContinuousClock.now
        do {
            _ = try await SheetCapture(of: page, limits: .init(ready: .milliseconds(300), picture: .milliseconds(300), end: .milliseconds(300))).take("headlands", nil)
            XCTFail("A page that answers nothing was pictured")
        } catch {}
        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(1400), "It waited for the page")
        try await wait(for: "the page hides nothing") { try await book.evaluate("!document.querySelector('[data-capturing]')", as: Bool.self) }
        let preview = try await SheetCapture(of: page).take("headlands", nil)
        XCTAssertGreaterThan(preview.png.count, 10_000, "The next picture is one")
    }

    /// The renderer ends while Chromium takes the picture: the call ends at once and not with its time, and the next sheet opens.
    func testAPictureEndsWithTheRenderer() async throws {
        let (_, _, book) = try await opened()
        try await show("headlands", book)
        let page = try XCTUnwrap(book.editorBridge.livePage), view = try XCTUnwrap(book.browser.flatMap(book.engine.page)), place = CGRect(x: 0, y: 0, width: 400, height: 200)
        try await book.run("setTimeout(() => { for (const end = Date.now() + 8000; Date.now() < end;); }, 0)")
        let began = ContinuousClock.now
        let picture = Task { try await view.picture(of: place) }
        try await Task.sleep(for: .milliseconds(200))
        for process in try renderers() { kill(process, SIGKILL) }
        do { _ = try await picture.value; XCTFail("A page that is gone was pictured") } catch {}
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(5))
        try await wait(for: "the app knows") { page.channel.hasEnded }
        try await show("coast", book)
        XCTAssertFalse(book.editorBridge.livePage === page)
        try await wait(for: "its preview is still there") { book.canvas.document.sheets.allSatisfy(\.isReadable) }
    }

    // MARK: What the page asks the app for

    func testTheMenuOfAPhotoIsTheAppsAndEditsTheBook() async throws {
        let (folder, document, book) = try await opened()
        try await show("coast", book)
        func menu() async throws -> NSMenu {
            book.pageMenu.close()
            try await book.run("window.__imageflowChannel.request('contextMenu', { spread: 'coast', isEditing: false, box: { kind: 'photo', id: 'hero', canCrop: true } })")
            try await wait(for: "the menu") { book.pageMenu.menu != nil }
            return book.pageMenu.menu!
        }
        let titles = try await menu().items.filter { !$0.isSeparatorItem }.map(\.title)
        for title in ["Choose Photo File…", "Adjust Crop", "Reset Crop", "Edit Caption…", "Rotate Left", "Rotate Right", "Flip Horizontally", "Flip Vertically", "Remove Photo", "Show in Assets"] { XCTAssertTrue(titles.contains(title), "\(title) is not among \(titles)") }
        try await menu().choose("Rotate Right")
        try await wait(for: "the edit") { document.editing.undoLabel == "Photo rotated right" }
        try await written(document)
        XCTAssertEqual(try hero("coast", folder)?["rotation"] as? Double, 90)

        // The box has another photo by the time the entry is chosen: it is not the one that was clicked on.
        let open = try await menu()
        document.undo()
        try await wait(for: "the book is as before") { document.editing.canRedo }
        let now = await document.session.current, number = now.number, cleared = await document.editing.edit([.clearBox(BoxPlace("hero", of: "coast"))], label: "Cleared", basedOn: now.snapshot.revision)
        XCTAssertTrue(cleared)
        open.choose("Flip Vertically")
        try await written(document)
        let after = await document.session.current.number
        XCTAssertEqual(after, number + 1, "Only the photo was removed")
    }

    /// The caption is typed in a popover of the app. A click on another sheet saves it, and it is one step of Undo.
    func testACaptionIsTypedInTheAppAndSavedWhenAnotherSheetIsClicked() async throws {
        let (folder, document, book) = try await opened(), photo = try XCTUnwrap(hero("coast", folder)?["photo"] as? String)
        func caption() throws -> String? { (try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("photos.json"))) as? [String: [String: Any]])?[photo]?["caption"] as? String }
        let before = try caption()
        try await show("coast", book)
        try await book.run("window.__imageflowChannel.request('editCaption', { spread: 'coast', box: 'hero' })")
        try await wait(for: "the field") { book.caption.editor != nil }
        let editor = try XCTUnwrap(book.caption.editor)
        XCTAssertEqual(editor.before, before ?? "")
        editor.text = "Typed in the app"
        XCTAssertTrue(book.isUserAtWork, "An agent waits for it")
        try book.clickInList("title")
        try await wait(for: "the other sheet") { isLive(book) && book.selectedSpread == "title" }
        XCTAssertNil(book.caption.editor)
        try await written(document)
        XCTAssertEqual(try caption(), "Typed in the app")
        document.undo()
        try await wait(for: "one step takes it back") { !document.editing.canUndo && document.editing.canRedo }
        try await written(document)
        XCTAssertEqual(try caption(), before)
    }

    /// ⌘W is for the popover first, as anywhere on the Mac, and for the book after it. The caption is saved with the first.
    func testACaptionIsSavedWhenTheBookIsClosed() async throws {
        let (folder, document, book) = try await opened(), photo = try XCTUnwrap(hero("coast", folder)?["photo"] as? String)
        book.caption.open(BoxPlace("hero", of: "coast"))
        try await wait(for: "the field") { book.caption.editor != nil }
        book.caption.editor?.text = "Typed and closed"
        book.bookWindow.performClose(nil)
        try await wait(for: "the popover is gone") { book.caption.editor == nil }
        try await close(document)
        let photos = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("photos.json"))) as? [String: [String: Any]]
        XCTAssertEqual(photos?[photo]?["caption"] as? String, "Typed and closed")
    }

    /// Cut off in the middle of a word, as by a crash: the field offers the text when it is opened again.
    func testACaptionThatWasNotSavedIsOfferedAgain() async throws {
        let (_, _, book) = try await opened()
        func open() async throws -> CaptionEditor {
            book.caption.open(BoxPlace("hero", of: "coast"))
            try await wait(for: "the field") { book.caption.editor != nil }
            return book.caption.editor!
        }
        try await show("coast", book)
        try await open().text = "Half a cap"
        book.caption.close()
        let again = try await open()
        XCTAssertEqual(again.recovered?.text, "Half a cap")
        again.answer(isTaken: true)
        XCTAssertEqual(again.text, "Half a cap")
        XCTAssertNil(again.recovered)
        let problem = await again.finish()
        XCTAssertNil(problem)
        let last = try await open()
        XCTAssertEqual(last.before, "Half a cap")
        XCTAssertNil(last.recovered, "The book has it")
        last.cancel()
    }
}

private extension LiveEditorAppTests {
    func opened() async throws -> (folder: URL, document: BookDocument, book: BookWindowController) {
        let folder = try starterBook(), (document, book) = try await open(folder)
        try await wait(for: "the sheets", within: 60) { book.previewTask == nil && isLive(book) && book.canvas.document.sheetFrames.count == book.workspace.sheets?.ids.count }
        return (folder, document, book)
    }
    func isLive(_ book: BookWindowController) -> Bool { book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 && book.page?.isConnected == true }
    func show(_ sheet: String, _ book: BookWindowController) async throws {
        if book.selectedSpread != sheet { try book.clickInList(sheet) }
        try await wait(for: sheet + " in the page and the panels", within: 60) { isLive(book) && book.selectedSpread == sheet && book.inspector.sections.parameters.state.spreadId == sheet }
    }
    func openHeading(_ book: BookWindowController) async throws {
        let contents = book.inspector.sections.contents
        func isHeading(_ item: InspectorContentItem) -> Bool { if case .marked(let edits, _) = item.kind { edits.contains { $0.hasSuffix("heading") } } else { false } }
        try await wait(for: "the row of the heading") { contents.items.contains(where: isHeading) }
        contents.onSelect?(try XCTUnwrap(contents.items.first(where: isHeading)))
        try await wait(for: "the text is open") { book.editBarState.kind == .text && book.editBarState.takesText }
        // A click on the text, which this stands for, gives the page the keyboard.
        book.bookWindow.makeFirstResponder(book.browser)
        try await wait(for: "the text has the keys") { book.pageTyping }
        XCTAssertFalse(try menus(book.bookWindow).offers("Edit", "Find", "Find…"), "⌘F does not take the keys from a text on the page")
    }
    func draft(_ book: BookWindowController) async throws -> String { try await book.evaluate("window.__imageflowEditBar.getState().draft?.text ?? ''", as: String.self) }
    /// Whether the page's edits come to the app.
    func answers(_ yes: Bool, _ book: BookWindowController) async throws {
        try await book.run("""
        const channel = window.__imageflowChannel, request = window.__request ??= channel.request;
        channel.request = (kind, ...rest) => \(yes) || kind !== 'requestEdit' ? request.call(channel, kind, ...rest)
          : Promise.reject(Object.assign(new Error('No answer.'), { code: 'timeout' }));
        """)
    }
    func written(_ document: BookDocument) async throws {
        await document.editing.whenDone()
        try await wait(for: "the book on the disk") { await !document.session.current.hasUnsavedEdits }
    }
    func spread(_ id: String, _ folder: URL) throws -> [String: Any] { try XCTUnwrap((project(of: folder)["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == id }, id) }
    func heading(_ id: String, _ folder: URL) throws -> String { (try spread(id, folder)["params"] as? [String: Any])?["heading"] as? String ?? "" }
    func hero(_ id: String, _ folder: URL) throws -> [String: Any]? { (try spread(id, folder)["boxes"] as? [String: Any])?["hero"] as? [String: Any] }
    /// Chromium's processes for pages, which are the app's own children.
    func renderers() throws -> [pid_t] {
        let list = Process(), output = Pipe()
        (list.executableURL, list.arguments, list.standardOutput) = (URL(fileURLWithPath: "/bin/ps"), ["-axww", "-o", "pid=,ppid=,command="], output)
        try list.run()
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2)
            return parts.count == 3 && Int32(parts[1]) == getpid() && parts[2].contains("--type=renderer") ? Int32(parts[0]) : nil
        }
    }
}

private extension NSMenu {
    @MainActor func choose(_ title: String) {
        guard let item = items.first(where: { $0.title == title }) else { return XCTFail("No " + title) }
        XCTAssertTrue(item.isEnabled, title)
        _ = item.target?.perform(item.action, with: item)
    }
}

private extension BookWindowController {
    func evaluate<Value: Decodable>(_ expression: String, as type: Value.Type) async throws -> Value {
        let answer = try await engine.evaluate(XCTUnwrap(browser), "(async () => JSON.stringify(await (\(expression)) ?? null))()")
        return try JSONDecoder().decode(type, from: Data(XCTUnwrap(answer).utf8))
    }
    func run(_ statements: String) async throws { _ = try await evaluate("(async () => { \(statements)\n return true; })()", as: Bool.self) }

    /// As a click on the list of sheets does: it has the keyboard from then on.
    func clickInList(_ sheet: String) throws {
        let index = try XCTUnwrap(workspace.index(of: sheet), sheet)
        bookWindow.makeFirstResponder(nil)
        sidebar.sheets.click(index, .only)
    }
    /// A key as AppKit gives it to the view that has the keyboard; with ⌘ the view and then the menu bar are asked first.
    func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code) else { continue }
            if type == .keyUp { bookWindow.firstResponder?.keyUp(with: event)
            } else if !flags.contains(.command) || browser?.performKeyEquivalent(with: event) != true && NSApp.mainMenu?.performKeyEquivalent(with: event) != true { bookWindow.firstResponder?.keyDown(with: event) }
        }
    }
    func insert(_ text: String) { bookWindow.firstResponder?.insertText(text) }
    /// An input method shows this and has not entered it.
    func compose(_ text: String) {
        (bookWindow.firstResponder as? NSTextInputClient)?.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}
#endif
