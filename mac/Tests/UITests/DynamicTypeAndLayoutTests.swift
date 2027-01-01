import CoreGraphics
import ImageFlowBookCore
import ImageFlowPageChannel
@testable import ImageFlowUI
import SwiftUI
import XCTest
#if os(macOS)
import AppKit

/// Parts of a fixed size and the text in them. macOS draws every text style at one size, whatever `dynamicTypeSize` says, so what grows on an iPad is held here by the sizes that are asked for.
@MainActor
final class DynamicTypeAndLayoutTests: XCTestCase {
    private func size(_ view: some View) -> CGSize { NSHostingView(rootView: view).fittingSize }
    /// Lays the view out at this size, and runs what it reports of itself.
    private func show(_ view: some View, width: CGFloat, height: CGFloat) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(view))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.05)
        return host
    }

    func testPartsOfATileFollowTheTextSizeOnlyAsFarAsThereIsRoom() {
        struct Probe: View {
            @Environment(\.dynamicTypeSize) var size
            let found: (DynamicTypeSize) -> Void
            var body: some View { Color.clear.onAppear { found(size) } }
        }
        for (chosen, wanted) in [(DynamicTypeSize.small, DynamicTypeSize.small), (.xxLarge, .xxLarge), (.accessibility5, .xxxLarge)] {
            var found: DynamicTypeSize?
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Probe { found = $0 }.compactTextSize().dynamicTypeSize(chosen))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date() + 0.05)
            XCTAssertEqual(found, wanted)
        }
    }

    func testARowOfLayoutsIsAsTallAsItsLabelsNeed() {
        let choices = ["a", "b"].map { LayoutChoice(id: $0, label: $0, allowed: true, span: .page, consequence: "", aspectRatio: 1) }
        func height(_ label: CGFloat, isCompact: Bool = false) -> CGFloat { LayoutGrid(choices: choices, isCompact: isCompact, labelHeight: label).tiles(width: 236)[0].frame.height }
        XCTAssertEqual(height(30) - height(13), 17)
        XCTAssertEqual(height(30, isCompact: true), height(13, isCompact: true), "a rail has no labels")
        // The picker takes the line as it is drawn on this Mac: 13 points, and 15 or 17 where a language of the reader has tall letters (`-AppleLanguages "(en, th)"`).
        let line = size(Text("Agy").font(.caption)).height, picker = LayoutPickerModel()
        picker.apply(LayoutsState(spreadId: "coast", page: nil, current: "a", previewKey: "k", batchRenderURL: "render", choices: choices), images: nil)
        var shown: CGFloat = 0
        _ = show(LayoutPickerView(model: picker).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shown = $0 }, width: 236, height: 300)
        XCTAssertEqual(shown, LayoutGrid(choices: choices, isCompact: false, labelHeight: line).tiles(width: 236)[0].frame.maxY)
    }

    func testThePartsOfACardAreInItAndApart() {
        let text = AssetItem(.text(.init(excerpt: "We left early, before the wind came up over the lake", words: 620)), source: "a", name: "Towards Kegety", fileName: "a.md", provider: .linked, state: .offline, usage: "Pages 6–7", isUnused: false)
        for height in [60.0, 90, 130] {
            let model = AssetTextCardModel()
            model.show(text, isSelected: false, showSourceBadge: true) {}
            let host = show(AssetTextCard(model: model), width: 220, height: height), frames = model.parts.frames
            XCTAssertEqual(Set(frames.keys), height < 100 ? ["source", "title", "edit", "excerpt", "line"] : ["source", "title", "edit", "file", "excerpt", "line"], "\(height)")
            for (name, frame) in frames { XCTAssertTrue(host.bounds.contains(frame), "\(name) at \(height): \(frame)") }
            let column = ["title", "file", "excerpt", "line"].compactMap { frames[$0] }
            for (upper, lower) in zip(column, column.dropFirst()) { XCTAssertLessThanOrEqual(upper.maxY, lower.minY + 0.5, "at \(height)") }
        }
    }

    /// The bar has one height, which its host gives it, too.
    func testEveryBarHasTheHeightOfABar() {
        let crop = EditBarController(), text = EditBarController()
        crop.apply(EditBarState(kind: .crop, label: "Harbour", zoom: 1.4, minZoom: 1, maxZoom: 4, ppi: 240, resolutionStatus: .warn, canReset: true, canTurn: true, canRemove: true))
        text.apply(EditBarState(kind: .text, label: "Body", buttons: ["bold", "italic", "strike"].map { EditBarButton(id: $0, label: $0, symbol: "B", active: $0 == "bold") }))
        for bar in [crop, text] {
            XCTAssertEqual(size(EditBarContentView(controller: bar)).height, EditBarContentView.barHeight)
        }
        for font in [Font.callout.weight(.semibold), .body.weight(.semibold), .subheadline.weight(.medium)] {
            XCTAssertLessThan(size(Text("Agy").font(font)).height, EditBarContentView.barHeight - 8)
        }
    }

    /// The settings of the row go behind More one after another as the room gets less. None goes while there is room for it, and the bar is never wider than it may be.
    func testSettingsGoBehindMoreAsTheBarGetsNarrower() throws {
        func field(_ key: String) -> String {
            #"{ "kind": "parameter", "id": "\#(key)", "field": { "target": { "scope": "element", "owner": "map", "spread": "s1", "key": "\#(key)" }, "label": "\#(key)", "value": 12, "param": { "type": "number", "label": "\#(key)", "default": 12, "min": 1, "max": 20 } } }"#
        }
        let description = try XCTUnwrap(Record(parsing: #"{ "schema": 1, "owner": { "kind": "element", "id": "map" }, "revision": 1, "groups": [{ "items": [{ "kind": "label", "id": "title", "label": "Route" }, \#(["Width", "Distance", "Line spacing"].map(field).joined(separator: ", "))] }] }"#).flatMap(EditBarDescription.init))
        let bar = EditBarController()
        bar.apply(EditBarState(kind: .element, bar: description))
        XCTAssertEqual(bar.rowFields.count, 3)
        let own = size(EditBarContentView(controller: bar)).width
        func width(in room: CGFloat) -> CGFloat {
            bar.availableWidth = room
            return size(EditBarContentView(controller: bar)).width
        }
        XCTAssertEqual(width(in: own.rounded(.up)), own, accuracy: 1)
        var shown: [CGFloat] = []
        for room in stride(from: own + 40, through: 260, by: -10) {
            let width = width(in: room)
            XCTAssertLessThanOrEqual(width, room)
            if shown.last != width { shown.append(width) }
        }
        XCTAssertEqual(shown, shown.sorted(by: >))
        XCTAssertEqual(shown.count, 4, "three settings, two, one and none: \(shown)")
        // The same bar, whose width changes while it is on show.
        let host = NSHostingView(rootView: EditBarContentView(controller: bar))
        for (room, expected) in [(own + 40, shown[0]), (shown[1] + 1, shown[1]), (shown[3] + 1, shown[3]), (own + 40, shown[0])] {
            bar.availableWidth = room
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.intrinsicContentSize.width, expected, accuracy: 1)
        }
    }

    func testTheSidebarHasTheHeaderAboveItsList() {
        let workspace = BookWorkspace(), model = SidebarModel(workspace: workspace)
        model.header.title = "Coast"
        let host = show(SidebarView(model), width: 220, height: 600)
        XCTAssertGreaterThan(model.list.frame.minY, 60)
        XCTAssertEqual(model.list.frame.maxY, 600, accuracy: 1)
        workspace.sidebarMode = .compact
        model.modeChanged()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.1)
        XCTAssertEqual(model.list.frame.height, 600, "a rail is all list")
    }
}
#endif
