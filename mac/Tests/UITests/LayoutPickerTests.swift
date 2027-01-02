import ImageFlowBookCore
import CoreGraphics
@testable import ImageFlowUI
import XCTest

@MainActor
final class LayoutPickerTests: XCTestCase {
    private func choice(_ id: String, allowed: Bool = true, span: Span = .spread) -> LayoutChoice {
        LayoutChoice(id: id, label: id, allowed: allowed, span: span, consequence: "", aspectRatio: span == .spread ? 2 : 1)
    }
    private func state(_ choices: [LayoutChoice], current: String?, previewKey: String, spreadId: String = "coast") -> LayoutsState {
        LayoutsState(spreadId: spreadId, page: nil, current: current, previewKey: previewKey, batchRenderURL: "render", choices: choices)
    }
    private func image() -> CGImage {
        CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }

    func testStateAppliesChoicesAndImagesWithoutFlashing() {
        let picker = LayoutPickerModel()
        picker.apply(state([choice("a"), choice("b")], current: "a", previewKey: "k1"), images: nil)
        XCTAssertEqual(picker.renderedTileCount, 0, "nothing has rendered yet")
        picker.applyImages(["a": image()], for: "k1")
        XCTAssertEqual(picker.renderedTileCount, 1)
        // A batch for another key — the user switched sheets while it rendered — is ignored.
        picker.applyImages(["b": image()], for: "k0")
        XCTAssertEqual(picker.renderedTileCount, 1)
        picker.apply(state([choice("a"), choice("b")], current: "b", previewKey: "k2"), images: nil)
        XCTAssertEqual(picker.renderedTileCount, 1, "a state refresh never drops painted tiles")
        // A cached batch paints every tile at once.
        picker.apply(state([choice("a"), choice("b")], current: "b", previewKey: "k2"), images: ["a": image(), "b": image()])
        XCTAssertEqual(picker.renderedTileCount, 2)
    }

    func testTheTilesOfTheLastSheetStayUntilThoseOfTheNextReplaceThemAll() {
        let picker = LayoutPickerModel()
        picker.apply(state([choice("a"), choice("b")], current: "a", previewKey: "k1"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .placeholder, "b": .placeholder], "nothing was there to keep")
        picker.applyImages(["a": image(), "b": image()], for: "k1")
        picker.apply(state([choice("a"), choice("b"), choice("c")], current: "b", previewKey: "k2", spreadId: "dunes"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .earlier, "b": .earlier, "c": .empty])
        XCTAssertEqual(picker.renderedTileCount, 0, "they are not the previews of this sheet")
        // Two sheets on, before any preview came: still those that were on show.
        picker.apply(state([choice("a"), choice("c")], current: "a", previewKey: "k3", spreadId: "coves"), images: nil)
        XCTAssertEqual(picker.looks, ["a": .earlier, "c": .empty])
        picker.applyImages(["a": image()], for: "k2")
        XCTAssertEqual(picker.looks, ["a": .earlier, "c": .empty], "of a sheet that is left")
        picker.applyImages(["a": image()], for: "k3")
        XCTAssertEqual(picker.looks, ["a": .preview, "c": .placeholder], "all at once: one that could not be drawn says so")
    }

    func testAClickChoosesOnlyWhatChangesSomething() {
        let picker = LayoutPickerModel(), choices = [choice("a"), choice("b"), choice("c", allowed: false)]
        var chosen: [String] = []
        picker.onChoose = { chosen.append($0) }
        picker.apply(state(choices, current: "a", previewKey: "k1"), images: nil)
        choices.forEach(picker.choose)
        XCTAssertEqual(chosen, ["b"])
    }

    /// Between the grid and the rail each layout goes from its place in the one to that in the other, at the trailing edge of the Inspector.
    func testTheTilesGoBetweenTheGridAndTheRail() {
        let choices = [choice("a"), choice("b", span: .page), choice("c", span: .page)]
        func frames(_ opening: CGFloat) -> [CGRect] { LayoutGrid(choices: choices, isCompact: false, slide: PanelSlide(opening: opening, width: 280)).tiles(width: 256).map(\.frame) }
        let full = LayoutGrid(choices: choices, isCompact: false).tiles(width: 256).map(\.frame), rail = LayoutGrid(choices: choices, isCompact: true).tiles(width: 88).map { $0.frame.offsetBy(dx: 280 - 88 - 12, dy: 0) }
        XCTAssertEqual(frames(1), full)
        XCTAssertEqual(frames(0), rail)
        for (half, (a, b)) in zip(frames(0.5), zip(full, rail)) { XCTAssertEqual(half.midX, (a.midX + b.midX) / 2, accuracy: 0.01) }
    }

    func testASpreadIsTwoColumnsWideAndTheTilesOfARowAreEquallyTall() {
        let choices = [choice("a", span: .page), choice("b"), choice("c"), choice("d", span: .page)]
        let tiles = LayoutGrid(choices: choices, isCompact: false).tiles(width: 236)
        XCTAssertEqual(tiles.map(\.span), [1, 2, 2, 1])
        // The third would need a fifth column.
        XCTAssertEqual(tiles.map(\.row), [0, 0, 1, 1])
        XCTAssertEqual(tiles.map(\.frame.minX), [0, 60, 0, 120])
        XCTAssertEqual(tiles.map(\.frame.width), [56, 116, 116, 56])
        XCTAssertEqual(tiles[0].frame.height, tiles[1].frame.height)
        XCTAssertEqual(tiles[2].frame.minY, tiles[0].frame.maxY + 4)
        // A rail has one column, each tile in its own shape.
        let rail = LayoutGrid(choices: choices, isCompact: true).tiles(width: 90)
        XCTAssertEqual(rail.map(\.row), [0, 1, 2, 3])
        XCTAssertEqual(Set(rail.map(\.frame.minX)), [13])
        XCTAssertEqual(rail[0].frame.height, 64)
        XCTAssertEqual(rail[1].frame.height, 36)
    }
}
