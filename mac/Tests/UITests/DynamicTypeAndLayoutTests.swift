import CoreGraphics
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
        let choices = ["a", "b"].map { LayoutChoice(id: $0, label: $0, allowed: true, span: "page", consequence: "", aspectRatio: 1) }
        func height(_ label: CGFloat, isCompact: Bool = false) -> CGFloat { LayoutGrid(choices: choices, isCompact: isCompact, labelHeight: label).tiles(width: 236)[0].frame.height }
        XCTAssertEqual(height(30) - height(13), 17)
        XCTAssertEqual(height(30, isCompact: true), height(13, isCompact: true), "a rail has no labels")
        XCTAssertGreaterThanOrEqual(LayoutGrid.labelHeight, size(Text("Agy").font(.caption)).height)
    }

    func testThePartsOfACardAreInItAndApart() {
        var text = TextAsset(id: "a", title: "Towards Kegety", fileName: "a.md", excerpt: "We left early, before the wind came up over the lake", words: 620, originalPath: nil, usage: "Pages 6–7", unused: false)
        (text.provider, text.sourceState) = ("linked", "offline")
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
        crop.apply(EditBarSnapshot(kind: .crop, label: "Harbour", zoom: 1.4, minZoom: 1, maxZoom: 4, ppi: 240, resolutionStatus: .warn, canReset: true, canTurn: true, canRemove: true))
        text.apply(EditBarSnapshot(kind: .text, label: "Body", buttons: ["bold", "italic", "strike"].map { EditBarFormatButton(id: $0, label: $0, symbol: "B", active: $0 == "bold", isDisabled: false) }))
        for bar in [crop, text] {
            XCTAssertEqual(size(EditBarContentView(controller: bar)).height, EditBarContentView.barHeight)
        }
        for font in [Font.callout.weight(.semibold), .body.weight(.semibold), .subheadline.weight(.medium)] {
            XCTAssertLessThan(size(Text("Agy").font(font)).height, EditBarContentView.barHeight - 8)
        }
    }

    func testTheSidebarOfAnIPadHasTheHeaderAboveItsList() {
        let header = SidebarHeaderModel(), settings = BookSettings()
        header.title = "Coast"
        let alone = size(SidebarHeaderView(header: header, settings: settings)).height
        XCTAssertGreaterThan(alone, 60)
        var list = CGRect.zero
        let sidebar = SidebarView(header: header, settings: settings) { Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { list = $0 } }
        let host = show(sidebar, width: 220, height: 600)
        XCTAssertEqual(list.height, 600 - alone, accuracy: 1)
        header.isCompact = true
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.1)
        XCTAssertEqual(list.height, 600, "a rail is all list")
        XCTAssertEqual(size(SidebarHeaderView(header: header, settings: settings)).height, 0)
    }
}
#endif
