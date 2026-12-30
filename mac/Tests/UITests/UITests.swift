import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowSyncSetup
import ImageFlowUI
import XCTest

@MainActor
final class UITests: XCTestCase {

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
        controller.turn(.left)
        controller.resetCrop()
        controller.removePhoto()
        controller.pressDone()
        XCTAssertTrue(commands.contains(.turn(.left)))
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

    private func photo(_ id: String, unused: Bool, provider: String) -> PhotoAsset {
        PhotoAsset(id: id, title: id, fileName: id + ".jpg", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: unused, aspectRatio: nil, provider: provider)
    }

    func testAssetHeaderStateResponsiveFitTabsAndChips() {
        let list = AssetStripModel(), state = AssetHeaderState(list)
        list.apply(AssetState(photos: (0..<9).map { photo("p\($0)", unused: $0 < 2, provider: $0 < 5 ? "package" : "photos") },
                              texts: (0..<3).map { TextAsset(id: "t\($0)", title: "", fileName: "", excerpt: "", words: 0, originalPath: nil, usage: "", unused: false) },
                              files: (0..<4).map { FileAsset(id: "f\($0)", fileName: "", originalPath: nil, usage: "", unused: false) }))
        list.setFilter(.unused)

        state.barWidth = 1000
        XCTAssertEqual(state.barFit, .full)
        XCTAssertTrue(state.showsTitles)
        XCTAssertTrue(state.showsChips)
        XCTAssertTrue(state.showsCounts)
        XCTAssertEqual(state.tabTitles, ["Photos 2/9", "Texts 3", "Files 4"])
        XCTAssertEqual(state.chipTitles, ["Unused  ×"])
        XCTAssertEqual(state.searchFieldWidth, AssetHeaderState.fullSearchWidth)
        XCTAssertEqual(state.controls().map(\.name), ["Tabs", "Search", "Filter", "View", "Import", "Chip"])

        XCTAssertTrue(state.removeChip(labeled: "Unused"))
        XCTAssertEqual(list.activeFilter, .all)

        list.setTab(.text)
        state.barWidth = 360
        XCTAssertGreaterThanOrEqual(state.barFit.rawValue, AssetHeaderState.BarFit.symbols.rawValue)
        XCTAssertFalse(state.showsTitles)
        XCTAssertEqual(state.controls().map(\.name).filter { $0 != "Chip" }, ["Tabs", "Search", "Filter", "View", "New Text", "Import"])

        list.setTab(.file)
        XCTAssertFalse(state.showsViewMenu)
        XCTAssertFalse(state.showsNewText)
        XCTAssertEqual(state.viewMenuSections(), [])

        // Honest `isCut` reporting when a control's frame is narrower than its natural width or past `barWidth`.
        list.setTab(.photo)
        state.barWidth = 400
        state.geometry.filter = CGRect(x: 350, y: 6, width: 60, height: 22)
        state.geometry.idealWidths["Filter"] = 70
        let filterControl = try! XCTUnwrap(state.controls().first { $0.name == "Filter" })
        XCTAssertTrue(filterControl.isCut, "squeezed and overflowing control must report isCut == true")

        // Single shared View menu model drives options and actions.
        let sections = state.viewMenuSections()
        XCTAssertEqual(sections.map(\.heading), ["Sort Photos By", "Group Photos", nil])
        state.performViewMenuAction(.photoSort(.name))
        state.performViewMenuAction(.gapMinutes(360))
        state.performViewMenuAction(.toggleCaptureTime)
        XCTAssertEqual(list.viewOptions.photoSort, .name)
        XCTAssertEqual(list.viewOptions.grouping, .gap)
        XCTAssertEqual(list.viewOptions.gapMinutes, 360)
        XCTAssertTrue(list.viewOptions.showCaptureTime)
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

    func testTheQuestionBeforeABookIsConverted() {
        let state = ConversionQuestionState(name: "Summer", copy: "Summer (ImageFlow 1.1).imageflow", copySize: nil), large = ConversionQuestionState(name: "Summer", copy: "Copy.imageflow", copySize: 2_000_000)
        var answers: [ConversionQuestionState.Answer] = []
        state.onAnswer = { answers.append($0) }
        XCTAssertEqual(state.message, "Edit “Summer” with this version of ImageFlow?")
        XCTAssertEqual(state.buttonTitles, ["Convert", "Keep a Copy and Convert", "Don’t Edit"])
        XCTAssertTrue(state.texts[1].contains("ImageFlow 1.1 and earlier can then no longer open it"))
        XCTAssertTrue(state.aboutCopy.contains("“Summer (ImageFlow 1.1).imageflow”") && !state.aboutCopy.contains("takes"))
        XCTAssertTrue(large.aboutCopy.contains("It takes 2 MB"), large.aboutCopy)
        for title in state.buttonTitles { XCTAssertTrue(state.press(title: title)) }
        XCTAssertFalse(state.press(title: "Cancel"))
        XCTAssertEqual(answers, [.convert, .keepCopy, .decline])
    }

    func testTheQuestionAfterAnotherMacHasConvertedTheBook() {
        let state = ConversionQuestionState(name: "Summer", copy: "Copy.imageflow", copySize: nil, isConvertedElsewhere: true)
        var answers: [ConversionQuestionState.Answer] = []
        state.onAnswer = { answers.append($0) }
        XCTAssertEqual(state.message, "“Summer” was converted on another Mac. Convert it here, too?")
        XCTAssertEqual(state.buttonTitles, ["Convert", "Keep a Copy and Convert", "Not Now"])
        XCTAssertFalse(state.press(title: "Don’t Edit"))
        XCTAssertTrue(state.press(title: "Not Now"))
        XCTAssertEqual(answers, [.notNow])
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
