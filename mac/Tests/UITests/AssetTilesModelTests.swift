import CoreGraphics
@testable import ImageFlowUI
import XCTest

@MainActor
final class AssetTilesModelTests: XCTestCase {
    private func photo(_ id: String, _ aspect: Double = 1, day: Int = 1) -> AssetItem {
        AssetItem(.photo(.init(aspectRatio: aspect, captured: "2024-07-0\(day)T10:00:00")), source: id, name: id, fileName: id + ".jpg", provider: .package)
    }
    private func model(_ photos: [AssetItem], grouping: AssetViewOptions.Grouping = .none) -> AssetTilesModel {
        let list = AssetStripModel(), tiles = AssetTilesModel(list)
        list.onChange = { [weak tiles] change, _ in tiles?.changed(change) }
        tiles.resize(to: CGSize(width: 300, height: 113))
        list.apply(AssetState(photos: photos, texts: [AssetItem(.text(.init(excerpt: "", words: 0)), source: "a", name: "a", fileName: "a.md", provider: .package)]))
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
            AssetItem(.photo(.init(aspectRatio: 1, captured: String(format: "%04d-01-01T10:00:00", 1000 + n / 3))), source: "p\(n)", name: "", fileName: "", provider: .package)
        }, grouping: .day)
        XCTAssertEqual(tiles.layout.runs.count, 300)
        for distance in [CGFloat(0), 20000, 1e6] {
            tiles.scroll(by: distance)
            let sight = tiles.offset...(tiles.offset + 300), wanted = tiles.layout.runs.filter { $0.x < sight.upperBound && $0.x + $0.width > sight.lowerBound }.map(\.section)
            XCTAssertTrue(Set(wanted).isSubset(of: tiles.shownRuns.map(\.section)), "at \(distance)")
            XCTAssertLessThan(tiles.shownRuns.count, 9)
        }
    }

    /// Each tile goes from its place in the one form to that in the other, whatever the two are scrolled to, and the strip can turn round anywhere.
    func testTheTilesGoBetweenTheFullStripAndTheRow() throws {
        let tiles = model((0..<60).map { photo("p\($0)", 1.5, day: 1 + $0 / 10) }, grouping: .day)
        tiles.scroll(by: 3000)
        func rest() -> [AssetKey: CGRect] { Dictionary(uniqueKeysWithValues: tiles.inSight.map { ($0.id, tiles.frame(of: $0.place).offsetBy(dx: 0, dy: tiles.list.isCompact ? 0 : 36)) }) }
        func spots() -> [AssetKey: CGRect] { Dictionary(uniqueKeysWithValues: tiles.shown.compactMap { tile in tiles.spot(of: tile).map { (tile.id, $0) } }) }
        func assertSame(_ a: [AssetKey: CGRect], _ b: [AssetKey: CGRect], _ what: String, line: UInt = #line) throws {
            XCTAssertFalse(b.isEmpty, line: line)
            for (id, b) in b {
                let a = try XCTUnwrap(a[id], what, line: line)
                for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] { XCTAssertEqual(x, y, accuracy: 0.01, what, line: line) }
            }
        }
        let full = rest(), headings = tiles.shownRuns
        XCTAssertTrue(spots().isEmpty)
        tiles.turns(1, header: 36)
        tiles.setCompact(true)
        tiles.resize(to: CGSize(width: 300, height: 71))
        try assertSame(spots(), full, "it begins where it was")
        XCTAssertFalse(tiles.shownRuns.isEmpty)
        XCTAssertTrue(Set(tiles.shownRuns.map(\.section)).isSubset(of: headings.map(\.section)))
        tiles.turns(0.4, header: 36)
        let half = spots()
        tiles.setCompact(false)
        tiles.resize(to: CGSize(width: 300, height: 113))
        try assertSame(spots(), half.filter { full[$0.key] != nil }, "no jump")
        tiles.turns(1, header: 36)
        try assertSame(spots(), full, "back")
        tiles.setCompact(true)
        tiles.resize(to: CGSize(width: 300, height: 71))
        tiles.turns(0, header: 36)
        let row = spots()
        tiles.turns(nil)
        try assertSame(row, rest(), "as the row is at rest")
        XCTAssertTrue(tiles.shownRuns.isEmpty)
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
        XCTAssertEqual(tiles.selected.map(\.source), ["b", "c", "d"])
        // Back over the tile that ⇧ keeps.
        tiles.click("a", .extends)
        XCTAssertEqual(tiles.selected.map(\.source), ["a", "b"])
        XCTAssertEqual(tiles.dragged(with: .init(.photo, "a")).map(\.id), ["a", "b"])
        XCTAssertEqual(tiles.dragged(with: .init(.photo, "c")).map(\.id), ["c"])
        tiles.list.apply(AssetState(photos: ["c", "b"].map { photo($0) }, texts: tiles.list.state.texts))
        XCTAssertEqual(tiles.selected.map(\.source), ["b"])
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
