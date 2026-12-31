#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// What a window shows of its book (`BookWorkspace`): the sidebar, the canvas, the live page and the Inspector are about the sheet that the user chose last, whatever comes late or
/// changes the order of the sheets, and an edit of another sheet leaves the panels alone.
@MainActor
final class WorkspaceStateAppTests: DrawnBookTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "settlements", "weather", "water", "cottage"] }

    // MARK: Settings of the book

    func testASettingOfTheBookNeedsNoInspectorOfASheet() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), settings = book.sidebar.model.settings
        try await wait(for: "the settings of the book") { settings.visibleFields.contains { $0.target.key.text == "textSize" } }
        let address = ParameterAddress(sheet: nil, key: "textSize"), before = await document.session.current.number
        func shown() -> Value? { settings.visibleFields.first { $0.target.key.text == "textSize" }?.value }
        func saved() throws -> Double? { (try project(of: folder)["params"] as? [String: Any])?["textSize"] as? Double }
        let first = shown(), start = try saved()

        book.inspector.showNoSheet()
        XCTAssertNil(book.inspector.inspectorSheet)
        settings.onChangeParameter?(address, .number(12), settings.basis)
        await document.editing.whenDone()
        let made = await document.session.current.number
        XCTAssertEqual(made, before + 1)
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
        XCTAssertEqual(document.editing.undoLabel, "Text size updated")
        try await wait(for: "the sidebar shows it") { shown() == .number(12) }
        try await save(document)
        XCTAssertEqual(try saved(), 12)

        // What the book does not take is not shown on.
        book.inspector.showNoSheet()
        settings.onChangeParameter?(address, .text("large"), settings.basis)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1)
        XCTAssertEqual(shown(), .number(12))
        let after = await document.session.current.number
        XCTAssertEqual(after, made)

        document.undo()
        try await wait(for: "one step takes it back") { !document.editing.canUndo && document.editing.canRedo && shown() == first }
        try await save(document)
        XCTAssertEqual(try saved(), start)
    }

    func testABookWithoutAnySheetHasItsSettings() async throws {
        // `landscape` has no cover, so the book has nothing that an Inspector could be about.
        let folder = try starterBook { ($0["spreads"], $0["format"], $0["cover"]) = ([Any](), "landscape", nil) }
        let (document, book) = try await open(folder), settings = book.sidebar.model.settings, address = ParameterAddress(sheet: nil, key: "textSize")
        XCTAssertEqual(ids(book), [])
        try await wait(for: "the settings of the book") { self.textSize(book) != nil }
        XCTAssertNil(book.workspace.requestedSheetID)
        XCTAssertNil(book.inspector.inspectorSheet)
        XCTAssertEqual(settings.format, "landscape")
        let first = textSize(book), before = await document.session.current.number

        settings.onChangeParameter?(address, .number(12), settings.basis)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
        let made = await document.session.current.number
        XCTAssertEqual(made, before + 1)
        XCTAssertEqual(document.editing.undoLabel, "Text size updated")
        try await wait(for: "the sidebar shows it") { self.textSize(book) == .number(12) }
        document.undo()
        try await wait(for: "one step takes it back") { !document.editing.canUndo && document.editing.canRedo && self.textSize(book) == first }

        // What is still being entered is saved too.
        try XCTUnwrap(settings.settings?.state(forKey: "textSize")).text = "13"
        XCTAssertEqual(settings.uncommittedEdit?.value, .number(13))
        try await save(document)
        XCTAssertEqual(try savedTextSize(folder), 13)
        XCTAssertNil(settings.uncommittedEdit)
        XCTAssertEqual(ids(book), [])
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
    }

    /// A control may show the book of a moment ago.
    func testASettingThatSomebodyElseChangedSinceIsNotOverwritten() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), settings = book.sidebar.model.settings, address = ParameterAddress(sheet: nil, key: "textSize")
        try await wait(for: "the settings of the book") { self.textSize(book) != nil }
        let shown = settings.basis

        // An edit of a sheet is no reason to refuse it.
        let isAligned = await document.editing.edit([.setParameter(ParameterAddress(sheet: "cottage", page: .left, key: "align"), to: .text("facing"))], label: "Alignment", basedOn: shown?.book)
        XCTAssertTrue(isAligned, document.editing.refusals.words)
        settings.onChangeParameter?(address, .number(12), shown)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
        try await wait(for: "the sidebar shows it") { self.textSize(book) == .number(12) }

        // Another value of the same setting is.
        let old = settings.basis
        let isOther = await document.editing.edit([.setParameter(address, to: .number(13))], label: "Text size", basedOn: old?.book)
        XCTAssertTrue(isOther, document.editing.refusals.words)
        settings.onChangeParameter?(address, .number(9), old)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1)
        try await wait(for: "the value that is in the book") { self.textSize(book) == .number(13) && book.workspace.isSettled(.bookSettings) }
        try await save(document)
        XCTAssertEqual(try savedTextSize(folder), 13)

        // And so it is for the format.
        let formats = try XCTUnwrap(settings.state?.formats), others = formats.options.map(\.id).filter { $0 != formats.current }, basis = settings.basis?.book
        XCTAssertGreaterThan(others.count, 1)
        document.editing.begin { await document.editing.edit([.selectFormat(ExactString(others[0]))], label: "Format", basedOn: basis) }
        settings.onChangeFormat?(others[1])
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 2)
        try await wait(for: "the format that is in the book") { settings.format == others[0] }
    }

    func testASettingThatWasChangedOutsideSinceIsNotOverwritten() async throws {
        let folder = try starterBook(), (document, book) = try await open(folder), settings = book.sidebar.model.settings, address = ParameterAddress(sheet: nil, key: "textSize")
        try await wait(for: "the settings of the book") { self.textSize(book) != nil }
        let shown = settings.basis
        var project = try project(of: folder)
        project["params"] = ["textSize": 13]
        try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: folder.appendingPathComponent("project.json"), options: .atomic)
        await document.session.checkOutside()
        settings.onChangeParameter?(address, .number(9), shown)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1)
        try await wait(for: "the value that is in the book") { self.textSize(book) == .number(13) }
        settings.onChangeParameter?(address, .number(9), settings.basis)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1, document.editing.refusals.words)
        try await wait(for: "now it is taken") { self.textSize(book) == .number(9) }
    }

    // MARK: The sheet that the user means

    func testALateAnswerOfThePageAndAnotherOrderLeaveTheSheetThatWasChosen() async throws {
        let (document, book) = try await open(starterBook())
        try await drawn(book)
        try await select("coast", in: book)
        try await holdPage(book)
        try choose("weather", book)
        XCTAssertNotNil(book.pending, "The page is to finish the coast first")
        try choose("settlements", book)
        XCTAssertEqual([book.workspace.requestedSheetID, book.workspace.activeSheetID], ["settlements", "coast"])

        // Not by this window, which would go along with the sheet it moves.
        let old = book.workspace.requestedIndex
        let isMoved = await document.editing.edit([.moveSpread("coast", after: "weather")], label: "Moved", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isMoved)
        try await wait(for: "the other order") { self.ids(book).firstIndex(of: "coast")! > self.ids(book).firstIndex(of: "weather")! }
        XCTAssertNotNil(book.pending, "The page has not answered yet")
        XCTAssertNotEqual(book.workspace.requestedIndex, old)
        XCTAssertEqual([book.workspace.requestedSheetID, book.workspace.activeSheetID], ["settlements", "coast"])
        try await settled(on: "settlements", book)
    }

    func testTheChosenSheetCanGoWhileThePageIsBusy() async throws {
        let (document, book) = try await open(starterBook())
        try await drawn(book)
        try await select("coast", in: book)
        let before = ids(book), next = before[try XCTUnwrap(before.firstIndex(of: "weather")) + 1]
        try await holdPage(book)
        try choose("weather", book)
        XCTAssertNotNil(book.pending)
        let isGone = await document.editing.edit([.removeSpread("weather")], label: "Removed", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isGone)
        try await wait(for: "the sheet is gone") { !self.ids(book).contains("weather") }
        try await settled(on: next, book)
    }

    /// The sidebar's own edits select the sheet they are about, unless the user has gone elsewhere before the book had them.
    func testAnEditDoesNotTakeTheUserBackFromASheetChosenSince() async throws {
        let (_, book) = try await open(starterBook())
        try await drawn(book)
        for command in [SpreadCommand.duplicate, .delete] {
            try await select("coast", in: book)
            let count = ids(book).count, sheet = try XCTUnwrap(ids(book).firstIndex(of: "coast"))
            // As another window whose page takes its time.
            var slow = BookObserver()
            slow.settlePage = { try? await Task.sleep(for: .milliseconds(500)); return nil }
            let other = book.editing.observe(slow)
            book.ask(command, sheet)
            try await Task.sleep(for: .milliseconds(100))
            try choose("weather", book)
            try await wait(for: "\(command)") { self.ids(book).count != count }
            other.cancel()
            try await settled(on: "weather", book)
        }
        // One that is let alone goes to its sheet.
        let water = try XCTUnwrap(ids(book).firstIndex(of: "water"))
        try choose("water", book)
        book.ask(.duplicate, water)
        try await wait(for: "the copy") { book.requested == water + 1 && self.ids(book)[water] == "water" }
    }

    func testSheetsThatAreSelectedTogetherStaySoInAnotherOrderAndWithoutOne() async throws {
        let (document, book) = try await open(starterBook()), list = book.sidebar.sheets
        try await drawn(book)
        try await select("coast", in: book)
        for id in ["weather", "water"] { list.click(try XCTUnwrap(ids(book).firstIndex(of: id)), .toggles) }
        XCTAssertEqual(book.workspace.selectedSheetIDs, ["coast", "weather", "water"])
        XCTAssertEqual(book.workspace.requestedSheetID, "water")
        let isMoved = await document.editing.edit([.moveSpread("coast", after: "water")], label: "Moved", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isMoved)
        try await wait(for: "the other order") { self.ids(book).firstIndex(of: "coast")! > self.ids(book).firstIndex(of: "water")! }
        XCTAssertEqual(book.workspace.selectedSheetIDs, ["coast", "weather", "water"])
        XCTAssertEqual(list.selection, book.workspace.selectedSheetIDs)
        XCTAssertEqual(book.workspace.selectedIndices.map { self.ids(book)[$0] }, ["weather", "water", "coast"])
        let isGone = await document.editing.edit([.removeSpread("weather")], label: "Removed", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isGone)
        try await wait(for: "one is gone") { !self.ids(book).contains("weather") }
        XCTAssertEqual(book.workspace.selectedSheetIDs, ["coast", "water"])
        XCTAssertEqual(list.selection, book.workspace.selectedSheetIDs)
        XCTAssertEqual(book.workspace.requestedSheetID, "water")
    }

    // MARK: What is read anew

    func testAnEditOfAnotherSheetLeavesTheInspectorAndTheLayouts() async throws {
        let (document, book) = try await open(starterBook()), workspace = book.workspace, picker = book.inspector.layoutPicker, form = book.inspector.sections.parameters
        book.inspector.setMode(.expanded)
        try await drawn(book)
        try await select("settlements", in: book)
        try await wait(for: "the tiles", within: 90) { picker.renderedTileCount > 0 && picker.renderedTileCount == picker.state.choices.count && book.renderingLayoutKey == nil }
        try await quiet(book)
        func readings() -> [Int] { WorkspacePanel.allCases.map(workspace.readings) }
        func align(_ sheet: ExactString, _ value: String) async -> Bool {
            await document.editing.edit([.setParameter(ParameterAddress(sheet: sheet, page: .left, key: "align"), to: .text(ExactString(value)))], label: "Alignment", basedOn: book.workspace.shownSheets?.revision, ifStale: .apply)
        }
        let field = try XCTUnwrap(form.visibleFields.first { $0.target.key.text == "align" })
        guard case .options(let options) = field.parameter.kind, options.count > 1 else { return XCTFail("\(field.parameter.kind)") }

        let before = readings(), revision = form.basis?.revision
        let layouts = workspace.readings(of: .layouts), inspector = workspace.readings(of: .inspector), settings = workspace.readings(of: .bookSettings)
        // More than the edit queue can compare a choice with, were it still meant for the book of before (`EditQueue.known`).
        for number in 0..<20 {
            let isMade = await align("cottage", options[number % 2 == 0 ? 1 : 0])
            XCTAssertTrue(isMade, document.editing.refusals.words)
        }
        let made = await document.session.current
        XCTAssertGreaterThan(made.number, 16)
        try await wait(for: "the window has the last of them") { book.workspace.shownSheets?.number == made.number }
        try await quiet(book)
        XCTAssertEqual(readings(), before)
        XCTAssertEqual(picker.renderedTileCount, picker.state.choices.count)
        XCTAssertNotEqual(form.basis?.revision, revision)
        XCTAssertEqual(form.basis?.revision, made.snapshot.revision.id, "What is chosen now is meant for the newest book")

        // The Inspector still edits its sheet, and that has it read again.
        let isOwn = await align("settlements", options.first { $0 != field.value.text?.text }!)
        XCTAssertTrue(isOwn)
        try await wait(for: "the Inspector shows it") { form.visibleFields.first { $0.target.key.text == "align" }?.value != field.value }
        XCTAssertGreaterThan(workspace.readings(of: .layouts), layouts)
        XCTAssertGreaterThan(workspace.readings(of: .inspector), inspector)
        XCTAssertEqual(workspace.readings(of: .bookSettings), settings, "They are of no sheet")
        for number in 0..<20 {
            let isMade = await align("cottage", options[number % 2 == 0 ? 1 : 0])
            XCTAssertTrue(isMade, document.editing.refusals.words)
        }
        let last = await document.session.current
        try await wait(for: "the window has the last of them") { form.basis?.revision == last.snapshot.revision.id }
        form.onReset?(form.resettable)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
        try await wait(for: "the default again") { form.visibleFields.first { $0.target.key.text == "align" }?.value == field.parameter.defaultValue }
    }

    // MARK: Two windows

    func testTwoWindowsHaveAWorkspaceEach() async throws {
        let one = try await open(starterBook("One")).book, two = try await open(starterBook("Two")).book
        defer { for book in [one, two] { book.sidebar.setMode(.expanded); book.assetsPane.set(.expanded); book.inspector.setMode(.expanded) } }
        for book in [one, two] {
            book.sidebar.setMode(.expanded)
            book.assetsPane.set(.expanded)
            book.inspector.setMode(.expanded)
            try await wait(for: "the sheets") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == self.ids(book).count }
        }
        try choose("coast", one)
        try choose("weather", two)
        one.sidebar.sheets.click(try XCTUnwrap(ids(one).firstIndex(of: "water")), .toggles)
        one.sidebar.setMode(.compact)
        one.assetsPane.set(.hidden)
        one.assetStrip.onChoose?()
        XCTAssertEqual(one.workspace.selectedSheetIDs, ["coast", "water"])
        XCTAssertEqual([one.workspace.requestedSheetID, two.workspace.requestedSheetID], ["water", "weather"])
        XCTAssertEqual(two.workspace.selectedSheetIDs, ["weather"])
        XCTAssertEqual([one.workspace.sidebarMode, one.workspace.assetsMode, one.workspace.inspectorMode], [.compact, .hidden, .expanded])
        XCTAssertEqual([two.workspace.sidebarMode, two.workspace.assetsMode, two.workspace.inspectorMode], [.expanded, .expanded, .expanded])
        XCTAssertEqual([one.chrome.sidebarMode, one.sidebar.mode, two.sidebar.mode], [.compact, .compact, .expanded])

        let photo = try XCTUnwrap(two.assets?.photos.first?.source)
        XCTAssertTrue(two.showInAssets(.photo, photo))
        XCTAssertEqual(two.workspace.inspectorSubject, .asset(AssetKey(.photo, photo)))
        XCTAssertEqual(one.workspace.inspectorSubject, .sheet("water"))
        try choose("coast", two)
        XCTAssertEqual(two.workspace.inspectorSubject, .sheet("coast"))
    }

    func testTwoWindowsOfOneBookShowTheirOwnPartOfIt() async throws {
        let (document, one) = try await open(starterBook()), two = try await another(document)
        defer { for book in [one, two] { book.sidebar.setMode(.expanded); book.assetsPane.set(.expanded); book.inspector.setMode(.expanded) } }
        XCTAssertTrue(one.editing === two.editing && one.workspace !== two.workspace)
        for book in [one, two] {
            book.inspector.setMode(.expanded)
            book.sidebar.setMode(.expanded)
            try await drawn(book)
        }
        try await select("settlements", in: one)
        try await select("weather", in: two)
        two.sidebar.setMode(.compact)
        for book in [one, two] { try await quiet(book) }

        func readings(_ book: BookWindowController) -> [WorkspacePanel: Int] { Dictionary(uniqueKeysWithValues: WorkspacePanel.allCases.map { ($0, book.workspace.readings(of: $0)) }) }
        func align(_ value: String, in book: BookWindowController) async throws {
            book.begin { await document.editing.edit([.setParameter(ParameterAddress(sheet: "settlements", page: .left, key: "align"), to: .text(ExactString(value)))], label: "Alignment", basedOn: book.workspace.shownSheets?.revision) }
            await document.editing.whenDone()
            XCTAssertEqual(document.editing.refusals.count, 0, document.editing.refusals.words)
        }
        func keepTheirPlaces(_ line: UInt = #line) {
            XCTAssertEqual([one, two].map(\.workspace.requestedSheetID), ["settlements", "weather"], line: line)
            XCTAssertEqual([one, two].map(\.workspace.selectedSheetIDs), [["settlements"], ["weather"]], line: line)
            XCTAssertEqual([one, two].map(\.workspace.sidebarMode), [.expanded, .compact], line: line)
        }

        // Both have the edit, and only the one that shows its sheet reads the panels again.
        let before = [one, two].map(readings)
        try await align("facing", in: one)
        let number = await document.session.current.number
        try await wait(for: "both have it") { [one, two].allSatisfy { $0.workspace.shownSheets?.number == number } }
        for book in [one, two] { try await quiet(book) }
        XCTAssertGreaterThan(readings(one)[.inspector]!, before[0][.inspector]!)
        XCTAssertGreaterThan(readings(one)[.layouts]!, before[0][.layouts]!)
        XCTAssertEqual(readings(two), before[1])
        keepTheirPlaces()

        // A setting of the book is shown in both.
        let settings = one.sidebar.model.settings, address = ParameterAddress(sheet: nil, key: "textSize"), old = two.sidebar.model.settings.basis
        settings.onChangeParameter?(address, .number(12), settings.basis)
        await document.editing.whenDone()
        try await wait(for: "both show it") { [one, two].allSatisfy { self.textSize($0) == .number(12) } }
        // What the second one chose over the value of before is refused, and said there.
        two.sidebar.model.settings.onChangeParameter?(address, .number(9), old)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1)
        XCTAssertEqual(two.statusText, document.editing.refusals.words)
        XCTAssertNotEqual(one.statusText, document.editing.refusals.words)
        try await wait(for: "both show the book") { [one, two].allSatisfy { self.textSize($0) == .number(12) } }
        keepTheirPlaces()

        // One goes, with what is being entered in it, and the book stays open in the other.
        try XCTUnwrap(two.sidebar.model.settings.settings?.state(forKey: "textSize")).text = "13"
        two.bookWindow.performClose(nil)
        try await wait(for: "the second window is closed") { document.books.count == 1 }
        XCTAssertTrue(document.book === one)
        XCTAssertFalse(two.observation.isActive)
        XCTAssertTrue(one.observation.isActive)
        XCTAssertTrue(controller.books.contains { $0 === document })
        try await wait(for: "the first one has it") { self.textSize(one) == .number(13) }
        let gone = two.workspace.shownSheets?.number
        settings.onChangeParameter?(address, .number(11), settings.basis)
        await document.editing.whenDone()
        XCTAssertEqual(document.editing.refusals.count, 1, document.editing.refusals.words)
        try await wait(for: "the first one still hears") { self.textSize(one) == .number(11) }
        XCTAssertEqual(two.workspace.shownSheets?.number, gone)
        XCTAssertEqual(one.workspace.requestedSheetID, "settlements")
        try await drawn(one)

        // It may as well be the first one that goes.
        let three = try await another(document)
        one.bookWindow.performClose(nil)
        try await wait(for: "the first window is closed") { document.books.count == 1 }
        XCTAssertTrue(document.book === three)
        three.sidebar.model.settings.onChangeParameter?(address, .number(10), three.sidebar.model.settings.basis)
        await document.editing.whenDone()
        try await wait(for: "the last one hears") { self.textSize(three) == .number(10) }
        try await close(document)
    }
}

