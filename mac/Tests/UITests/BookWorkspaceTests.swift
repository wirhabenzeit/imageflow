import ImageFlowBook
import ImageFlowBookCore
import Observation
import XCTest
@testable import ImageFlowUI

/// What one window shows of a book: the sheets by their IDs, the subject of the Inspector, the panels, and what a change has read anew.
@MainActor
final class BookWorkspaceTests: XCTestCase {
    private let sheets = [".cover", "a", "b", "c", "d"]
    private func workspace(_ requested: String? = "b") -> BookWorkspace {
        let workspace = BookWorkspace()
        workspace.show(sheetIDs: sheets)
        workspace.request(requested)
        return workspace
    }

    // MARK: Sheets

    func testThePreviewOfASheetStaysItsOwnWhereverItGoes() {
        let one = workspace()
        one.markDirty(["b", "new"])
        one.show(previews: Dictionary(uniqueKeysWithValues: sheets.map { ($0, "url of " + $0) }), of: "1")
        one.show(sheetIDs: [".cover", "new", "c", "b", "a"])
        XCTAssertEqual(one.previewURLs, ["url of .cover", "", "url of c", "url of b", "url of a"])
        XCTAssertEqual(one.dirtyIDs, ["b", "new"], "one can be out of date before it is listed")
        one.setDirty(false, at: 3)
        XCTAssertEqual(one.dirtyIDs, ["new"])
        one.show(sheetIDs: sheets)
        XCTAssertEqual(one.dirtyIDs, [])
        XCTAssertEqual(one.previewURL(at: 4), "", "a sheet that was gone is another one when it is back")
    }

    func testSheetsKeepTheirIDsAndTheirPlacesFollow() {
        let one = workspace()
        one.show(sheetIDs: [".cover", "c", "b", "d", "a"])
        XCTAssertEqual(one.requestedSheetID, "b", "ordered anew")
        XCTAssertEqual([one.requestedIndex, one.index(of: "a")], [2, 4])
        one.show(sheetIDs: [".cover", "new", "c", "b", "d", "a"])
        XCTAssertEqual([one.requestedIndex, one.index(of: "a")], [3, 5], "one more before them")
        one.show(sheetIDs: [".cover", "b", "d", "a"])
        XCTAssertEqual([one.requestedIndex, one.index(of: "a")], [1, 3], "others are gone")
        XCTAssertEqual(one.selectedSheetIDs, ["b"])
    }

    func testOnlyARequestedSheetThatIsGoneIsReplaced() {
        let one = workspace()
        one.show(sheetIDs: [".cover", "a", "c", "d"])
        XCTAssertEqual(one.requestedSheetID, "c", "the one in its place")
        XCTAssertEqual(one.selectedSheetIDs, ["c"])
        one.request("d")
        one.show(sheetIDs: [".cover", "a", "c"])
        XCTAssertEqual(one.requestedSheetID, "c", "the last")
        one.show(sheetIDs: [])
        XCTAssertNil(one.requestedSheetID)
        XCTAssertNil(one.requestedIndex)
        XCTAssertEqual(one.selectedSheetIDs, [])
        one.show(sheetIDs: ["x"])
        XCTAssertNil(one.requestedSheetID, "nobody has asked for it")
    }

    func testASheetThatTheBookHasNotIsNone() {
        let one = workspace()
        one.request("gone")
        XCTAssertNil(one.requestedSheetID)
        XCTAssertNil(one.sheet(at: 9))
        one.request(one.sheet(at: 3))
        XCTAssertEqual(one.requestedSheetID, "c")
    }

    func testSeveralSheetsStaySelectedTogether() {
        let one = workspace()
        one.select(["d", "b", "a", "gone"])
        XCTAssertEqual(one.selectedSheetIDs, ["a", "b", "d"])
        XCTAssertEqual(one.selectedIndices, [1, 2, 4])
        one.request("d")
        XCTAssertEqual(one.selectedSheetIDs, ["a", "b", "d"], "it is one of them")
        one.show(sheetIDs: [".cover", "d", "c", "b", "a"])
        XCTAssertEqual(one.selectedSheetIDs, ["a", "b", "d"])
        XCTAssertEqual(one.selectedIndices, [1, 3, 4])
        one.show(sheetIDs: [".cover", "d", "c", "a"])
        XCTAssertEqual(one.selectedSheetIDs, ["a", "d"], "the one that is gone")
        one.show(sheetIDs: [".cover", "c", "a"])
        XCTAssertEqual([one.requestedSheetID, one.selectedSheetIDs.sorted().joined()], ["c", "c"], "the shown one is gone, and what is in its place was not selected with them")
        one.select(["a", "c"])
        one.request(".cover")
        XCTAssertEqual(one.selectedSheetIDs, [".cover"], "any other is selected alone")
    }

