import Foundation
@testable import ImageFlowUI
import XCTest

@MainActor
final class AssetStripModelTests: XCTestCase {
    private func photo(_ id: String, day: Int = 1, unused: Bool = false, provider: String = "package", marks: [String] = [], rating: Int? = nil) -> PhotoAsset {
        PhotoAsset(id: id, title: id, fileName: id + ".jpg", thumbnailPath: nil, originalPath: nil, rating: rating, flag: nil, usage: "", unused: unused, aspectRatio: nil,
                   provider: provider, properties: marks, captured: "2025-08-0\(day)T10:00:00")
    }
    private func ids(_ sections: [AssetStripModel.Section]) -> [[String]] { sections.map { $0.assets.map(\.id) } }

    func testEachChangeTellsWhatTheViewHasToDoAndWhatWasListedBefore() {
        let model = AssetStripModel()
        var told: [(AssetStripModel.Change, [[String]])] = []
        model.onChange = { [unowned self] in told.append(($0, ids($1))) }
        func last(_ change: AssetStripModel.Change, _ before: [[String]], _ now: [[String]], line: UInt = #line) {
            XCTAssertEqual(told.count, 1, line: line)
            XCTAssertEqual(told.last?.0, change, line: line)
            XCTAssertEqual(told.last?.1, before, line: line)
            XCTAssertEqual(ids(model.sections), now, line: line)
            told = []
        }
        model.apply(AssetState(photos: [photo("a"), photo("b", unused: true)], texts: []))
        last(.list, [], [["a", "b"]])
        model.apply(AssetState(photos: [photo("a", unused: true), photo("b", unused: true)], texts: []))
        last(.looks, [["a", "b"]], [["a", "b"]])
        model.updateView { $0.showCaptureTime = true }
        last(.looks, [["a", "b"]], [["a", "b"]])
        model.setSearch("b")
        last(.list, [["a", "b"]], [["b"]])
        model.setTab(.text)
        last(.tab, [["b"]], [[]])
        XCTAssertEqual(model.emptyMessage, "No texts match “b”")
        XCTAssertEqual(model.clearTitle, "Clear Search")
        model.clear()
        last(.list, [[]], [[]])
        XCTAssertEqual(model.emptyMessage, "No text clips")
        XCTAssertNil(model.clearTitle)
        // What is so already changes nothing.
        model.setTab(.text)
        model.setFilter(.all)
        model.setSearch("")
        XCTAssertTrue(told.isEmpty)
    }

    func testGroupsCountWhatTheFilterHidesAndARailHasNone() {
        let model = AssetStripModel()
        model.apply(AssetState(photos: [photo("a", unused: true), photo("b"), photo("c", day: 2, unused: true)], texts: []))
        model.updateView { $0.grouping = .day }
        XCTAssertEqual(model.sections.map(\.count), ["2 photos", "1 photo"])
        model.setFilter(.unused)
        XCTAssertEqual(model.sections.map(\.count), ["1 of 2 unused photos", "1 unused photo"])
        model.isCompact = true
        XCTAssertEqual(ids(model.sections), [["a", "c"]])
        XCTAssertNil(model.sections[0].label)
    }

    func testEachBookHasItsOwnViewSettings() {
        let books = ["first", "second"].map { $0 + "-" + UUID().uuidString }
        defer { for book in books { UserDefaults.standard.removeObject(forKey: "AssetStrip.view." + book) } }
        let model = AssetStripModel()
        model.apply(AssetState(photos: [], texts: [], book: books[0]))
        model.updateView { $0.photoSort = .name }
        model.setHeight(300, isOver: true)
        model.viewOptionsBefore = { var options = AssetViewOptions(); options.height = 200; return options }
        model.apply(AssetState(photos: [], texts: [], book: books[1]))
        XCTAssertEqual(model.viewOptions.height, 200, "as in the Electron app")
        model.apply(AssetState(photos: [], texts: [], book: books[0]))
        XCTAssertEqual(model.viewOptions.height, 300)
        XCTAssertEqual(model.viewOptions.photoSort, .name)
    }

    func testTheLastFileTakesItsTabWithIt() {
        let model = AssetStripModel()
        model.apply(AssetState(photos: [photo("a")], texts: [], files: [FileAsset(id: "f", fileName: "f", originalPath: nil, usage: "", unused: true)]))
        model.setTab(.file)
        XCTAssertEqual(model.visibleCount, 1)
        model.apply(AssetState(photos: [photo("a")], texts: []))
        XCTAssertEqual(model.activeTab, .photo)
        XCTAssertEqual(ids(model.sections), [["a"]])
    }

    func testTheFilterPopoverActsOnTheListAndKeepsItsButtonsWhileItIsOpen() {
        let model = AssetStripModel(), header = AssetHeaderState(model), filter = header.filter
        model.apply(AssetState(photos: [photo("a"), photo("b", provider: "lightroom", marks: ["stars"], rating: 4)], texts: []))
        header.showFilter(true)
        XCTAssertTrue(filter.showsRating && !filter.showsFlag)
        XCTAssertTrue(filter.choose(titled: "Lightroom Classic"))
        XCTAssertEqual(ids(model.sections), [["b"]])
        // The photo of Lightroom is gone, and with the filter off nothing asks for its source any more.
        model.apply(AssetState(photos: [photo("a")], texts: []))
        XCTAssertTrue(filter.choose(titled: "✓ Lightroom Classic"))
        XCTAssertEqual(model.sources, ["package"])
        XCTAssertTrue(filter.controlTitles().contains("Lightroom Classic"))
        XCTAssertEqual(filter.controlTitles().last, "[Clear Filters]")
        header.showFilter(false)
        header.showFilter(true)
        XCTAssertFalse(filter.controlTitles().contains("Lightroom Classic"))
    }
}
