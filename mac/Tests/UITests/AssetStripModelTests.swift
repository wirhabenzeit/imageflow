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

    // MARK: - The orders that a search reuses

    /// What the list has to be, made from nothing: match, sort, group.
    private func expected(_ model: AssetStripModel) -> (sections: [[String]], labels: [String?], counts: [String?], shown: [Int], sources: [String]) {
        let state = model.state, view = model.viewOptions, words = model.searchText.split(whereSeparator: \.isWhitespace)
        func isFound(_ fields: [String]) -> Bool {
            words.allSatisfy { word in fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil } }
        }
        let photos = AssetListing.sorted(state.photos.filter { model.filter(of: .photo).matches($0) && isFound([$0.title, $0.fileName, $0.caption ?? ""] + ($0.keywords ?? [])) }, by: view.photoSort)
        let texts = AssetListing.sorted(state.texts.filter { model.filter(of: .text).matches($0) && isFound([$0.title, $0.fileName, $0.excerpt]) }, by: view.textSort)
        let files = AssetListing.sorted(state.fileList.filter { model.filter(of: .file).matches($0) && isFound([$0.fileName]) })
        let shown = [photos.count, texts.count, files.count], filter = model.activeFilter
        let providers = switch model.activeTab { case .photo: state.photos.map(\.provider); case .text: state.texts.map(\.provider); case .file: state.fileList.map(\.provider) }
        let sources = AssetFilter.orderedSources(providers + filter.sources.map { Optional($0) })
        guard model.isGrouped else {
            let listed = switch model.activeTab { case .photo: photos.map(\.id); case .text: texts.map(\.id); case .file: files.map(\.id) }
            return ([listed], [nil], [nil], shown, sources)
        }
        let groups = AssetListing.groups(all: AssetListing.sorted(state.photos, by: view.photoSort), shown: photos, view: view)
        let unused = filter == .unused ? " unused" : ""
        return (groups.map { $0.photos.map(\.id) }, groups.map(\.label), groups.map { group in
            (group.photos.count == group.total ? "" : "\(group.photos.count) of ") + "\(group.total)\(unused) photo" + (group.total == 1 ? "" : "s")
        }, shown, sources)
    }

    func testAfterAnyChangesTheListIsAsOneMadeFromNothing() {
        // Always the same numbers.
        var seed: UInt64 = 795
        func random(_ bound: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % bound }
        func one<T>(_ values: [T]) -> T { values[random(values.count)] }
        let providers = ["package", "linked", "lightroom", "photos"]
        func book() -> AssetState {
            let photos = (0..<random(60)).map { index in
                PhotoAsset(id: "p\(index)", title: one(["", "Zürich \(random(20))", "Harbour \(random(20))"]), fileName: "DSC_\(random(99)).jpg", thumbnailPath: nil, originalPath: nil,
                           rating: random(6), flag: one([nil, "pick", "reject"]), usage: "", unused: random(2) == 0, aspectRatio: nil, provider: one(providers), sourceState: one([nil, "available", "offline"]),
                           keywords: one([nil, ["Café", "ferry"], ["Boat"]]), caption: one([nil, "Trip to Italy", "Trip to Málaga"]),
                           captured: random(8) == 0 ? nil : String(format: "2025-08-%02dT%02d:%02d:00", 1 + random(5), random(24), random(60)), importIndex: index)
            }
            let texts = (0..<random(8)).map { TextAsset(id: "t\($0)", title: "Trip \($0)", fileName: "\(random(30)).md", excerpt: one(["The café", "A boat"]), words: 2, originalPath: nil, usage: "", unused: random(2) == 0, provider: one(providers), importIndex: $0) }
            let files = (0..<random(6)).map { FileAsset(id: "f\($0)", fileName: one(["Track", "trip"]) + " \($0).gpx", originalPath: nil, usage: "", unused: random(2) == 0, provider: one(providers)) }
            return AssetState(photos: photos, texts: texts, files: files)
        }
        let model = AssetStripModel()
        model.apply(book())
        for step in 0..<400 {
            let change = random(16)
            switch change {
            case 0: model.apply(book())
            // The same photos, one of them now placed: in the middle of a search as well.
            case 1:
                let state = model.state
                model.apply(AssetState(photos: state.photos.enumerated().map { index, photo in
                    index != 3 ? photo : PhotoAsset(id: photo.id, title: "Ferry", fileName: photo.fileName, thumbnailPath: nil, originalPath: nil, rating: 5, flag: nil, usage: "Page 1", unused: !photo.unused, aspectRatio: nil,
                                                    provider: photo.provider, captured: photo.captured, importIndex: photo.importIndex)
                }, texts: state.texts, files: state.files))
            case 2: model.setTab(one([.photo, .photo, .text, .file]))
            case 3: model.updateView { $0.photoSort = one(AssetViewOptions.PhotoSort.allCases) }
            case 4: model.updateView { $0.textSort = one(AssetViewOptions.TextSort.allCases) }
            case 5: model.updateView { $0.grouping = one([.none, .day, .gap]) }
            case 6: model.updateView { $0.gapMinutes = one([30, 120, 600]) }
            case 7: model.isCompact = random(4) == 0
            case 8: model.setFilter(.unused)
            case 9: model.setFilter(.all)
            case 10:
                var filter = model.activeFilter
                filter.sources = [one(providers)]
                filter.minRating = random(4)
                filter.needsAttention = random(4) == 0
                model.setFilter(filter)
            case 11: model.clear()
            default: model.setSearch(one(["", "t", "tr", "tri", "trip", "TRIP mala", "zurich", "Zür", "café", "cafe", "dsc_1", "boat trip", "zzzz"]))
            }
            let now = expected(model), what = "step \(step), change \(change), “\(model.searchText)”, \(model.activeTab), \(model.viewOptions)"
            XCTAssertEqual(ids(model.sections), now.sections, what)
            XCTAssertEqual(model.sections.map(\.label), now.labels, what)
            XCTAssertEqual(model.sections.map(\.count), now.counts, what)
            XCTAssertEqual([AssetKind.photo, .text, .file].map(model.shownCount), now.shown, what)
            XCTAssertEqual(model.sources, now.sources, what)
        }
    }

    func testASearchSortsAndGroupsNothingAgain() throws {
        let model = AssetStripModel(), photos = [photo("a1"), photo("b1", day: 2, unused: true), photo("a2", day: 2)]
        model.apply(AssetState(photos: photos, texts: []))
        model.updateView { $0.grouping = .day }
        let order = try XCTUnwrap(model.photoOrder)
        for text in ["a", "a1", "zzzz", ""] { model.setSearch(text) }
        model.setFilter(.unused)
        model.setTab(.text)
        model.setSearch("b")
        model.setTab(.photo)
        model.updateView { $0.showCaptureTime = true }
        model.apply(AssetState(photos: photos, texts: [], fileTypes: ["gpx"]))
        XCTAssertTrue(model.photoOrder === order)
        model.updateView { $0.photoSort = .name }
        let byName = try XCTUnwrap(model.photoOrder)
        XCTAssertFalse(byName === order)
        model.apply(AssetState(photos: photos.reversed(), texts: []))
        XCTAssertFalse(model.photoOrder === byName)
    }

    func testAnUpdateOfTheBookWhileItIsSearched() {
        let model = AssetStripModel()
        model.apply(AssetState(photos: [photo("trip1"), photo("b"), photo("trip2", day: 2)], texts: []))
        model.updateView { $0.grouping = .day }
        for text in ["t", "tr", "tri", "trip"] { model.setSearch(text) }
        XCTAssertEqual(model.sections.map(\.count), ["1 of 2 photos", "1 photo"])
        model.apply(AssetState(photos: [photo("trip1", unused: true), photo("b"), photo("trip3"), photo("c", day: 2)], texts: []))
        XCTAssertEqual(ids(model.sections), [["trip1", "trip3"]])
        XCTAssertEqual(model.sections.map(\.count), ["2 of 3 photos"])
        guard case .photo(let first) = model.sections[0].assets[0] else { return XCTFail("no photo") }
        XCTAssertTrue(first.unused, "as the book has it now")
        model.setSearch("")
        XCTAssertEqual(ids(model.sections), [["trip1", "b", "trip3"], ["c"]])
        XCTAssertEqual(model.sections.map(\.count), ["3 photos", "1 photo"])
    }

    func testTheSelectionStaysWithWhatASearchLeaves() {
        let model = AssetStripModel(), tiles = AssetTilesModel(model)
        model.onChange = { [weak tiles] change, _ in tiles?.changed(change) }
        model.apply(AssetState(photos: [photo("trip1"), photo("b"), photo("trip2", day: 2)], texts: []))
        model.updateView { $0.grouping = .day }
        tiles.select(["trip2", "b"])
        model.setSearch("tri")
        XCTAssertEqual(tiles.selection, ["trip2"])
        model.setSearch("trip")
        model.setSearch("")
        XCTAssertEqual(tiles.selection, ["trip2"])
    }

    /// ASCII is compared byte by byte, which has to find what Foundation finds.
    func testTheSearchFindsWhatFoundationFinds() {
        let ascii = (0..<128).map { String(UnicodeScalar(UInt8($0))) }
        let fields = ascii + ["", "Trip to Italy", "DSC_0001.JPG", "aab", "Straße", "STRASSE", "Zürich", "Zu\u{308}rich", "\u{212A}elvin", "ﬁn", "İstanbul", "a\r\nb", "tri\u{301}p", "東京 trip"]
        let words = ascii + ["trip", "TRIP", "o", "ital", "jpg", "ab", "aabb", "ss", "ß", "zur", "zür", "k", "kelvin", "fi", "i", "is", "é", "tri", "東", "p"]
        for word in words where !word.contains(where: \.isWhitespace) {
            let search = AssetSearch(word)
            for field in fields {
                XCTAssertEqual(search.matches(FileAsset(id: "", fileName: field, originalPath: nil, usage: "", unused: false)), field.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                               "\(word.debugDescription) in \(field.debugDescription)")
            }
        }
    }
}