    // MARK: Two of them

    func testTwoWorkspacesOfOneBookHaveNothingInCommon() {
        let one = workspace("a"), two = workspace("d")
        one.select(["a", "b"])
        one.select(photo: .init(spread: "a", page: nil, box: "hero"))
        one.sidebarMode = .hidden
        one.assetsMode = .compact
        one.inspectorMode = .compact
        XCTAssertEqual(two.requestedSheetID, "d")
        XCTAssertEqual(two.selectedSheetIDs, ["d"])
        XCTAssertEqual(two.inspectorSubject, .sheet("d"))
        XCTAssertEqual([two.sidebarMode, two.assetsMode, two.inspectorMode], [.expanded, .expanded, .expanded])
        // A change of the book is one of both, and each sees whether it concerns it.
        for workspace in [one, two] { workspace.show(sheetIDs: [".cover", "d", "b", "a"]) }
        XCTAssertEqual([one.requestedIndex, two.requestedIndex], [3, 1])
        XCTAssertTrue(one.refreshScope(for: ["a"], concernsSources: false).inspector)
        XCTAssertFalse(two.refreshScope(for: ["a"], concernsSources: false).inspector)
        let reading = one.read(.inspector, of: "a")
        XCTAssertEqual(two.readings(of: .inspector), 0)
        XCTAssertTrue(one.takes(reading))
    }

    // MARK: The Inspector and the panels

    func testTheInspectorIsAboutOneThing() {
        let one = workspace(), sections = InspectorSections(workspace: one)
        XCTAssertEqual(one.inspectorSubject, .sheet("b"))
        one.select(asset: AssetKey(.photo, "shore"))
        XCTAssertEqual(one.inspectorSubject, .asset(AssetKey(.photo, "shore")))
        XCTAssertEqual([sections.isPhotoSelected, sections.isAssetSelected], [false, true])
        XCTAssertFalse(sections.showsAsset, "nothing is known of it yet")
        one.select(photo: .init(spread: "b", page: .left, box: "hero"))
        XCTAssertEqual(one.inspectorSubject, .photo(spread: "b", page: .left, box: "hero"))
        XCTAssertEqual([sections.isPhotoSelected, sections.isAssetSelected, sections.showsPhoto], [true, false, true])
        one.select(photo: nil)
        XCTAssertEqual(one.inspectorSubject, .asset(AssetKey(.photo, "shore")), "it is still selected")
        one.select(asset: nil)
        one.request("c")
        XCTAssertEqual(one.inspectorSubject, .sheet("c"))
        XCTAssertEqual([sections.isPhotoSelected, sections.isAssetSelected], [false, false])
        one.select(photo: .init(spread: "c", page: nil, box: "hero"))
        one.show(sheetIDs: [".cover", "a"])
        XCTAssertEqual(one.inspectorSubject, .sheet("a"), "the photo went with its sheet")
    }

    func testTheBarsShowTheModesOfTheWorkspace() {
        let one = BookWorkspace(), chrome = BookChromeState(workspace: one)
        one.sidebarMode = .compact
        chrome.assetsMode = .hidden
        XCTAssertEqual([chrome.sidebarMode, one.assetsMode, chrome.inspectorMode], [.compact, .hidden, .expanded])
        XCTAssertFalse(chrome.assetsVisible)
        // SwiftUI hears of it through the bars' state as well.
        let isHeard = expectation(description: "heard")
        withObservationTracking { _ = chrome.inspectorMode } onChange: { isHeard.fulfill() }
        one.inspectorMode = .hidden
        wait(for: [isHeard], timeout: 1)
    }

