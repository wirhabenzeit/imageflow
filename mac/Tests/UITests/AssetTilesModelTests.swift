import CoreGraphics
@testable import ImageFlowUI
import XCTest

@MainActor
final class AssetTilesModelTests: XCTestCase {
    private func photo(_ id: String, _ aspect: Double = 1, day: Int = 1) -> PhotoAsset {
        PhotoAsset(id: id, title: id, fileName: id + ".jpg", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: true, aspectRatio: aspect, captured: "2024-07-0\(day)T10:00:00")
    }
    private func model(_ photos: [PhotoAsset], grouping: AssetViewOptions.Grouping = .none) -> AssetTilesModel {
        let list = AssetStripModel(), tiles = AssetTilesModel(list)
        list.onChange = { [weak tiles] change, _ in tiles?.changed(change) }
        tiles.resize(to: CGSize(width: 300, height: 113))
        list.apply(AssetState(photos: photos, texts: [TextAsset(id: "a", title: "a", fileName: "a.md", excerpt: "", words: 0, originalPath: nil, usage: "", unused: true)]))
        list.updateView { $0.grouping = grouping }
        return tiles
    }

    func testAPhotoHasTheShapeOfItsPictureWithinBounds() {
        let layout = model([photo("a", 1.5), photo("tall", 0.2), photo("wide", 9)]).layout
        XCTAssertEqual(layout.tileHeight, 100)
        XCTAssertEqual(layout.tiles.map(\.width), [150, 80, 220])
        XCTAssertEqual(layout.tiles.map(\.x), [12, 172, 262])
        XCTAssertEqual(layout.width, 494)
        XCTAssertEqual(layout.tiles(in: 0...12), 0..<0)
        XCTAssertEqual(layout.tiles(in: 100...200), 0..<2)
        XCTAssertEqual(layout.tiles(in: 162...172), 1..<1, "the gap")
        XCTAssertEqual(layout.tile(at: CGPoint(x: 300, y: 50)), 2)
        XCTAssertNil(layout.tile(at: CGPoint(x: 300, y: 101)))
    }

    func testAnEmptyListHasNoTiles() {
        let tiles = model([])
        XCTAssertEqual(tiles.layout.tiles, [])
        XCTAssertNil(tiles.centreID)
        tiles.move(.by(1), extending: false)
        tiles.clickBeside()
        tiles.holdCentre()
        tiles.resize(to: CGSize(width: 200, height: 200))
        XCTAssertEqual(tiles.offset, 0)
    }

    func testGroupsHaveHeadingsAndLieApart() {
        let layout = model([photo("a"), photo("b"), photo("c", day: 2)], grouping: .day).layout
        XCTAssertEqual([layout.top, layout.tileHeight], [18, 82])
        XCTAssertEqual(layout.runs.map(\.x), [12, 218], "174 of tiles, 8 after them and 24 before the next")
        XCTAssertEqual(layout.runs.map(\.width), [174, 82])
        XCTAssertEqual(layout.tiles.count, 3)
    }

    func testOnlyTheHeadingsInSightAreMade() {
        let tiles = model((0..<900).map { n in
            PhotoAsset(id: "p\(n)", title: "", fileName: "", thumbnailPath: nil, originalPath: nil, rating: nil, flag: nil, usage: "", unused: true, aspectRatio: 1, captured: String(format: "%04d-01-01T10:00:00", 1000 + n / 3))
        }, grouping: .day)
        XCTAssertEqual(tiles.layout.runs.count, 300)
        for distance in [CGFloat(0), 20000, 1e6] {
            tiles.scroll(by: distance)
            let sight = tiles.offset...(tiles.offset + 300), wanted = tiles.layout.runs.filter { $0.x < sight.upperBound && $0.x + $0.width > sight.lowerBound }.map(\.section)
            XCTAssertTrue(Set(wanted).isSubset(of: tiles.shownRuns.map(\.section)), "at \(distance)")
            XCTAssertLessThan(tiles.shownRuns.count, 9)
        }
    }

    func testAScrollerThatIsAlwaysShownHasItsRoom() {
        let tiles = model([photo("a")])
        tiles.resize(to: CGSize(width: 300, height: 113), scroller: 17)
        XCTAssertEqual(tiles.layout.tileHeight, 96)
        tiles.setCompact(true)
        XCTAssertEqual([tiles.layout.top, tiles.layout.tileHeight], [4, 92])
        tiles.resize(to: CGSize(width: 300, height: 113))
        XCTAssertEqual(tiles.layout.tileHeight, 105)
    }

    func testTheSelectionStaysWithWhatIsListedAndNotWithAnotherTab() {
        let tiles = model(["a", "b", "c", "d"].map { photo($0) })
        tiles.click("b")
        tiles.click("d", .extends)
        XCTAssertEqual(tiles.selected.map(\.id), ["b", "c", "d"])
        // Back over the tile that ⇧ keeps.
        tiles.click("a", .extends)
        XCTAssertEqual(tiles.selected.map(\.id), ["a", "b"])
        XCTAssertEqual(tiles.dragged(with: .init(.photo, "a")).map(\.id), ["a", "b"])
        XCTAssertEqual(tiles.dragged(with: .init(.photo, "c")).map(\.id), ["c"])
        tiles.list.apply(AssetState(photos: ["c", "b"].map { photo($0) }, texts: tiles.list.state.texts))
        XCTAssertEqual(tiles.selected.map(\.id), ["b"])
        tiles.click("b")
        tiles.list.apply(AssetState(photos: [photo("a")], texts: tiles.list.state.texts))
        tiles.click("a")
        // The text has the same ID.
        tiles.list.setTab(.text)
        XCTAssertEqual(tiles.selected.count, 0)
        XCTAssertEqual(tiles.shown.map(\.id), [.init(.text, "a")])
    }

    func testADraggedTileIsReadAgain() {
        let item = AssetDragItem(.init(.photo, "ph:1"))
        XCTAssertEqual(AssetDragItem(text: item.text)?.id, item.id)
        XCTAssertNil(AssetDragItem(text: "movie:1"))
        XCTAssertNil(AssetDragItem(text: "photo"))
    }
}
