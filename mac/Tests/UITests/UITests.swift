import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowSyncSetup
import ImageFlowUI
import XCTest

@MainActor
final class UITests: XCTestCase {
    func testChromeStateStatusPrecedenceAndSelectionHint() {
        let chrome = BookChromeState()
        XCTAssertEqual(chrome.displayedStatus, "Starting the editor…")

        chrome.report("Rendering spread 1…")
        chrome.setSelectionHint(true)
        XCTAssertEqual(chrome.displayedStatus, BookChromeState.selectionHint)

        chrome.setSelectionHint(false)
        XCTAssertEqual(chrome.displayedStatus, "")

        chrome.report("Ready")
        chrome.activeTask = .init(text: "Exporting…", done: 2, total: 10, canCancel: true)
        XCTAssertEqual(chrome.displayedStatus, "Exporting…")
        XCTAssertEqual(chrome.activeTask?.countText, "2/10")
        XCTAssertFalse(chrome.showsSpinner, "active task bar replaces indeterminate spinner")

        chrome.problem = "Could not save"
        XCTAssertEqual(chrome.displayedStatus, "Could not save", "persistent problem takes precedence")

        chrome.problem = nil
        chrome.activeTask = nil
        chrome.isBusy = true
        XCTAssertTrue(chrome.showsSpinner)
        XCTAssertEqual(chrome.displayedStatus, "Ready")
    }

    func testEmptyBookStateChoicesAndPresses() {
        let state = EmptyBookState()
        var opened = false
        var chosenLayout: Int?
        state.onOpening = { opened = true }
        state.onLayout = { chosenLayout = $0 }

        state.show(openingCount: 1, layoutLabels: ["Full Bleed", "Photo Grid"])
        XCTAssertTrue(state.isVisible)
        XCTAssertEqual(state.choices, ["Add the Opening Spread", "Full Bleed", "Photo Grid"])

        XCTAssertTrue(state.press("Add the Opening Spread"))
        XCTAssertTrue(opened)
        XCTAssertTrue(state.press("Photo Grid"))
        XCTAssertEqual(chosenLayout, 1)

        state.isEnabled = false
        XCTAssertFalse(state.press("Full Bleed"))
    }

    func testServiceBannerStateModesAndActions() {
        let state = ServiceBannerState()
        var retried = false
        var closed = false
        var copied: String?
        state.onRetry = { retried = true }
        state.onClose = { closed = true }
        state.onCopy = { copied = $0 }

        state.show(.reconnecting("Reconnecting…"))
        XCTAssertTrue(state.showsSpinner)
        XCTAssertEqual(state.buttonTitles, [])

        state.show(.notice(["Lost 1 edit"], copy: "Draft text"))
        XCTAssertEqual(state.buttonTitles, ["Copy Text", "OK"])
        XCTAssertTrue(state.press("Copy Text"))
        XCTAssertEqual(copied, "Draft text")
        XCTAssertTrue(state.press("OK"))
        XCTAssertTrue(state.isHidden)

        state.show(.stopped("Service stopped", detail: ["Too many crashes"], copy: nil))
        XCTAssertEqual(state.buttonTitles, ["Try Again", "Close Book"])
        XCTAssertTrue(state.press("Try Again"))
        XCTAssertTrue(retried)
        XCTAssertTrue(state.press("Close Book"))
        XCTAssertTrue(closed)
    }