    func testTheSelectionHintReplacesOnlyWhatIsPassing() {
        let chrome = BookChromeState()
        func shown(after status: BookChromeState.Status) -> String {
            chrome.report(status)
            chrome.setSelectionHint(true)
            return chrome.displayedStatus
        }
        for passing in [.none, .preparing("Preparing spread 2…")] as [BookChromeState.Status] { XCTAssertEqual(shown(after: passing), BookChromeState.selectionHint) }
        chrome.setSelectionHint(false)
        XCTAssertEqual(chrome.displayedStatus, "")
        // By what it is, not by how it begins.
        for lasting in [.message("Rendering is off."), .refusal("No."), .drawingProblem("No such map")] as [BookChromeState.Status] {
            XCTAssertEqual(shown(after: lasting), lasting.text)
            chrome.report(lasting.text)
            XCTAssertTrue(chrome.shows(lasting), "the same words again leave what they are")
        }
        chrome.problem = "The book is not saved."
        XCTAssertFalse(chrome.shows(.drawingProblem("No such map")), "a problem stands before it")
    }

    // MARK: What is read anew

    func testAnEditOfAnotherSheetReadsNeitherLayoutsNorInspector() {
        let one = workspace("a")
        XCTAssertEqual(one.refreshScope(for: ["b"], concernsSources: false), .init(sheets: true, layouts: false, inspector: false, bookSettings: false, assets: false))
        XCTAssertEqual(one.refreshScope(for: ["b", "c"], concernsSources: true), .init(sheets: true, layouts: false, inspector: false, bookSettings: false, assets: true))
        XCTAssertEqual(one.refreshScope(for: [], concernsSources: true), .init(sheets: true, layouts: false, inspector: false, bookSettings: false, assets: true), "a photo was imported")
        XCTAssertEqual(one.refreshScope(for: ["b", "a"], concernsSources: false), .init(sheets: true, layouts: true, inspector: true, bookSettings: false, assets: false))
        XCTAssertEqual(one.refreshScope(for: nil, concernsSources: false), .init(sheets: true, layouts: true, inspector: true, bookSettings: true, assets: false), "the whole book")
        one.request("b")
        XCTAssertTrue(one.refreshScope(for: ["b"], concernsSources: false).inspector, "as the user has it now")
        one.request(nil)
        XCTAssertTrue(one.refreshScope(for: ["b"], concernsSources: false).inspector, "nothing is known to be shown")
    }

    func testAnAnswerThatWasOvertakenIsNotShown() {
        let one = workspace("a")
        XCTAssertFalse(one.isSettled(.inspector), "nothing was read of the sheet yet")
        let first = one.read(.inspector, of: "a"), second = one.read(.inspector, of: "a"), third = one.read(.inspector, of: "a"), layouts = one.read(.layouts, of: "a")
        XCTAssertTrue(one.takes(first), "a slider that is dragged shows its values")
        XCTAssertFalse(one.isSettled(.inspector))
        XCTAssertTrue(one.takes(third))
        XCTAssertFalse(one.takes(second), "older than what is shown")
        XCTAssertFalse(one.takes(third), "once")
        XCTAssertTrue(one.isSettled(.inspector))
        XCTAssertTrue(one.takes(layouts), "each panel for itself")
        XCTAssertEqual([one.readings(of: .inspector), one.readings(of: .layouts)], [3, 1])

        let old = one.read(.inspector, of: "a")
        one.request("b")
        let new = one.read(.inspector, of: "b")
        XCTAssertFalse(one.takes(old), "of a sheet that the user has left")
        one.show(sheetIDs: [".cover", "b", "a"])
        XCTAssertTrue(one.takes(new), "the sheet is at another place, and the same")
    }

    func testAnAnswerFromBeforeTheUserLeftIsNotShownWhenTheyAreBack() {
        for panel in [WorkspacePanel.layouts, .inspector] {
            let one = workspace("a"), first = one.read(panel, of: "a")
            one.request("b")
            let other = one.read(panel, of: "b")
            one.request("a")
            let second = one.read(panel, of: "a")
            XCTAssertFalse(one.takes(first), "the sheet is the same, and the book may be another one by now")
            XCTAssertFalse(one.takes(other))
            XCTAssertFalse(one.isSettled(panel))
            XCTAssertTrue(one.takes(second))
            XCTAssertTrue(one.isSettled(panel))
        }
    }

