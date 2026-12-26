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

    func testEditBarControllerCropTextAndSchemaOverflow() {
        let controller = EditBarController()
        var commands: [EditBarCommand] = []
        controller.onCommand = { commands.append($0) }

        // Crop mode: zoom slider tracks log scale and ignores echoed zoom while dragging.
        controller.apply(EditBarSnapshot(
            kind: .crop, label: "Main photo", zoom: 2.0, minZoom: 1.0, maxZoom: 4.0,
            ppi: 260, resolutionStatus: .warn, canReset: true, canTurn: true, canRemove: true
        ))
        XCTAssertTrue(controller.isVisible)
        XCTAssertEqual(controller.sliderLogZoom, log(2.0), accuracy: 0.001)

        controller.zoomEditingChanged(true)
        controller.zoomChanged(log(3.0))
        controller.apply(EditBarSnapshot(kind: .crop, label: "Main photo", zoom: 2.0, minZoom: 1.0, maxZoom: 4.0))
        XCTAssertEqual(controller.sliderLogZoom, log(3.0), accuracy: 0.001, "incoming echo must not overwrite active drag")
        // Leaving crop mode while slider is held must clear `isTrackingZoom` so later crops follow editor zoom.
        controller.apply(.none)
        XCTAssertFalse(controller.isTrackingZoom)
        controller.apply(EditBarSnapshot(kind: .crop, label: "Second photo", zoom: 1.5, minZoom: 1.0, maxZoom: 4.0))
        XCTAssertEqual(controller.sliderLogZoom, log(1.5), accuracy: 0.001, "later crop must follow editor zoom")
        controller.zoomEditingChanged(false)
        controller.rotate(reverse: true)
        controller.resetCrop()
        controller.removePhoto()
        controller.pressDone()
        XCTAssertTrue(commands.contains(.turn(by: -90)))
        XCTAssertTrue(commands.contains(.reset))
        XCTAssertTrue(commands.contains(.remove))
        XCTAssertTrue(commands.contains(.done))

        // Schema-driven bar: wide width keeps inline fields; narrow width moves excess behind More.
        let json = """
        {
          "schema": 1,
          "owner": { "kind": "element", "id": "map" },
          "revision": 7,
          "hint": "Map settings",
          "groups": [
            {
              "items": [
                { "kind": "label", "id": "title", "label": "Route Map", "tone": "title" },
                {
                  "kind": "menu",
                  "id": "style",
                  "label": "Style",
                  "detail": "Topo",
                  "options": [
                    { "id": "topo", "label": "Topo" },
                    { "id": "sat", "label": "Satellite", "separatorBefore": true }
                  ]
                },
                {
                  "kind": "parameter",
                  "id": "showTrack",
                  "field": {
                    "target": { "scope": "element", "owner": "map", "spread": "s1", "key": "showTrack" },
                    "label": "Show Track",
                    "value": true,
                    "param": { "type": "boolean", "label": "Show Track", "default": true }
                  }
                },
                {
                  "kind": "parameter",
                  "id": "zoom",
                  "field": {
                    "target": { "scope": "element", "owner": "map", "spread": "s1", "key": "zoom" },
                    "label": "Zoom Level",
                    "value": 12,
                    "param": { "type": "number", "label": "Zoom Level", "default": 12, "min": 1, "max": 20 }
                  }
                },
                { "kind": "button", "id": "recenter", "label": "Recenter" }
              ]
            }
          ]
        }
        """
        let bar = try! XCTUnwrap(EditBarDescription(json))
        controller.availableWidth = 900
        controller.apply(EditBarSnapshot(kind: .element, bar: bar))
        XCTAssertEqual(controller.inRowFields.count, 2)
        XCTAssertNil(controller.moreSettings)
        XCTAssertEqual(controller.titles, ["Style  Topo", "Show Track", "Zoom Level", "Recenter"])

        // Measured overflow drops inline fields into More even when estimates thought they fit.
        controller.shrinkRowIfOverflowing(measuredWidth: 960)
        XCTAssertEqual(controller.inRowFields.count, 1)
        XCTAssertNotNil(controller.moreSettings)
        XCTAssertEqual(controller.states.count, 2)

        controller.availableWidth = 360
        XCTAssertLessThan(controller.inRowFields.count, 2)
        XCTAssertNotNil(controller.moreSettings)
        XCTAssertEqual(controller.states.count, 2, "all fields stay reachable across row and More popover")
        XCTAssertTrue(controller.openMore())
        XCTAssertTrue(controller.isMorePresented)

        commands.removeAll()
        controller.chooseMenuOption(menuID: "style", optionID: "sat")
        controller.pressItemButton("recenter")
        controller.cancelEditing()
        XCTAssertEqual(commands, [
            .item(id: "style", revision: 7, value: .text(ExactString("sat"))),
            .item(id: "recenter", revision: 7, value: nil),
            .cancel,
        ])
    }

    /// SwiftUI measures anew only what gets another width, and a narrower bar alone changes none.
    func testTheAssetHeaderStepsDownWithoutAnotherMeasurement() {
        let state = AssetHeaderState()
        state.barWidth = 1000
        state.refineFitIfOverflowing(leadingWidth: 400, trailingWidth: 200, at: .full)
        XCTAssertEqual(state.barFit, .full)
        state.barWidth = 600
        XCTAssertEqual(state.barFit, .smallSearch)
        // As the strip does for each change of the book, before anything is drawn.
        state.recomputeFit()
        XCTAssertEqual(state.barFit, .smallSearch)
        state.refineFitIfOverflowing(leadingWidth: 340, trailingWidth: 200, at: .smallSearch)
        XCTAssertEqual(state.barFit, .smallSearch, "it fits")
        // Narrower again, twice before anything is drawn: past the step on show, not back to it.
        state.barWidth = 560
        state.barWidth = 550
        XCTAssertEqual(state.barFit, .symbols)
        state.refineFitIfOverflowing(leadingWidth: 340, trailingWidth: 190, at: .symbols)
        XCTAssertEqual(state.barFit, .withoutCounts, "without chips that step would change nothing")
        state.barWidth = 1000
        XCTAssertEqual(state.barFit, .full)
    }

    func testAssetHeaderStateResponsiveFitTabsAndChips() {
        let state = AssetHeaderState()
        state.offersFiles = true
        state.photoCounts = .init(shown: 2, total: 9)
        state.textCounts = .init(shown: 3, total: 3)
        state.fileCounts = .init(shown: 4, total: 4)
        state.tabFiltersActive = [.photo: true]
        state.activeFilter = AssetFilter(placement: .unused)
        state.activeTab = .photo

        state.barWidth = 1000
        XCTAssertEqual(state.barFit, .full)
        XCTAssertTrue(state.showsTitles)
        XCTAssertTrue(state.showsChips)
        XCTAssertTrue(state.showsCounts)
        XCTAssertEqual(state.tabTitles, ["Photos 2/9", "Texts 3", "Files 4"])
        XCTAssertEqual(state.chipTitles, ["Unused  ×"])
        XCTAssertEqual(state.searchFieldWidth, AssetHeaderState.fullSearchWidth)
        XCTAssertEqual(state.controls().map(\.name), ["Tabs", "Search", "Filter", "View", "Import", "Chip"])

        var removedFilter: AssetFilter?
        state.onRemoveChip = { removedFilter = $0 }
        XCTAssertTrue(state.removeChip(labeled: "Unused"))
        XCTAssertEqual(removedFilter, .all)

        state.activeTab = .text
        state.barWidth = 360
        XCTAssertGreaterThanOrEqual(state.barFit.rawValue, AssetHeaderState.BarFit.symbols.rawValue)
        XCTAssertFalse(state.showsTitles)
        XCTAssertEqual(state.controls().map(\.name).filter { $0 != "Chip" }, ["Tabs", "Search", "Filter", "View", "New Text", "Import"])

        state.activeTab = .file
        XCTAssertFalse(state.showsViewMenu)
        XCTAssertFalse(state.showsNewText)
        XCTAssertEqual(state.viewMenuSections(), [])

        // Honest `isCut` reporting when a control's frame is narrower than its natural width or past `barWidth`.
        state.activeTab = .photo
        state.barWidth = 400
        state.geometry.filter = CGRect(x: 350, y: 6, width: 60, height: 22)
        state.geometry.idealWidths["Filter"] = 70
        let filterControl = try! XCTUnwrap(state.controls().first { $0.name == "Filter" })
        XCTAssertTrue(filterControl.isCut, "squeezed and overflowing control must report isCut == true")

        // Single shared View menu model drives options and actions.
        state.multipleSources = true
        state.onUpdateView = { change in change(&state.viewOptions) }
        let sections = state.viewMenuSections()
        XCTAssertEqual(sections.map(\.heading), ["Sort Photos By", "Group Photos", nil])
        state.performViewMenuAction(.photoSort(.name))
        state.performViewMenuAction(.gapMinutes(360))
        state.performViewMenuAction(.toggleCaptureTime)
        XCTAssertEqual(state.viewOptions.photoSort, .name)
        XCTAssertEqual(state.viewOptions.grouping, .gap)
        XCTAssertEqual(state.viewOptions.gapMinutes, 360)
        XCTAssertTrue(state.viewOptions.showCaptureTime)
    }

    func testBookTrustStateWordingAndActions() {
        let origins = ["https://maps.example", "https://tiles.example"]
        let state = BookTrustState(origins: origins)
        var answers: [Bool] = []
        state.onAnswer = { answers.append($0) }

        XCTAssertEqual(state.message, "Trust this book’s template?")
        XCTAssertEqual(state.buttonTitles, ["Trust This Book", "Not Now"])
        XCTAssertEqual(
            state.detail,
            "Its template contains code that loads maps or data from:\nhttps://maps.example\nhttps://tiles.example\n\nTrust only books you made or got from someone you trust. A trusted book does not ask again, even when its template changes."
        )
        XCTAssertTrue(state.press(title: "Not Now"))
        XCTAssertTrue(state.press(title: "Trust This Book"))
        XCTAssertFalse(state.press(title: "Cancel"))
        XCTAssertEqual(answers, [false, true])
    }

    func testTheChoicesOfAProofAreRemembered() throws {
        let name = "proof-choices-" + UUID().uuidString, store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        var choices = ProofChoices(store)
        XCTAssertEqual([choices.spreadsPerSheet, choices.includesCover ? 1 : 0], [4, 1])
        choices.choose(spreadsPerSheet: 12)
        choices.choose(spreadsPerSheet: 5)
        choices.includesCover = false
        choices.save(to: store)
        XCTAssertEqual(ProofChoices(store), choices)
        XCTAssertEqual(ProofChoices(store).spreadsPerSheet, 12)
        // A book without a cover has none in its proof, whatever is chosen.
        choices.includesCover = true
        XCTAssertFalse(ProofOptionsState(choices, hasCover: false).includesCover)
        XCTAssertTrue(ProofOptionsState(choices, hasCover: true).includesCover)
    }

    func testTheQuestionBeforeAnExportSaysWhatItIsAbout() {
        let previews = ExportQuestionState(problems: "Lightroom is not running: 2 photos", isPreviewsOnly: true), errors = ExportQuestionState(problems: "", isPreviewsOnly: false)
        XCTAssertEqual(previews.title, "Export PDF with cached previews?")
        XCTAssertTrue(previews.consequence.contains("ORIGINAL UNAVAILABLE"))
        XCTAssertEqual(errors.title, "Export PDF with errors?")
        var answers: [Bool] = []
        errors.onAnswer = { answers.append($0) }
        errors.answer(false)
        errors.answer(true)
        XCTAssertEqual(answers, [false, true])
    }
}