private extension WorkspaceStateAppTests {
    /// Another window of a book that is open, which can be edited in.
    func another(_ document: BookDocument) async throws -> BookWindowController {
        let book = try XCTUnwrap(document.makeWindow())
        book.showWindow(nil)
        try await wait(for: "the other window", within: 60) { book.allows(.newSpread) && book.assets != nil && self.textSize(book) != nil }
        return book
    }
    /// What the sidebar shows.
    func textSize(_ book: BookWindowController) -> Value? { book.sidebar.model.settings.visibleFields.first { $0.target.key.text == "textSize" }?.value }
    func savedTextSize(_ folder: URL) throws -> Double? { (try project(of: folder)["params"] as? [String: Any])?["textSize"] as? Double }
    /// Selects a sheet as a click in the sidebar does, and waits for nothing.
    func choose(_ id: String, _ book: BookWindowController) throws {
        book.sidebar.sheets.click(try XCTUnwrap(ids(book).firstIndex(of: id), id))
        XCTAssertEqual(book.workspace.requestedSheetID, id)
    }
    /// The page answers nothing for two seconds.
    func holdPage(_ book: BookWindowController) async throws {
        _ = try await book.engine.evaluate(XCTUnwrap(book.browser), "(setTimeout(() => { for (const end = Date.now() + 2000; Date.now() < end;); }, 0), 'true')")
    }
    /// The sidebar, the canvas, the page and the Inspector are all about this sheet.
    func settled(on id: String, _ book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(for: "all of the window is about " + id, within: 60, file: file, line: line) {
            isLive(book) && book.workspace.requestedSheetID == id && book.inspector.sections.parameters.state.spreadId == id && book.inspector.layoutPicker.state.spreadId == id
        }
        let index = ids(book).firstIndex(of: id)
        XCTAssertEqual([book.requested, book.active, book.canvas.document.selection, book.sidebar.sheets.currentIndex, book.workspace.requestedIndex, book.workspace.activeIndex],
                       Array(repeating: index, count: 6), file: file, line: line)
        XCTAssertEqual([book.selectedSpread, book.sidebar.sheets.current, book.workspace.activeSheetID, book.inspector.inspectorSheet, book.inspector.stateSheet], Array(repeating: id, count: 5), file: file, line: line)
        XCTAssertEqual(book.workspace.inspectorSubject, .sheet(id), file: file, line: line)
        XCTAssertEqual(book.editorBridge.reportedSelection?.spread, id, "the page", file: file, line: line)
    }
    /// Everything is drawn and read, and stays so for a moment.
    func quiet(_ book: BookWindowController) async throws {
        var since = ProcessInfo.processInfo.systemUptime
        try await wait(for: "a quiet window", within: 120) {
            if !isDrawn(book) || !isLive(book) || book.renderingLayoutKey != nil || !WorkspacePanel.allCases.allSatisfy(book.workspace.isSettled) { since = ProcessInfo.processInfo.systemUptime }
            return ProcessInfo.processInfo.systemUptime - since > 0.6
        }
    }
}
#endif