    func testAnAnswerOfTheOtherPageIsNotShown() {
        let one = workspace("a")
        one.show(sheetIDs: sheets, split: ["a"])
        one.request(side: .left)
        let left = one.read(.inspector, of: "a", page: .left), layouts = one.read(.layouts, of: "a", page: .left)
        one.request(side: .right)
        XCTAssertFalse(one.takes(left))
        XCTAssertFalse(one.takes(layouts))
        XCTAssertFalse(one.isAbout("a", page: .left), "a click on a tile of the left page")
        XCTAssertTrue(one.isAbout("a", page: .right))
        let right = one.read(.inspector, of: "a", page: .right), wrong = one.read(.inspector, of: "a", page: .left)
        XCTAssertFalse(one.takes(wrong), "asked for a page that is not selected")
        XCTAssertTrue(one.takes(right))
        let both = one.selectionGeneration
        one.show(sheetIDs: sheets)
        XCTAssertTrue(one.isAbout("a", page: nil), "both pages have one layout now")
        XCTAssertGreaterThan(one.selectionGeneration, both)
        XCTAssertEqual(one.requestedSide, .right, "and the same one is selected")
        one.show(sheetIDs: sheets, split: ["a"])
        one.request("a")
        XCTAssertEqual(one.requestedPage, .right, "the same sheet again")
        one.request("b")
        XCTAssertNil(one.requestedSide, "a page is one of its sheet")
        one.request("a")
        XCTAssertEqual(one.requestedPage, .left, "the panels are about the left one until another is chosen")
        one.request(nil)
        one.request(side: .left)
        XCTAssertNil(one.requestedPage)
    }

    func testEveryStepOfASliderIsShownUntilANewerOneIs() {
        let one = workspace("a")
        one.show(sheetIDs: sheets, split: ["a"])
        one.request(side: .left)
        let generation = one.selectionGeneration, steps = (0..<5).map { _ in one.read(.inspector, of: "a", page: .left) }
        for step in [steps[0], steps[1], steps[3]] {
            // The editor tells of the same selection again and again, and the panels are other ones.
            one.request("a")
            one.request(side: .left)
            one.select(photo: nil)
            one.show(sheetIDs: one.sheetIDs.reversed(), split: ["a"])
            one.show(sheetIDs: sheets, split: ["a"])
            XCTAssertTrue(one.takes(step))
        }
        XCTAssertEqual(one.selectionGeneration, generation)
        XCTAssertFalse(one.takes(steps[2]), "older than what is shown")
        XCTAssertTrue(one.takes(steps[4]))
    }

    func testAnAnswerFromBeforeAnotherSubjectIsNotShown() {
        let one = workspace("a"), sheet = one.read(.inspector, of: "a")
        one.select(photo: .init(spread: "a", page: nil, box: "hero"))
        let photo = one.read(.inspector, of: "a")
        one.select(photo: nil)
        XCTAssertEqual(one.inspectorSubject, .sheet("a"))
        XCTAssertFalse(one.takes(sheet))
        XCTAssertFalse(one.takes(photo))
        XCTAssertTrue(one.takes(one.read(.inspector, of: "a")))
        let before = one.read(.inspector, of: "a")
        one.select(asset: AssetKey(.photo, "shore"))
        XCTAssertFalse(one.takes(before))
        XCTAssertTrue(one.takes(one.read(.inspector, of: "a")), "the sheet's settings are kept up to date behind it")
    }

    func testTheSettingsOfTheBookAreReadWhateverIsSelected() {
        let one = BookWorkspace(), empty = one.read(.bookSettings)
        XCTAssertTrue(one.takes(empty), "in a book without sheets")
        one.show(sheetIDs: sheets)
        let first = one.read(.bookSettings), second = one.read(.bookSettings)
        one.request("b")
        one.request(side: .right)
        XCTAssertTrue(one.takes(second))
        XCTAssertFalse(one.takes(first), "older than what is shown")
        XCTAssertTrue(one.isSettled(.bookSettings))
        XCTAssertEqual(one.readings(of: .inspector), 0)
    }
}

extension BookWorkspace {
    /// A book of which only the sheets are said, and which of them have a layout for each page.
    func show(sheetIDs: [String], split: Set<String> = []) {
        let list = SheetList(rows: sheetIDs.map { .init(id: ExactString($0), pages: "", name: "", isMovable: true, canSwapPages: false) })
        show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: list, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: sheetIDs.map { $0 == ".cover" ? [] : [.left, .right] }), split: split))
    }
}