    func testFindingsStateStepperAndSummary() {
        let p1 = BookFindingPlace(spread: "s1", place: "Pages 2–3")
        let p2 = BookFindingPlace(spread: "s2", page: "right", place: "Pages 4–5")
        let findings = [
            BookFinding(severity: .error, message: "Missing photo", count: 2, places: [p1, p2]),
            BookFinding(severity: .warning, message: "Low resolution", count: 1, places: []),
        ]
        var visited: [(BookFindingPlace, Bool)] = []
        let state = FindingsState(findings: findings) { visited.append(($0, $1)) }

        XCTAssertEqual(state.summary, "2 errors · 1 warning")
        XCTAssertEqual(state.stepCount, 3)
        XCTAssertEqual(state.positionText, "")

        state.step(forward: true)
        XCTAssertEqual(state.positionText, "1 of 3")
        XCTAssertEqual(visited.last?.0, p1)
        XCTAssertEqual(visited.last?.1, false)

        state.step(forward: true)
        XCTAssertEqual(state.positionText, "2 of 3")
        XCTAssertEqual(visited.last?.0, p2)

        state.step(forward: false)
        XCTAssertEqual(state.positionText, "1 of 3")

        // It stops at both ends.
        XCTAssertFalse(state.canStepBack)
        let before = visited.count
        state.step(forward: false)
        XCTAssertEqual(state.positionText, "1 of 3")
        XCTAssertEqual(visited.count, before)
        for _ in 0..<5 { state.step(forward: true) }
        XCTAssertEqual(state.positionText, "3 of 3")
        XCTAssertFalse(state.canStepForward)

        state.goToFirstPlace()
        XCTAssertEqual(visited.last?.0, p1)
        XCTAssertEqual(visited.last?.1, true)
    }

    func testFindingSaysWhatToDoAndListsOnlyPlacesWithAName() {
        let finding = BookFinding(severity: .error, message: "Does not compile", count: 1, fileText: "template/index.tsx:12:5",
                                  suggestion: "Fix the code.", places: [BookFindingPlace(path: "template/index.tsx"), BookFindingPlace(spread: "s1", place: "Pages 2–3")])
        XCTAssertEqual(finding.notes, ["template/index.tsx:12:5", "Fix the code."])
        XCTAssertEqual(finding.namedPlaces.map(\.text), ["Pages 2–3"])
        XCTAssertEqual(BookFinding(severity: .warning, message: "Empty box", count: 1, suggestion: "").notes, [])
    }

    func testAssetFilterStateControlsAndActions() {
        let state = AssetFilterState()
        var latest: AssetFilter?
        state.onFilter = { latest = $0 }
        state.configure(kind: .photo, filter: .all, sources: ["package", "photos"]) { ["stars", "flag", "color", "heart"].contains($0) }

        XCTAssertTrue(state.controlTitles().contains("✓ All Photos"))
        XCTAssertTrue(state.controlTitles().contains("[Clear Filters]"))

        XCTAssertTrue(state.choose(titled: "Unused"))
        XCTAssertEqual(latest?.placement, .unused)
        XCTAssertTrue(state.choose(titled: "Apple Photos"))
        XCTAssertEqual(latest?.sources, ["photos"])
        XCTAssertTrue(state.choose(titled: "3 Stars or More"))
        XCTAssertEqual(latest?.minRating, 3)
        XCTAssertTrue(state.choose(titled: "Red Label"))
        XCTAssertEqual(latest?.colors, [.red])
        XCTAssertTrue(state.choose(titled: "Favorites Only"))
        XCTAssertEqual(latest?.favoritesOnly, true)
        XCTAssertTrue(state.controlTitles().contains("Clear Filters"))

        XCTAssertTrue(state.choose(titled: "Clear Filters"))
        XCTAssertEqual(latest, .all)
    }

    func testAppSettingsStateChoicesAndTestHooks() {
        let state = AppSettingsState()
        var chosenSync: AppSettingsState.SyncChoice?
        var autoValue: Bool?
        state.onChooseSync = { chosenSync = $0 }
        state.onSetAutomatically = { autoValue = $0 }

        XCTAssertFalse(state.enabledButtonTitles.contains("iCloud"))
        state.canChooseICloud = true
        XCTAssertTrue(state.enabledButtonTitles.contains("iCloud"))
        XCTAssertTrue(state.choose(buttonTitle: "iCloud"))
        XCTAssertEqual(chosenSync, .iCloud)

        state.syncChoice = .iCloud
        state.syncIsConfigured = true
        state.syncAutomatically = true
        XCTAssertTrue(state.choose(buttonTitle: "Sync automatically"))
        XCTAssertEqual(autoValue, false)
    }
}
