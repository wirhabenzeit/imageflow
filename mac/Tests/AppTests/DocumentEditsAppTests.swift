#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowUI
import XCTest

/// A book as a user edits it: by the sidebar, the layout picker, the Inspector and the page of its window, each edit compared with what is on the disk (mac/checks/swift-document-edits.mjs).
@MainActor
final class DocumentEditsAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "contents", "coast", "arriving", "headlands", "settlements", "notebook", "weather", "closing"] }

    // MARK: Spreads

    func testASpreadIsAddedDuplicatedAndDeletedAndUndoBringsAllBack() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder), before = ids(book), sheet = try XCTUnwrap(before.firstIndex(of: "coast"))
        try await select("coast", book)
        func selected() -> String { ids(book)[book.requested] }
        func undone(_ what: String) async throws {
            try await edit("undo of " + what, document) { document.undo() }
            try await wait(for: "the spread that was selected") { ids(book) == before && selected() == "coast" }
            assertSame(try project(of: folder), start, what)
        }
        let list = book.sidebar.model
        try await edit("add", document) { book.ask(.newSpread, sheet) }
        XCTAssertEqual(document.editing.undoLabel, "Spread added")
        try await wait(for: "the new one is selected") { ids(book).count == before.count + 1 && book.requested == sheet + 1 }
        XCTAssertFalse(before.contains(selected()))
        XCTAssertEqual(try spreads(folder).count, before.filter { $0 != ".cover" }.count + 1)
        try await undone("add")

        try await edit("duplicate", document) { book.ask(.duplicate, sheet) }
        XCTAssertEqual(document.editing.undoLabel, "Spread duplicated")
        try await wait(for: "the copy is selected") { ids(book).count == before.count + 1 && book.requested == sheet + 1 }
        var copy = try spread(selected(), folder)
        copy["id"] = "coast"
        assertSame(copy, try spread("coast", folder), "The copy has all of it")
        try await undone("duplicate")

        try await edit("delete", document) { book.ask(.delete, sheet) }
        XCTAssertEqual(document.editing.undoLabel, "Spread deleted")
        try await wait(for: "the one that follows is selected") { ids(book) == before.filter { $0 != "coast" } && selected() == before[sheet + 1] }
        try await undone("delete")
        try await assertPageHasTheBook(book, folder)
    }

    func testSpreadsAreMovedByTheSidebarOneByOneAndTogether() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder), before = ids(book), sheet = try XCTUnwrap(before.firstIndex(of: "coast")), list = book.sidebar.model
        try await select("coast", book)
        func moved(_ what: String, to at: Int, _ act: () -> Void) async throws {
            try await edit(what, document, act)
            var expected = before.filter { $0 != "coast" }
            expected.insert("coast", at: at)
            try await wait(for: what + ": the sheet goes along") { ids(book) == expected && book.requested == at }
            XCTAssertEqual(try spreads(folder), expected.filter { $0 != ".cover" }, what)
            XCTAssertEqual(document.editing.undoLabel, "Spread moved")
            try await edit("undo of " + what, document) { document.undo() }
            try await wait(for: "the order of before") { ids(book) == before }
            assertSame(try project(of: folder), start, what)
        }
        let movable = try XCTUnwrap(book.workspace.sheets).rows.map(\.isMovable)
        try await moved("a drag down", to: sheet + 2) { book.ask(.move(after: before[sheet + 2]), sheet) }
        try await select("coast", book)
        try await moved("to the start", to: try XCTUnwrap(movable.firstIndex(of: true))) { book.ask(.moveToStart, sheet) }
        try await select("coast", book)
        try await moved("to the end", to: try XCTUnwrap(movable.lastIndex(of: true))) { book.ask(.moveToEnd, sheet) }

        try await edit("two are deleted", document) { list.onCommand?(.delete, ["coast", "headlands"]) }
        XCTAssertEqual(document.editing.undoLabel, "2 spreads deleted")
        XCTAssertEqual(try spreads(folder), before.filter { ![".cover", "coast", "headlands"].contains($0) })
        try await edit("undo of both", document) { document.undo() }
        assertSame(try project(of: folder), start, "One step brings both back")
    }

    func testThePagesOfASpreadAreSwapped() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder), before = try spread("arriving", folder)
        try await select("arriving", book)
        let sheet = book.requested
        XCTAssertEqual(book.workspace.sheets?.rows[sheet].canSwapPages, true)
        XCTAssertEqual(book.workspace.sheets?.rows[try XCTUnwrap(ids(book).firstIndex(of: "coast"))].canSwapPages, false, "One layout for the whole spread")
        try await edit("swap", document) { book.ask(.swapPages, sheet) }
        XCTAssertEqual(document.editing.undoLabel, "Pages swapped")
        let old = try XCTUnwrap(before["pages"] as? [String: Any]), new = try XCTUnwrap(spread("arriving", folder)["pages"] as? [String: Any])
        assertSame(new["left"], old["right"], "left")
        assertSame(new["right"], old["left"], "right")
        XCTAssertEqual(book.requested, sheet)
        try await edit("undo", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo")
        try await edit("redo", document) { document.redo() }
        assertSame((try spread("arriving", folder)["pages"] as? [String: Any])?["left"], old["right"], "Redo")
        try await assertPageHasTheBook(book, folder)
    }

    // MARK: Layouts and settings

    func testASettingIsAppliedToBothPagesInOneStep() async throws {
        let (folder, document, book) = try await openBook()
        try await select("settlements", book)
        // Both layouts have "align".
        let left = ParameterAddress(sheet: "settlements", page: .left, key: "align"), revision = await document.session.current.snapshot.revision
        try await edit("prepared", document) {
            Task { await document.editing.edit([.switchLayout("settlements", page: .right, to: "photoFramed"), .setParameter(left, to: .text("facing"))], label: "Prepared", basedOn: revision) }
        }
        let form = book.inspector.sections.parameters
        try await wait(for: "the setting of the other page") { form.visibleFields.contains { $0.target == left && $0.facing?.value == .text("own") } }
        let start = try project(of: folder), setting = try XCTUnwrap(form.settings.state(forKey: "align"))
        try await edit("both pages", document) { form.applyToBothPages(setting) }
        XCTAssertEqual(document.editing.undoLabel, setting.field.label + " updated on both pages")
        let pages = try XCTUnwrap(spread("settlements", folder)["pages"] as? [String: [String: Any]])
        for side in ["left", "right"] { XCTAssertEqual((pages[side]?["params"] as? [String: Any])?["align"] as? String, "facing", side) }
        try await wait(for: "no difference") { !setting.differsFromFacing }
        try await edit("undo", document) { document.undo() }
        assertSame(try project(of: folder), start, "One step")
    }

    func testAnotherLayoutIsChosenInThePickerAndInTheSidebar() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder)
        try await select("coast", book)
        let picker = book.inspector.layoutPicker, current = try XCTUnwrap(picker.state.current), span = picker.state.choices.first { $0.id == current }?.span
        let choice = try XCTUnwrap(picker.state.choices.first { $0.allowed && $0.id != current && $0.id != "__blank__" && $0.span == span })
        try await edit("layout", document) { picker.onChoose?(choice.id) }
        XCTAssertEqual(try spread("coast", folder)["definition"] as? String, choice.id)
        XCTAssertEqual(document.editing.undoLabel, choice.label)
        try await wait(for: "the picker follows") { picker.state.current == choice.id }
        try await edit("undo", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo")
        try await wait(for: "the picker follows Undo") { picker.state.current == current }

        // By the menu of a sheet that is not the selected one, which stays.
        let row = try XCTUnwrap(ids(book).firstIndex(of: "weather")), requested = book.requested
        try await edit("layout by the sidebar", document) { book.ask(.chooseLayout(choice.id), row) }
        XCTAssertEqual(try spread("weather", folder)["definition"] as? String, choice.id)
        XCTAssertEqual(book.requested, requested)
        try await edit("undo by the sidebar", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo by the sidebar")
    }

    func testSettingsOfASpreadAndOfTheBookAreOneStepEach() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder)
        try await select("settlements", book)
        let form = book.inspector.sections.parameters, field = try await setting("align", book), first = field.value
        guard case .options(let options) = field.parameter.kind, let other = options.first(where: { $0 != first.text?.text }) else { return XCTFail("\(field.parameter.kind)") }
        func alignment() throws -> String? { (((try spread("settlements", folder)["pages"] as? [String: Any])?["left"] as? [String: Any])?["params"] as? [String: Any])?["align"] as? String }
        try await edit("alignment", document) { set("align", .text(ExactString(other)), book) }
        XCTAssertEqual(try alignment(), other)
        XCTAssertEqual(document.editing.undoLabel, "Alignment updated")
        assertSame(try others(than: "settlements", folder), others(than: "settlements", in: start), "The other spreads stay as they are")
        try await wait(for: "the Inspector shows it") { form.visibleFields.first { $0.target.key.text == "align" }?.value == .text(ExactString(other)) }
        try await edit("undo of the alignment", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo")
        try await wait(for: "the Inspector shows the first again") { form.visibleFields.first { $0.target.key.text == "align" }?.value == first }
        try await edit("redo of the alignment", document) { document.redo() }
        XCTAssertEqual(try alignment(), other)

        // Of the whole book, by its section in the sidebar.
        let settings = book.sidebar.model.settings, aligned = try project(of: folder)
        try await wait(for: "the settings of the book") { settings.visibleFields.contains { $0.target.key.text == "textSize" } }
        try await edit("text size", document) { settings.onChangeParameter?(ParameterAddress(sheet: nil, key: "textSize"), .number(12), settings.basis) }
        XCTAssertEqual((try project(of: folder)["params"] as? [String: Any])?["textSize"] as? Double, 12)
        assertSame(try project(of: folder)["spreads"], aligned["spreads"], "No spread is another")
        try await wait(for: "every sheet is drawn again", within: 60) { !book.previews.hasChangesToDraw && book.workspace.dirtyIDs.isEmpty }
        try await assertPageHasTheBook(book, folder)
        try await edit("undo of the text size", document) { document.undo() }
        assertSame(try project(of: folder), aligned, "Undo of the text size alone")
    }

    func testTheCoverHasSettingsAndNoneOfTheCommandsOfASpread() async throws {
        let (folder, document, book) = try await openBook(), before = ids(book), start = try project(of: folder)
        XCTAssertEqual(before.first, ".cover")
        try await select(".cover", book)
        for command in [.duplicate, .delete, .moveUp, .moveDown, .moveToStart, .moveToEnd, .swapPages] as [SpreadCommand] { XCTAssertFalse(book.allows(command), "\(command)") }
        XCTAssertEqual(book.workspace.sheets?.rows.first?.isMovable, false)
        _ = try await setting("frontFlapText", book)
        try await edit("flap text", document) { set("frontFlapText", .text("On the flap"), book) }
        XCTAssertEqual(document.editing.undoLabel, "Front flap text updated")
        let cover = try XCTUnwrap(project(of: folder)["cover"] as? [String: Any])
        XCTAssertEqual((cover["params"] as? [String: Any])?["frontFlapText"] as? String, "On the flap")
        assertSame(try project(of: folder)["spreads"], start["spreads"], "The spreads")
        XCTAssertEqual(ids(book), before)
        try await edit("undo", document) { document.undo() }
        XCTAssertNil(((try project(of: folder)["cover"] as? [String: Any])?["params"] as? [String: Any])?["frontFlapText"])
        assertSame(try project(of: folder)["spreads"], start["spreads"], "The spreads after Undo")
        // The first spread stands behind it, and goes no further.
        try await select(before[1], book)
        XCTAssertFalse(book.allows(.moveUp))
        XCTAssertTrue(book.allows(.newSpread))
    }

    func testAnEditRightAfterASheetWasSelectedIsOfThatSheet() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder), form = book.inspector.sections.parameters
        for (id, key, value) in [(".cover", "frontFlapText", "Zz"), ("settlements", "align", "")] {
            let sheet = try XCTUnwrap(ids(book).firstIndex(of: id))
            try await select(ids(book)[sheet + 1], book)
            book.choose(sheet)
            XCTAssertFalse(isLive(book), "The page has yet to open it")
            try await wait(for: "its settings") { form.state.spreadId == id && form.visibleFieldKeys.contains(key) }
            var words = value
            if case .options(let options) = try await setting(key, book).parameter.kind { words = try XCTUnwrap(options.first { $0 != form.visibleFields.first { $0.target.key.text == key }?.value.text?.text }) }
            try await edit("an edit while " + id + " is being shown", document) { set(key, .text(ExactString(words)), book) }
            try await wait(for: "the page shows it") { isLive(book) && book.requested == sheet }
            let saved = id == ".cover" ? try project(of: folder)["cover"] as? [String: Any] : (try spread(id, folder)["pages"] as? [String: Any])?["left"] as? [String: Any]
            XCTAssertEqual((saved?["params"] as? [String: Any])?[key] as? String, words)
            try await assertPageHasTheBook(book, folder)
            try await edit("undo", document) { document.undo() }
            assertSame(try project(of: folder)["spreads"], start["spreads"], id)
        }
    }

    // MARK: Undo beside saves and other programs

    func testUndoAndRedoGoOverSavesAndEndAtWhatAnotherProgramHasChanged() async throws {
        let (folder, document, book) = try await openBook(), notebook = folder.appendingPathComponent("texts/notebook.md")
        func flap() throws -> String? { ((try project(of: folder)["cover"] as? [String: Any])?["params"] as? [String: Any])?["frontFlapText"] as? String }
        try await select(".cover", book)
        _ = try await setting("frontFlapText", book)
        for words in ["One", "Two", "Three"] {
            try await edit(words, document) { set("frontFlapText", .text(ExactString(words)), book) }
            try await save(document)
            XCTAssertEqual(try flap(), words)
        }
        for words in ["Two", "One", nil] {
            try await edit("undo to " + (words ?? "nothing"), document) { document.undo() }
            XCTAssertEqual(try flap(), words)
        }
        XCTAssertFalse(document.editing.canUndo)
        for words in ["One", "Two"] {
            try await edit("redo to " + words, document) { document.redo() }
            XCTAssertEqual(try flap(), words)
        }

        // A text from outside is not what these steps are about: they stay.
        try Data("From outside.\n".utf8).write(to: notebook)
        try await wait(for: "the text is taken in") { await document.session.current.snapshot.documents["texts/notebook.md"] == Data("From outside.\n".utf8) }
        XCTAssertEqual([document.editing.canUndo, document.editing.canRedo], [true, true])
        try await edit("undo beside it", document) { document.undo() }
        XCTAssertEqual(try flap(), "One")
        XCTAssertEqual(try String(contentsOf: notebook, encoding: .utf8), "From outside.\n")

        // The book itself: a step would take back what the other program has written.
        var other = try project(of: folder)
        other["title"] = "From outside"
        try JSONSerialization.data(withJSONObject: other, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"))
        try await wait(for: "the title is taken in") { document.title == "From outside" }
        try await wait(for: "no step is left") { !document.editing.canUndo && !document.editing.canRedo }
        try await wait(for: "the settings of the new book") { book.inspector.sections.parameters.basis?.revision == book.workspace.shownSheets?.revision.id }
        try await edit("an edit afterwards", document) { set("frontFlapText", .text("Afterwards"), book) }
        XCTAssertEqual([try project(of: folder)["title"] as? String, try flap()], ["From outside", "Afterwards"])
        try await edit("its undo", document) { document.undo() }
        XCTAssertEqual([try project(of: folder)["title"] as? String, try flap()], ["From outside", "One"])
        try await assertPageHasTheBook(book, folder)
    }

    func testNewContentsOfATextAreSavedAndUndoneAndAnOutdatedOneIsRefused() async throws {
        let (folder, document, book) = try await openBook(), file = folder.appendingPathComponent("texts/notebook.md"), before = try String(contentsOf: file, encoding: .utf8), start = try project(of: folder)
        try await select("notebook", book)
        let old = await document.session.current.snapshot.revision, words = before + "\nWritten in Swift.\n"
        try await edit("text", document) { document.editing.begin { await document.editing.write(words, to: "notebook", basedOn: old) } }
        XCTAssertEqual(document.editing.undoLabel, "Text edited")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), words)
        try await wait(for: "the page has it") { try await onPage("JSON.stringify(one.texts)", book).contains("Written in Swift.") }
        // Asked of the queue, as the window would beep.
        let late = await document.editing.queue.request(EditRequest(basedOn: old, edit: .text("notebook", contents: "Late"), ifStale: .applyBeside))
        guard case .refused = late else { return XCTFail("\(late)") }
        try await save(document)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), words)
        try await edit("undo", document) { document.undo() }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), before)
        assertSame(try project(of: folder), start, "Undo")
    }

    // MARK: What is still open

    func testATextThatIsTypedInTheInspectorIsInTheBookThatIsSavedOrClosed() async throws {
        let (folder, document, book) = try await openBook()
        func flap() throws -> String? { ((try project(of: folder)["cover"] as? [String: Any])?["params"] as? [String: Any])?["frontFlapText"] as? String }
        try await select(".cover", book)
        _ = try await setting("frontFlapText", book)
        XCTAssertTrue(book.inspector.sections.parameters.beginTyping(key: "frontFlapText", text: "Typed"))
        XCTAssertNotNil(book.inspector.uncommittedNotice)
        let typed = try XCTUnwrap(book.inspector.uncommittedParameter?.value.text?.text)
        XCTAssertNotEqual(try flap(), typed)
        try await save(document)
        XCTAssertEqual(try flap(), typed)
        XCTAssertNil(book.inspector.uncommittedNotice)

        try await wait(for: "the field again") { book.inspector.sections.parameters.visibleFields.first { $0.target.key.text == "frontFlapText" }?.value == .text(ExactString(typed)) }
        XCTAssertTrue(book.inspector.sections.parameters.beginTyping(key: "frontFlapText", text: " again"))
        let again = try XCTUnwrap(book.inspector.uncommittedParameter?.value.text?.text)
        try await close(document)
        XCTAssertEqual(try flap(), again)
        let next = try await open(folder)
        XCTAssertEqual(next.document.shownTitle, "Along the coast")
    }

    func testATextThatIsTypedOnThePageIsUndoneAloneAndKept() async throws {
        let (folder, document, book) = try await openBook(), bar = menus(book.bookWindow)
        func heading() throws -> String { (try spread("title", folder)["params"] as? [String: Any])?["heading"] as? String ?? "" }
        func type(_ words: String) { book.bookWindow.firstResponder?.insertText(words) }
        func drafts() async throws -> String { try await evaluate("JSON.stringify(window.__imageflowEditBar.getState().draft?.text ?? '')", book) }
        let before = try heading()
        try await select("title", book)
        try await openEditor(of: "heading", book)
        let number = await document.session.current.number
        type("typed ")
        try await wait(for: "the draft") { try await drafts().contains("typed") }
        XCTAssertEqual(try heading(), before, "The book has nothing of it yet")
        try bar.choose(bar.undo())
        try await wait(for: "the typing is gone") { try await !drafts().contains("typed") }
        let after = await document.session.current.number
        XCTAssertEqual(after, number, "No edit of the book was taken back")

        // An edit of another sheet leaves it open, with what was typed.
        type("kept ")
        try await wait(for: "the draft again") { try await drafts().contains("kept") }
        let coast = EditOperation.setParameter(ParameterAddress(sheet: "coast", key: "heading"), to: .text("Beside it"))
        let snapshot = await document.session.current.snapshot
        guard case .applied = await document.editing.queue.request(EditRequest(basedOn: snapshot.revision, edit: .operations([coast]), label: "Beside", ifStale: .apply)) else { return XCTFail("The other sheet was not edited") }
        try await wait(for: "the page took it") { let now = await document.session.current.number; return book.editing.pageTook?.number == now }
        let draft = try await drafts()
        XCTAssertTrue(draft.contains("kept"), draft)
        XCTAssertTrue(book.pageTyping)

        try await save(document)
        let kept = try heading()
        XCTAssertTrue(kept.contains("kept"), kept)
        XCTAssertEqual((try spread("coast", folder)["params"] as? [String: Any])?["heading"] as? String, "Beside it")

        // Closed with one that is open.
        try await wait(for: "the editor is closed") { !book.pageHasEditor }
        try await openEditor(of: "heading", book)
        type("closed ")
        try await wait(for: "the last draft") { try await drafts().contains("closed") }
        try await close(document)
        let last = try heading()
        XCTAssertTrue(last.contains("closed"), last)
    }

    /// What is typed goes to the page as keys do, and the sheets that are selected right after it by the page's channel:
    /// the page is not to end the text before it has all of it (#590).
    func testATextThatIsTypedJustBeforeOtherSheetsAreSelectedIsInTheBook() async throws {
        let (folder, document, book) = try await openBook()
        try await select("title", book)
        try await openEditor(of: "heading", book)
        let through = try ["contents", "coast", "title", "arriving", "coast", "contents"].map { try XCTUnwrap(ids(book).firstIndex(of: $0), $0) }
        // The first of them in the same turn as the text: nothing is waited for between the two.
        book.bookWindow.firstResponder?.insertText("Grüezi")
        for sheet in through {
            book.choose(sheet)
            await Task.yield()
        }
        try await wait(for: "the last of the sheets in the page", within: 60) { isLive(book) && book.selectedSpread == "contents" }
        await document.editing.whenDone()
        try await wait(for: "the book on the disk") { await !document.session.current.hasUnsavedEdits }
        let heading = (try spread("title", folder)["params"] as? [String: Any])?["heading"] as? String ?? ""
        XCTAssertTrue(heading.contains("Grüezi"), "What was typed is not in the book, which has: " + heading)
    }

    /// A click on the list of sheets takes the keyboard from the page and selects another sheet, while a text that was entered a moment before is still on its
    /// way to the page: it is in the book all the same, and the page does not keep the keyboard (#590, where the text was lost in this order of things).
    func testATextThatIsEnteredJustBeforeTheKeyboardLeavesThePageIsInTheBook() async throws {
        let (folder, document, book) = try await openBook()
        try await select("title", book)
        try await openEditor(of: "heading", book)
        book.bookWindow.firstResponder?.insertText("Grüezi")
        // As a click on the list of sheets does, in the same turn.
        XCTAssertTrue(book.bookWindow.makeFirstResponder(nil))
        book.choose(try XCTUnwrap(ids(book).firstIndex(of: "coast")))
        try await wait(for: "the other sheet in the page", within: 60) { isLive(book) && book.selectedSpread == "coast" }
        await document.editing.whenDone()
        try await wait(for: "the book on the disk") { await !document.session.current.hasUnsavedEdits }
        let heading = (try spread("title", folder)["params"] as? [String: Any])?["heading"] as? String ?? ""
        XCTAssertTrue(heading.contains("Grüezi"), "What was typed is not in the book, which has: " + heading)
        let hasFocus = try await evaluate("String(document.hasFocus())", book)
        XCTAssertEqual(hasFocus, "false", "The page has the keyboard, and the window gave it to nobody")
    }

    /// The page has just told a crop, and the book has it, when a photo is dropped: the drop is planned on the book with the crop, and is not lost (#636).
    func testAPhotoThatIsDroppedRightAfterAZoomIsSavedIsPlaced() async throws {
        let (folder, document, book) = try await openBook()
        func hero() throws -> [String: Any] { try XCTUnwrap((spread("coast", folder)["boxes"] as? [String: Any])?["hero"] as? [String: Any]) }
        try await select("coast", book)
        try await wait(for: "where the boxes are") { book.livePlaces["coast"]?.places.contains { $0.id == "hero" } == true }
        try await openCrop(book)
        let number = await document.session.current.number
        book.performEditBarAction(.zoomStep(factor: 1.3, x: 400, y: 300))
        book.performEditBarAction(.done)
        // The book has the zoom, and the photo comes at once: before the page knows that, or has the book with it.
        try await wait(for: "the zoom is in the book") { await document.session.current.number > number }
        try await edit("a drop after the zoom", document) {
            guard let box = book.livePlaces["coast"]?.places.first(where: { $0.id == "hero" }) else { return XCTFail("No box") }
            let sheet = book.canvas.document.sheetFrames[book.requested]
            let point = NSPoint(x: sheet.minX + (box.x + box.width / 2) * sheet.width, y: sheet.minY + (box.y + box.height / 2) * sheet.height)
            XCTAssertTrue(book.canvasDropped(.assets([DraggedAsset(kind: .photo, id: "sunset")]), at: book.canvas.document.convert(point, to: nil)))
        }
        XCTAssertEqual(try hero()["photo"] as? String, "sunset")
        let now = await document.session.current.number
        XCTAssertEqual(now, number + 2, "The zoom and the drop, an edit each")
    }

    func testACropAndTurnsThatThePageHasNotToldAreSavedWithTheBook() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder)
        func hero() throws -> [String: Any] { try XCTUnwrap((spread("coast", folder)["boxes"] as? [String: Any])?["hero"] as? [String: Any]) }
        try await select("coast", book)
        try await openCrop(book)
        XCTAssertEqual(book.editBarState.box, "hero")
        book.performEditBarAction(.zoomStep(factor: 1.3, x: 400, y: 300))
        try await save(document)
        XCTAssertNotNil(try hero()["crops"], "Saved as it is open")
        try await wait(for: "the crop is an edit") { document.editing.canUndo }
        if book.pageHasEditor { book.performEditBarAction(.done) }
        try await wait(for: "the crop is closed") { !book.pageHasEditor }
        try await edit("undo of the crop", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo")

        // The second turn goes on from the first, and the window closes before the page has told of either.
        try await openCrop(book)
        for _ in 0..<2 { book.performEditBarAction(.turn(.right)) }
        try await close(document)
        XCTAssertEqual(try hero()["rotation"] as? Double, 180)
    }

    func testAPhotoIsReplacedAndRemovedInTheInspector() async throws {
        let (folder, document, book) = try await openBook(), start = try project(of: folder)
        func photo() throws -> String? { ((try spread("coast", folder)["boxes"] as? [String: Any])?["hero"] as? [String: Any])?["photo"] as? String }
        try await select("coast", book)
        try await openCrop(book)
        let section = book.inspector.sections.photo
        try await wait(for: "the photo in the Inspector") { section.state?.selectedPhoto?.photo?.id == "aurora" }
        try await edit("another photo", document) { section.onReplacePhoto?("shore") }
        XCTAssertEqual(try photo(), "shore")
        XCTAssertTrue(document.editing.undoLabel?.contains(" placed in ") == true, document.editing.undoLabel ?? "")
        try await edit("undo of the photo", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo")
        try await wait(for: "the page is at rest") { !book.pageHasEdits }
        if !book.pageHasEditor { try await openCrop(book) }
        try await edit("no photo", document) { book.performEditBarAction(.remove) }
        XCTAssertNil(try photo())
        XCTAssertTrue(document.editing.undoLabel?.hasPrefix("Photo removed from ") == true, document.editing.undoLabel ?? "")
        try await edit("undo of the removal", document) { document.undo() }
        assertSame(try project(of: folder), start, "Undo of the removal")
    }

    // MARK: A book without spreads

    func testABookOfOneSpreadLosesItAndStartsAgain() async throws { try await startAgain(hasCover: false) }
    func testABookWhoseCoverStaysStartsAgain() async throws { try await startAgain(hasCover: true) }

    /// The calendar's format has no cover, the starter's has one.
    private func startAgain(hasCover: Bool) async throws {
        let folder: URL
        if hasCover { folder = try starterBook { $0["spreads"] = ($0["spreads"] as? [Any]).map { Array($0.prefix(1)) } } } else {
            folder = self.folder.appendingPathComponent("Short.imageflow", isDirectory: true)
            try FileManager.default.copyItem(at: Self.repository.appendingPathComponent("sample/calendar"), to: folder)
            try convert(folder)
            var project = try project(of: folder)
            project["spreads"] = (project["spreads"] as? [Any]).map { Array($0.prefix(1)) }
            try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"))
        }
        let (document, book) = try await open(folder), before = ids(book), first = try spreads(folder), sheet = try XCTUnwrap(before.firstIndex { $0 != ".cover" }), empty = book.emptyBook
        XCTAssertEqual([before.contains(".cover"), first.count == 1, empty.choices.isEmpty], [hasCover, true, true])
        try await select(before[sheet], book)
        func shows(_ count: Int) async throws {
            try await wait(for: "\(count) spreads", within: 60) { ids(book).filter { $0 != ".cover" }.count == count && empty.choices.isEmpty == (count > 0) }
            XCTAssertEqual(try spreads(folder).count, count)
        }
        try await edit("delete", document) { book.ask(.delete, sheet) }
        try await shows(0)
        XCTAssertEqual(ids(book), hasCover ? [".cover"] : [])
        XCTAssertEqual(empty.text, "This book has no spreads yet")
        if !hasCover {
            try await wait(for: "the Inspector has nothing of the spread that went") { book.inspector.layoutPicker.state.choices.isEmpty && book.inspector.sections.parameters.visibleFieldKeys.isEmpty }
        }
        try await edit("undo", document) { document.undo() }
        try await shows(1)
        XCTAssertEqual([try spreads(folder), ids(book)], [first, before])

        try await edit("delete again", document) { book.ask(.delete, sheet) }
        try await shows(0)
        let opening = try XCTUnwrap(empty.choices.first), layout = try XCTUnwrap(empty.choices.dropFirst().first)
        let count = try XCTUnwrap(opening.split(separator: " ").compactMap { Int($0) }.first)
        XCTAssertEqual(opening, "Add the \(count) Opening Spreads")
        try await edit("one layout", document) { XCTAssertTrue(empty.press(layout)) }
        try await shows(1)
        XCTAssertEqual(document.editing.undoLabel, "Added " + layout)
        try await wait(for: "the new spread is selected") { try ids(book)[book.requested] == spreads(folder).first }
        try await edit("undo of the layout", document) { document.undo() }
        try await shows(0)
        try await edit("the opening spreads", document) { XCTAssertTrue(empty.press(opening)) }
        try await shows(count)
        XCTAssertEqual(document.editing.undoLabel, "Added the template's opening spreads")
        try await edit("undo of the opening spreads", document) { document.undo() }
        try await shows(0)

        // Opened as it is, and New Spread.
        try await close(document)
        let next = try await openEmpty(folder)
        try await edit("New Spread", next.document) { next.book.ask(.newSpread, 0) }
        try await wait(for: "the first spread") { ids(next.book).filter { $0 != ".cover" }.count == 1 }
        XCTAssertEqual(next.document.editing.undoLabel, "Added " + layout)
    }
}

