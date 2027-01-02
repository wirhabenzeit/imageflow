#if os(macOS)
import AppKit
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
        XCTAssertEqual(states(StatusBarContentView(chrome: chrome).assetsModes), ["Expanded": false, "Compact": true, "Hidden": false])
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
}
#endif
