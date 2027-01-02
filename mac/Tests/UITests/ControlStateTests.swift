#if os(macOS)
import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowPageChannel
@testable import ImageFlowUI
import SwiftUI
import XCTest

/// What is on, chosen or off is said by the control itself: to the menu that draws it, and to VoiceOver. A colour or a symbol in the title says it to neither.
@MainActor
final class ControlStateTests: XCTestCase {
    private func states(_ items: some View) -> [String: Bool] {
        let menu = NSHostingMenu(rootView: items)
        menu.update()
        return Dictionary(menu.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader }.map { ($0.title, $0.state == .on) }) { one, _ in one }
    }

    func testMenusHaveTheChoiceAsAStateOfTheirItems() {
        let list = AssetStripModel(), header = AssetHeaderState(list)
        list.updateView { $0.photoSort = .name; $0.grouping = .gap; $0.gapMinutes = 45 }
        let view = states(AssetHeaderContentView(state: header).viewMenuItems)
        XCTAssertEqual(view.filter(\.value).map(\.key).sorted(), ["Custom…", "Name"])
        XCTAssertEqual(view["Capture Time"], false)

        let chrome = BookChromeState()
        chrome.assetsMode = .compact
        XCTAssertEqual(states(AssetsModeMenu(chrome: chrome)), ["Expanded": false, "Compact": true, "Hidden": false])
    }

    func testControlsThatDrawTheirStateSayIt() throws {
        let bar = EditBarController()
        bar.apply(EditBarState(kind: .text, label: "Body", buttons: [EditBarButton(id: "bold", label: "Bold", symbol: "B", active: true), EditBarButton(id: "italic", label: "Italic", symbol: "I", active: false),
                                                                     EditBarButton(id: "strike", label: "Strikethrough", symbol: "S", active: false, disabled: true)]))
        let format = AccessibilityTree(EditBarContentView(controller: bar))
        XCTAssertEqual(["Bold", "Italic", "Strikethrough"].map { format[$0]?.role }, ["AXCheckBox", "AXCheckBox", "AXCheckBox"])
        XCTAssertEqual(["Bold", "Italic", "Strikethrough"].map { format[$0]?.isOn }, [true, false, false])
        XCTAssertEqual(["Bold", "Italic", "Strikethrough"].map { format[$0]?.isEnabled }, [true, true, false])

        let chrome = BookChromeState()
        for mode in PanelMode.allCases {
            chrome.assetsMode = mode
            let assets = AccessibilityTree(StatusBarContentView(chrome: chrome))["Assets"]
            XCTAssertEqual([assets?.role, assets?.value], ["AXCheckBox", mode == .hidden ? "0" : "1"], mode.title)
        }

        let list = AssetStripModel(), header = AssetHeaderState(list)
        list.setFilter(AssetFilter(minRating: 3, colors: [.red]))
        header.showFilter(true)
        let filter = AccessibilityTree(AssetFilterContentView(state: header.filter))
        XCTAssertEqual(["3 Stars or More", "4 Stars or More", "Red label", "Green label"].map { filter[$0]?.value }, ["1", "0", "1", "0"])

        let photos = [PhotoChoice(id: "a", title: "Harbour", isEnabled: true), PhotoChoice(id: "b", title: "Lake", isEnabled: false)]
        let picker = AccessibilityTree(PhotoPicker(title: "Search", choices: photos, thumbnailPath: { _ in nil }, choose: { _ in }))
        XCTAssertEqual(["Harbour", "Lake"].map { picker[$0]?.isEnabled }, [true, false])
    }

    /// What takes a drag or a key held down with the pointer has an action of its own, for the one sheet or asset that VoiceOver is at.
    func testTheListsOfferWithoutThePointerWhatADragDoes() throws {
        let workspace = BookWorkspace(), sidebar = SidebarModel(workspace: workspace), end = SheetList.Actions(up: true, start: true)
        let state = SheetList(rows: [.init(id: ExactString(".cover"), pages: "Cover", name: "", isMovable: false, canSwapPages: false, actions: .init()),
                                     .init(id: ExactString("a"), pages: "1–2", name: "", isMovable: true, canSwapPages: false, actions: .init(down: true, end: true)),
                                     .init(id: ExactString("b"), pages: "3–4", name: "", isMovable: true, canSwapPages: true, actions: end)])
        var asked: [String] = []
        sidebar.onCommand = { asked.append("\($0) \($1.joined(separator: " "))") }
        sidebar.onSelect = { workspace.request($0) }
        sidebar.groupActions = { _ in .init() }
        workspace.show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: state, info: BookInfo(title: "", hasCover: true), pages: PageSteps(halves: []), split: []))
        workspace.request("a")
        sidebar.update(items: state.ids.map { SheetItem(url: URL(fileURLWithPath: "/tmp/\($0).png")) }, state: state)
        func list() -> AccessibilityTree { AccessibilityTree(SheetListView(model: sidebar.list).coordinateSpace(.named(SidebarView.space)), size: CGSize(width: 220, height: 700)) }
        let sheets = list()
        XCTAssertEqual(["Cover", "1–2", "3–4"].map { sheets[$0]?.isSelected }, [false, true, false])
        func actions(_ sheet: AccessibilityTree.Element?) -> Set<String> { Set(sheet?.actions ?? ["none such"]) }
        XCTAssertEqual(actions(sheets["Cover"]), [])
        XCTAssertEqual(actions(sheets["1–2"]), ["Move Down", "Move to End"], "The one sheet that is selected stays selected")
        XCTAssertEqual(actions(sheets["3–4"]), ["Move Up", "Move to Start", "Swap Pages", "Add to Selection"])
        XCTAssertEqual(["Move Up", "Swap Pages", "Add to Selection"].map { sheets["3–4"]?.perform($0) }, [true, true, true])
        XCTAssertEqual(asked, ["moveUp b", "swapPages b"])
        XCTAssertEqual(sidebar.list.selectedIDs, ["a", "b"])
        XCTAssertTrue(actions(list()["3–4"]).contains("Remove from Selection"))

        let strip = AssetStripModel(), tiles = AssetTilesModel(strip)
        strip.onChange = { [weak tiles] change, _ in tiles?.changed(change) }
        tiles.resize(to: CGSize(width: 600, height: 120))
        strip.apply(AssetState(photos: (1...3).map { AssetItem(.photo(.init(aspectRatio: 1, captured: "2024-07-0\($0)T10:00:00")), source: "p\($0)", name: "p\($0)", fileName: "p\($0).jpg", provider: .package) }, texts: []))
        strip.updateView { $0.grouping = .day }
        func row() -> AccessibilityTree { AccessibilityTree(AssetTilesView(model: tiles), size: CGSize(width: 600, height: 120)) }
        XCTAssertEqual(row().elements.filter { $0.role == "AXHeading" }.count, 3, "\(row().elements.map { ($0.role, $0.label) })")
        for photo in row().elements.filter({ $0.actions.contains("Add to Selection") }).prefix(2) { XCTAssertTrue(photo.perform("Add to Selection")) }
        XCTAssertEqual(tiles.selection.count, 2)
        XCTAssertEqual(row().elements.count { $0.actions.contains("Remove from Selection") && $0.isSelected }, 2)
    }
}
#endif
