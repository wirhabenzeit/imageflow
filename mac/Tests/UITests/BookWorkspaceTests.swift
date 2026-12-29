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

    func testSheetsKeepTheirIDsAndTheirPlacesFollow() {
        let one = workspace()
        one.follow(requested: 2, active: 1)
        XCTAssertEqual([one.requestedSheetID, one.activeSheetID], ["b", "a"])
        one.show(sheetIDs: [".cover", "c", "b", "d", "a"])
        XCTAssertEqual([one.requestedSheetID, one.activeSheetID], ["b", "a"], "ordered anew")
        XCTAssertEqual([one.requestedIndex, one.activeIndex], [2, 4])
        one.show(sheetIDs: [".cover", "new", "c", "b", "d", "a"])
        XCTAssertEqual([one.requestedIndex, one.activeIndex], [3, 5], "one more before them")
        one.show(sheetIDs: [".cover", "b", "d", "a"])
        XCTAssertEqual([one.requestedIndex, one.activeIndex], [1, 3], "others are gone")
        XCTAssertEqual(one.selectedSheetIDs, ["b"])
    }

    func testOnlyARequestedSheetThatIsGoneIsReplaced() {
        let one = workspace()
        one.follow(requested: 2, active: 2)
        one.show(sheetIDs: [".cover", "a", "c", "d"])
        XCTAssertEqual(one.requestedSheetID, "c", "the one in its place")
        XCTAssertNil(one.activeSheetID)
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
        one.follow(requested: 9, active: nil)
        XCTAssertNil(one.requestedSheetID)
        XCTAssertNil(one.activeSheetID)
        one.follow(requested: 3, active: nil)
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
        one.select(asset: "photo:shore")
        XCTAssertEqual(one.inspectorSubject, .asset("photo:shore"))
        XCTAssertEqual([sections.isPhotoSelected, sections.isAssetSelected], [false, true])
        XCTAssertFalse(sections.showsAsset, "nothing is known of it yet")
        one.select(photo: .init(spread: "b", page: "left", box: "hero"))
        XCTAssertEqual(one.inspectorSubject, .photo(spread: "b", page: "left", box: "hero"))
        XCTAssertEqual([sections.isPhotoSelected, sections.isAssetSelected, sections.showsPhoto], [true, false, true])
        one.select(photo: nil)
        XCTAssertEqual(one.inspectorSubject, .asset("photo:shore"), "it is still selected")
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

    // MARK: What is read anew

    func testAnEditOfAnotherSheetReadsNeitherLayoutsNorInspector() {
        let one = workspace("a")
        XCTAssertEqual(one.refreshScope(for: ["b"], concernsSources: false), .init(sheets: true, layouts: false, inspector: false, assets: false))
        XCTAssertEqual(one.refreshScope(for: ["b", "c"], concernsSources: true), .init(sheets: true, layouts: false, inspector: false, assets: true))
        XCTAssertEqual(one.refreshScope(for: [], concernsSources: true), .init(sheets: true, layouts: false, inspector: false, assets: true), "a photo was imported")
        XCTAssertEqual(one.refreshScope(for: ["b", "a"], concernsSources: false), .init(sheets: true, layouts: true, inspector: true, assets: false))
        XCTAssertEqual(one.refreshScope(for: nil, concernsSources: false), .init(sheets: true, layouts: true, inspector: true, assets: false), "the whole book")
        one.request("b")
        XCTAssertTrue(one.refreshScope(for: ["b"], concernsSources: false).inspector, "as the user has it now")
        one.request(nil)
        XCTAssertTrue(one.refreshScope(for: ["b"], concernsSources: false).inspector, "nothing is known to be shown")
    }

    func testAnAnswerThatWasOvertakenIsNotShown() {
        let one = workspace("a")
        XCTAssertTrue(one.isSettled(.inspector))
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
}