private extension DocumentEditsAppTests {
    func openBook() async throws -> (folder: URL, document: BookDocument, book: BookWindowController) {
        let folder = try starterBook(), (document, book) = try await open(folder)
        return (folder, document, book)
    }
    /// One without spreads has nothing that `open` could wait for but its choices.
    func openEmpty(_ folder: URL) async throws -> (document: BookDocument, book: BookWindowController) {
        let opened = try await open(folder)
        try await wait(for: "the choices", within: 60) { !opened.book.emptyBook.choices.isEmpty }
        return opened
    }

    // MARK: The window

    func ids(_ book: BookWindowController) -> [String] { book.workspace.sheets?.ids ?? [] }
    /// The page shows the selected sheet and takes commands for it.
    func isLive(_ book: BookWindowController) -> Bool { book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
    /// Selects a sheet as a click in the sidebar does, and waits until the page and the panels are of it.
    func select(_ id: String, _ book: BookWindowController) async throws {
        // The list takes no click before the canvas has its first previews.
        try await wait(for: "the sheets on the canvas") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == book.workspace.sheets?.ids.count }
        book.choose(try XCTUnwrap(ids(book).firstIndex(of: id), id))
        do {
            try await wait(for: id + " in the page and the panels", within: 60) {
                isLive(book) && book.selectedSpread == id && book.inspector.sections.parameters.state.spreadId == id && book.inspector.layoutPicker.state.spreadId == id
            }
        } catch {
            XCTFail("The window has: " + String(describing: [book.pending as Any, book.active as Any, book.requested, book.browser?.alphaValue as Any, book.selectedSpread as Any, book.inspector.sections.parameters.state.spreadId, book.inspector.layoutPicker.state.spreadId, book.chrome.displayedStatus]))
            throw error
        }
    }
    /// A setting that the Inspector offers. The page tells it which texts are edited there, and those it leaves out.
    func setting(_ key: String, _ book: BookWindowController) async throws -> InspectorModel.Field {
        let form = book.inspector.sections.parameters
        try await wait(for: "the setting " + key) { form.isEnabled && form.visibleFieldKeys.contains(key) }
        return try XCTUnwrap(form.visibleFields.first { $0.target.key.text == key })
    }
    /// A setting of the sheet, as its control in the Inspector enters it.
    func set(_ key: String, _ value: Value, _ book: BookWindowController) {
        let form = book.inspector.sections.parameters
        form.onChangeParameter?(ParameterAddress(sheet: ExactString(form.state.spreadId), page: form.state.page, key: ExactString(key)), value, form.basis)
    }
    /// Does something that is one edit, or one step of Undo, and waits until the book has it, is saved, and the panels show it.
    func edit(_ what: String, _ document: BookDocument, _ act: () -> Void) async throws {
        let before = await document.session.current.number, refused = document.editing.refusals.count
        act()
        try await wait(for: what) { await document.session.current.number > before || document.editing.refusals.count > refused }
        XCTAssertEqual(document.editing.refusals.count, refused, what + ": " + document.editing.refusals.words)
        await document.editing.whenDone()
        try await wait(for: what + " on the disk") {
            let now = await document.session.current
            return !now.hasUnsavedEdits && !document.hasUnsavedEdits && document.book?.workspace.shownSheets?.revision == now.snapshot.revision && document.editing.undoLabel == now.history.undo
        }
    }

