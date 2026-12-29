#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
import ImageFlowUI
import XCTest

/// What a window shows of its book (`BookWorkspace`): the sidebar, the canvas, the live page and the Inspector are about the sheet that the user chose last, whatever comes late or
/// changes the order of the sheets, and an edit of another sheet leaves the panels alone.
@MainActor
final class WorkspaceStateAppTests: DrawnBookTestCase {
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
        let isMoved = await document.editing.edit([.moveSpread("coast", after: "weather")], label: "Moved", basedOn: book.shownSheets?.revision, ifStale: .apply)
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
        let isGone = await document.editing.edit([.removeSpread("weather")], label: "Removed", basedOn: book.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isGone)
        try await wait(for: "the sheet is gone") { !self.ids(book).contains("weather") }
        try await settled(on: next, book)
    }

    /// The sidebar's own edits select the sheet they are about, unless the user has gone elsewhere before the book had them.
    func testAnEditDoesNotTakeTheUserBackFromASheetChosenSince() async throws {
        let (_, book) = try await open(starterBook())
        try await drawn(book)
        for op in ["duplicate", "delete"] {
            try await select("coast", in: book)
            let count = ids(book).count, sheet = try XCTUnwrap(ids(book).firstIndex(of: "coast"))
            book.editing.settlePage = { try? await Task.sleep(for: .milliseconds(500)); return nil }
            book.sidebar.model.onAction?(op, sheet)
            try await Task.sleep(for: .milliseconds(100))
            try choose("weather", book)
            try await wait(for: op) { self.ids(book).count != count }
            book.editing.settlePage = { [weak book] in await book?.settlePage() }
            try await settled(on: "weather", book)
        }
        // One that is let alone goes to its sheet.
        let water = try XCTUnwrap(ids(book).firstIndex(of: "water"))
        try choose("water", book)
        book.sidebar.model.onAction?("duplicate", water)
        try await wait(for: "the copy") { book.requested == water + 1 && self.ids(book)[water] == "water" }
    }

    func testSheetsThatAreSelectedTogetherStaySoInAnotherOrderAndWithoutOne() async throws {
        let (document, book) = try await open(starterBook()), list = book.sidebar.sheets
        try await drawn(book)
        try await select("coast", in: book)
        for id in ["weather", "water"] { list.click(try XCTUnwrap(ids(book).firstIndex(of: id)), .toggles) }
        XCTAssertEqual(book.workspace.selectedSheetIDs, ["coast", "weather", "water"])
        XCTAssertEqual(book.workspace.requestedSheetID, "water")
        let isMoved = await document.editing.edit([.moveSpread("coast", after: "water")], label: "Moved", basedOn: book.shownSheets?.revision, ifStale: .apply)
        XCTAssertTrue(isMoved)
        try await wait(for: "the other order") { self.ids(book).firstIndex(of: "coast")! > self.ids(book).firstIndex(of: "water")! }
        XCTAssertEqual(book.workspace.selectedSheetIDs, ["coast", "weather", "water"])
        XCTAssertEqual(list.selection, book.workspace.selectedSheetIDs)
        XCTAssertEqual(book.workspace.selectedIndices.map { self.ids(book)[$0] }, ["weather", "water", "coast"])
        let isGone = await document.editing.edit([.removeSpread("weather")], label: "Removed", basedOn: book.shownSheets?.revision, ifStale: .apply)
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
            await document.editing.edit([.setParameter(ParameterAddress(sheet: sheet, page: .left, key: "align"), to: .text(ExactString(value)))], label: "Alignment", basedOn: book.shownSheets?.revision, ifStale: .apply)
        }
        let field = try XCTUnwrap(form.visibleFields.first { $0.target.key.text == "align" })
        guard case .options(let options) = field.parameter.kind, options.count > 1 else { return XCTFail("\(field.parameter.kind)") }

        let before = readings(), revision = form.basis?.revision
        // More than the edit queue can compare a choice with, were it still meant for the book of before (`EditQueue.known`).
        for number in 0..<20 {
            let isMade = await align("cottage", options[number % 2 == 0 ? 1 : 0])
            XCTAssertTrue(isMade, document.editing.refusals.words)
        }
        let made = await document.session.current
        XCTAssertGreaterThan(made.number, 16)
        try await wait(for: "the window has the last of them") { book.shownSheets?.number == made.number }
        try await quiet(book)
        XCTAssertEqual(readings(), before)
        XCTAssertEqual(picker.renderedTileCount, picker.state.choices.count)
        XCTAssertNotEqual(form.basis?.revision, revision)
        XCTAssertEqual(form.basis?.revision, made.snapshot.revision.id, "What is chosen now is meant for the newest book")

        // The Inspector still edits its sheet, and that has it read again.
        let isOwn = await align("settlements", options.first { $0 != field.value.text?.text }!)
        XCTAssertTrue(isOwn)
        try await wait(for: "the Inspector shows it") { form.visibleFields.first { $0.target.key.text == "align" }?.value != field.value }
        XCTAssertTrue(zip(readings(), before).allSatisfy { $0 > $1 }, "\(readings()) \(before)")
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
        defer { for book in [one, two] { book.sidebar.setMode(.expanded); book.setAssetsMode(.expanded); book.inspector.setMode(.expanded) } }
        for book in [one, two] {
            book.sidebar.setMode(.expanded)
            book.setAssetsMode(.expanded)
            book.inspector.setMode(.expanded)
            try await wait(for: "the sheets") { !book.canvas.document.sheetFrames.isEmpty && book.canvas.document.sheetFrames.count == self.ids(book).count }
        }
        try choose("coast", one)
        try choose("weather", two)
        one.sidebar.sheets.click(try XCTUnwrap(ids(one).firstIndex(of: "water")), .toggles)
        one.sidebar.setMode(.compact)
        one.setAssetsMode(.hidden)
        one.assetStrip.onChoose?()
        XCTAssertEqual(one.workspace.selectedSheetIDs, ["coast", "water"])
        XCTAssertEqual([one.workspace.requestedSheetID, two.workspace.requestedSheetID], ["water", "weather"])
        XCTAssertEqual(two.workspace.selectedSheetIDs, ["weather"])
        XCTAssertEqual([one.workspace.sidebarMode, one.workspace.assetsMode, one.workspace.inspectorMode], [.compact, .hidden, .expanded])
        XCTAssertEqual([two.workspace.sidebarMode, two.workspace.assetsMode, two.workspace.inspectorMode], [.expanded, .expanded, .expanded])
        XCTAssertEqual([one.chrome.sidebarMode, one.sidebar.mode, two.sidebar.mode], [.compact, .compact, .expanded])

        let photo = try XCTUnwrap(two.assets?.photos.first?.id)
        XCTAssertTrue(two.showInAssets(.photo, photo))
        XCTAssertEqual(two.workspace.inspectorSubject, .asset(AssetItem.key(.photo, photo)))
        XCTAssertEqual(one.workspace.inspectorSubject, .sheet("water"))
        try choose("coast", two)
        XCTAssertEqual(two.workspace.inspectorSubject, .sheet("coast"))
    }
}

private extension WorkspaceStateAppTests {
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
            return ProcessInfo.processInfo.systemUptime - since > 1
        }
    }
}
#endif