    // MARK: The page

    func evaluate(_ script: String, _ book: BookWindowController) async throws -> String { try await book.engine.evaluate(XCTUnwrap(book.browser), script) ?? "" }
    /// `script` is about `one`, the book that the page has.
    func onPage(_ script: String, _ book: BookWindowController) async throws -> String { try await evaluate("Promise.resolve(window.__imageflowSheetTest?.book()).then(one => one ? " + script + " : '')", book) }
    func assertPageHasTheBook(_ book: BookWindowController, _ folder: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
        let saved = plain(try project(of: folder)) as? NSDictionary
        try await wait(for: "the page has the book that is on the disk", file: file, line: line) {
            guard isLive(book) else { return false }
            return plain(try? JSONSerialization.jsonObject(with: Data(try await onPage("JSON.stringify(one.project)", book).utf8))) as? NSDictionary == saved
        }
    }
    /// Opens the editor of a text of the selected sheet by its row in the Inspector.
    func openEditor(of key: String, _ book: BookWindowController) async throws {
        let contents = book.inspector.sections.contents
        func isRow(_ item: InspectorContentItem) -> Bool { if case .marked(let edits, _) = item.kind { edits.contains { $0.hasSuffix(key) } } else { false } }
        try await wait(for: "the row of " + key) { contents.items.contains(where: isRow) }
        contents.onSelect?(try XCTUnwrap(contents.items.first(where: isRow)))
        try await wait(for: "the text is open") { book.editBarState.kind == .text && book.pageTyping }
        // A click on the text, which this stands for, gives the page the keyboard.
        book.bookWindow.makeFirstResponder(book.browser)
    }
    /// Opens the crop of the first photo of the selected sheet by its row in the Inspector.
    func openCrop(_ book: BookWindowController) async throws {
        let contents = book.inspector.sections.contents
        try await wait(for: "the row of a photo") { contents.items.contains { $0.kind == .content(.photo) } }
        contents.onSelect?(try XCTUnwrap(contents.items.first { $0.kind == .content(.photo) }))
        try await wait(for: "the crop is open") { book.editBarState.kind == .crop }
    }

    // MARK: The disk

    func all(_ project: [String: Any]) -> [[String: Any]] { project["spreads"] as? [[String: Any]] ?? [] }
    func spreads(_ folder: URL) throws -> [String] { all(try project(of: folder)).compactMap { $0["id"] as? String } }
    func spread(_ id: String, _ folder: URL) throws -> [String: Any] { try XCTUnwrap(all(project(of: folder)).first { $0["id"] as? String == id }, id) }
    func others(than id: String, _ folder: URL) throws -> [[String: Any]] { others(than: id, in: try project(of: folder)) }
    func others(than id: String, in project: [String: Any]) -> [[String: Any]] { all(project).filter { $0["id"] as? String != id } }
    /// Without the empty records, which are written or left away as the format of the file wants it.
    func plain(_ value: Any?) -> Any? {
        if let list = value as? [Any] { return list.map { plain($0) ?? NSNull() } }
        guard let record = value as? [String: Any] else { return value }
        return record.filter { $0.key != "bookId" }.compactMapValues { one -> Any? in
            let one = plain(one)
            return (one as? [String: Any])?.isEmpty == true ? nil : one
        }
    }
    func assertSame(_ one: Any?, _ other: Any?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        func words(_ value: Any?) -> String { value.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .prettyPrinted, .fragmentsAllowed]) }.map { String(decoding: $0, as: UTF8.self) } ?? "nothing" }
        let (a, b) = (words(plain(one)), words(plain(other)))
        XCTAssertTrue(a == b, what + ": " + a.split(separator: "\n").difference(from: b.split(separator: "\n")).prefix(12).map { "\($0)" }.joined(separator: " "), file: file, line: line)
    }
}
#endif
