#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowMacViews
@testable import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowUI
import XCTest

/// The panel with the photos, texts and files of a book: how it looks at each size, and what is done with an asset there, in the Inspector and in Manage Assets (mac/checks/asset-panel.mjs).
///
/// Lightroom Classic and Apple Photos are stand-ins (ImportAssetsAppTests.swift), and so is the Trash.
@MainActor
final class AssetPanelAppTests: AppTestCase {
    override class var sheets: Set<String>? { nil }

    private var lightroom: LightroomStandIn?
    private static let smallest: CGFloat = 126, usual: CGFloat = 170
    private static let long = "The very long day on which we crossed two passes, lost the map and found the shepherds again"

    override func tearDown() async throws {
        defer {
            FakePhotosLibrary.leave()
        }
        await lightroom?.quit()
        lightroom = nil
        try await super.tearDown()
    }

    // MARK: What is listed

    func testTabsSearchFilterAndOrder() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip, model = strip.model
        let photos = Set(["segla", "shore", "cottage", "light", "aurora", "island", "peaks", "hiker", "sunset"])
        XCTAssertEqual(model.activeTab, .photo)
        XCTAssertEqual(Set(strip.displayedIDs), photos)
        model.setTab(.text)
        XCTAssertEqual(Set(strip.displayedIDs), ["arrival", "notebook", "return", "heading", "plain", "long", "twice", "empty", "gone"])
        model.setTab(.file)
        XCTAssertEqual(Set(strip.displayedIDs), ["kvaenan", "notes", "track", "map", "lost"])

        // The search is for all of them, and every word has to be there, in any case and without accents.
        model.setSearch("KVÄNAN")
        XCTAssertEqual(strip.displayedIDs, [])
        model.setSearch("gpx kvaenan")
        XCTAssertEqual(strip.displayedIDs, ["kvaenan"])
        XCTAssertEqual([model.shownCount(of: .file), model.totalCount(of: .file)], [1, 5])
        model.setTab(.photo)
        XCTAssertEqual(strip.displayedIDs, [])
        XCTAssertFalse(model.emptyMessage.isEmpty)
        model.clear()
        XCTAssertEqual(Set(strip.displayedIDs), photos)
        model.setSearch("ridge walker")
        XCTAssertEqual(strip.displayedIDs, ["hiker"])
        model.setSearch("")

        // A filter is of its tab.
        model.setTab(.text)
        model.setFilter(.unused)
        XCTAssertEqual(Set(strip.displayedIDs), ["heading", "plain", "long", "twice", "empty", "gone"])
        XCTAssertEqual(strip.headerState.chips.map(\.label), ["Unused"])
        model.setTab(.photo)
        XCTAssertFalse(model.activeFilter.isActive)
        model.setTab(.text)
        XCTAssertTrue(strip.headerState.removeChip(labeled: "Unused"))
        XCTAssertEqual(strip.displayedIDs.count, 9)
        model.setFilter(.init(placement: .placed))
        XCTAssertEqual(Set(strip.displayedIDs), ["arrival", "notebook", "return"])
        model.setFilter(.all)
        var attention = AssetFilter.all
        attention.needsAttention = true
        model.setFilter(attention)
        XCTAssertEqual(strip.displayedIDs, ["gone"])
        model.setFilter(.all)

        // The order, and the groups.
        model.setTab(.photo)
        model.updateView { $0.photoSort = .name }
        XCTAssertEqual(strip.displayedIDs, ["aurora", "cottage", "hiker", "island", "light", "peaks", "segla", "shore", "sunset"].sorted { title($0, book).localizedStandardCompare(title($1, book)) == .orderedAscending })
        model.updateView { $0.photoSort = .importOrder }
        XCTAssertEqual(strip.displayedIDs, ["segla", "shore", "cottage", "light", "aurora", "island", "peaks", "hiker", "sunset"])
        model.updateView { $0.photoSort = .capture }
        let byTime = strip.displayedIDs.map { photo($0, book)?.photo?.captured ?? "9" }
        XCTAssertEqual(byTime, byTime.sorted())
        model.updateView { $0.grouping = .day }
        XCTAssertTrue(model.isGrouped)
        XCTAssertGreaterThan(model.sections.count, 0)
        XCTAssertEqual(strip.displayedIDs.map { photo($0, book)?.photo?.captured ?? "9" }, byTime, "The groups are in the order of the photos")
        for section in model.sections {
            XCTAssertNotNil(section.label)
            XCTAssertEqual(Set(section.assets.map { photo($0.source, book)?.photo?.captured?.prefix(10) }).count, 1, section.label ?? "")
        }
        model.updateView { $0.grouping = .none }
        XCTAssertEqual(model.sections.map(\.label), [nil])

        // One that is hidden is no longer selected, and Show in Assets brings back what a filter hides.
        strip.select(ids: ["segla", "shore"], chooses: true)
        XCTAssertEqual(Set(strip.selectedIDs), ["segla", "shore"])
        model.setSearch("nothing has this")
        XCTAssertTrue(book.showInAssets(.photo, "aurora"))
        XCTAssertEqual([model.searchText, strip.selectedIDs.joined()], ["", "aurora"])
    }

    func testThePanelIsExpandedCompactOrHidden() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip, bar = menus(book.bookWindow)
        layout(book)
        let height = book.canvas.frame.height + strip.frame.height
        XCTAssertEqual([book.assetsPane.mode, book.chrome.assetsVisible ? .expanded : .hidden], [.expanded, .expanded])
        XCTAssertEqual(strip.frame.height, Self.usual, accuracy: 1)
        book.assetsPane.set(.compact)
        layout(book)
        XCTAssertTrue(strip.compact)
        XCTAssertEqual(strip.frame.height, AssetStripView.compactHeight, accuracy: 1)
        XCTAssertEqual(strip.barFrame, .zero, "One row of tiles alone")
        XCTAssertEqual(strip.displayedIDs.count, 9)
        try bar.choose("View", "Hide Assets")
        try await wait(for: "no panel") { self.layout(book); return strip.isHidden }
        XCTAssertEqual(book.canvas.frame.height, height, accuracy: 1.5, "The canvas has its room")
        // It comes back as it was.
        try bar.choose("View", "Show Assets")
        try await wait(for: "the panel") { self.layout(book); return !strip.isHidden && abs(strip.frame.height - AssetStripView.compactHeight) < 1 }
        XCTAssertEqual(book.assetsPane.mode, .compact)
        book.assetsPane.set(.hidden)
        XCTAssertTrue(book.showInAssets(.text, "arrival"), "What is shown in it opens it")
        layout(book)
        XCTAssertEqual(book.assetsPane.mode, .expanded)
        XCTAssertEqual(strip.frame.height, Self.usual, accuracy: 1)
        XCTAssertGreaterThan(strip.barFrame.height, 0)
    }

    // MARK: How it looks

    func testEveryControlOfTheHeaderFits() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip
        for (width, isWide) in [(1440.0, true), (880.0, false)] {
            book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: width, height: 900), display: true)
            for (tab, isFiltered) in [(AssetKind.photo, false), (.photo, true), (.text, false), (.text, true), (.file, false), (.file, true)] {
                strip.model.setTab(tab)
                strip.model.setFilter(isFiltered ? .unused : .all)
                layout(book)
                let what = "\(tab.rawValue) at \(width)\(isFiltered ? " with a filter" : ""): "
                let expected = ["Tabs", "Search", "Filter"] + (tab == .file ? [] : ["View"]) + (tab == .text ? ["New Text"] : []) + ["Import"]
                // SwiftUI measures the header once more after it has its width.
                var controls: [AssetStripView.BarControl] = []
                try await wait(for: what + "its controls") {
                    controls = strip.barControls
                    return controls.map(\.name).filter { $0 != "Chip" } == expected && self.areApart(controls.map(\.frame)) && controls.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= strip.barFrame.width }
                }
                XCTAssertEqual(strip.headerState.chipTitles.isEmpty, !isFiltered, what)
                for control in controls {
                    XCTAssertFalse(control.isCut || control.title.replacingOccurrences(of: "Import…", with: "").hasSuffix("…"), what + control.name + " is cut: " + control.title)
                    XCTAssertFalse(control.title.isEmpty && (isWide || control.toolTip?.isEmpty != false), what + control.name + " says nothing")
                }
                strip.model.setFilter(.all)
            }
        }
    }

    func testTheTilesFollowTheEdgeAndTheCanvasKeepsItsPlace() async throws {
        let folder = try panelBook(), (document, book) = try await open(folder), canvas = book.canvas, strip = book.assetStrip
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: true)
        try await drawn(book)
        drag(to: Self.usual, book)
        let start = (tile: try XCTUnwrap(strip.tileFrames.first).height, whole: canvas.frame.height + strip.frame.height)
        XCTAssertEqual(strip.frame.height, Self.usual, accuracy: 1)
        func middle() -> [CGFloat] { let bounds = canvas.contentView.bounds; return [canvas.magnification, bounds.midX, bounds.midY] }
        // The second place is one that a drag pushes the edited sheet out of.
        for (zoom, down) in [(1.5, 200.0), (1.5, 400), (1, 0)] {
            surface(zoom: zoom, down: down, book)
            try await aligned(book)
            let before = middle(), selected = book.requested
            for extent in [220, 300, 380, 300, 180, Self.smallest, 160, Self.usual] {
                drag(to: extent, book)
                let what = "at \(extent), zoom \(zoom)", tiles = strip.tileFrames, now = middle()
                XCTAssertEqual(strip.frame.height, extent, accuracy: 1, what)
                XCTAssertEqual(try XCTUnwrap(tiles.first).height - start.tile, extent - Self.usual, accuracy: 1.5, "The tiles follow " + what)
                XCTAssertTrue(tiles.allSatisfy { abs($0.minY - tiles[0].minY) < 1 }, "One row " + what)
                XCTAssertEqual(canvas.frame.height + strip.frame.height, start.whole, accuracy: 1.5, "The canvas has the rest " + what)
                XCTAssertEqual(now[0], before[0], accuracy: 1e-6, "The zoom " + what)
                // A preview that is drawn may correct its sheet's proportions, and the next resize takes that up: 1.9 points in the check, once.
                XCTAssertEqual(now[1], before[1], accuracy: 2.5, "The middle " + what)
                XCTAssertEqual(now[2], before[2], accuracy: 2.5, "The middle " + what)
                try await aligned(book)
            }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(book.requested, selected, "A drag selects no other sheet")
        }

        // There is an end to it, and no control for the size of the tiles.
        drag(to: 2000, book)
        XCTAssertGreaterThan(strip.frame.height, 300)
        XCTAssertLessThanOrEqual(strip.frame.height, canvas.frame.height + 2, "At most half")
        drag(to: Self.smallest - 8, book)
        XCTAssertEqual(strip.frame.height, Self.smallest, accuracy: 1)
        XCTAssertFalse(strip.viewMenuItems().contains { $0.title.contains("Thumbnails") })

        // A new window has the height of the one that was arranged last, as it has the widths of its panes.
        drag(to: 260, book)
        try await close(document)
        let next = try await open(folder)
        layout(next.book)
        XCTAssertEqual(next.book.assetStrip.frame.height, 260, accuracy: 1)
    }

    /// What a divider of a split view is for VoiceOver, and the keys where Tab goes to it.
    func testTheEdgeIsASplitterThatIsMovedWithoutAPointer() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip, edge = book.assetsPane.edge
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: true)
        layout(book)
        XCTAssertEqual(edge.accessibilityRole(), .splitter)
        XCTAssertEqual(edge.accessibilityOrientation(), .horizontal)
        XCTAssertTrue(edge.isAccessibilityElement() && edge.accessibilityLabel()?.isEmpty == false)
        XCTAssertNotNil(edge.previousKeyView, "Tab comes to it")
        func now() -> (height: CGFloat, mode: PanelMode) { (strip.isHidden ? 0 : strip.frame.height, book.assetsPane.mode) }
        func value() -> Double? { (edge.accessibilityValue() as? NSNumber)?.doubleValue }
        XCTAssertEqual(try XCTUnwrap(value()), Self.usual, accuracy: 1)

        XCTAssertTrue(edge.accessibilityPerformIncrement())
        XCTAssertEqual(now().height, Self.usual + 20, accuracy: 1)
        XCTAssertEqual(edge.accessibilityValueDescription(), "\(Int(Self.usual + 20)) points high")
        edge.setAccessibilityValue(NSNumber(value: 130))
        for (height, mode) in [(Self.smallest, PanelMode.expanded), (AssetStripView.compactHeight, .compact), (0, .hidden), (0, .hidden)] {
            XCTAssertTrue(edge.accessibilityPerformDecrement())
            XCTAssertEqual(now().height, height, accuracy: 1)
            XCTAssertEqual(now().mode, mode)
            XCTAssertEqual(try XCTUnwrap(value()), height, accuracy: 1)
        }
        XCTAssertEqual(edge.accessibilityValueDescription(), "Hidden")
        func press(_ key: NSEvent.SpecialKey) throws {
            let character = String(UnicodeScalar(UInt32(key.rawValue))!)
            edge.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: book.bookWindow.windowNumber, context: nil,
                                                              characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)))
        }
        for key in [NSEvent.SpecialKey.upArrow, .upArrow, .downArrow] { try press(key) }
        XCTAssertEqual(now().mode, .compact)
        try press(.home)
        XCTAssertEqual(now().height, Self.usual, accuracy: 1)
        edge.setAccessibilityValue(NSNumber(value: 5000))
        XCTAssertEqual(now().height, try XCTUnwrap(edge.accessibilityMaxValue() as? NSNumber).doubleValue, accuracy: 2)
    }

    /// Each window its own: one that is open stays as it is, whatever another window of the same book is given.
    func testTwoWindowsOfOneBookHaveTheirOwnHeight() async throws {
        let (document, one) = try await open(panelBook()), two = try XCTUnwrap(document.makeWindow())
        two.showWindow(nil)
        try await wait(for: "the other window", within: 60) { two.allows(.newSpread) && two.assets != nil }
        drag(to: 220, one)
        drag(to: 300, two)
        two.assetStrip.model.updateView { $0.photoSort = .name }
        XCTAssertEqual([one, two].map(\.assetStrip.frame.height), [220, 300])
        // The edge that ends below the least height is no height to keep.
        drag(to: 60, two)
        XCTAssertEqual(two.assetsPane.mode, .compact)
        XCTAssertEqual([one, two].map(\.workspace.layout.assetsHeight), [220, 300])
        two.bookWindow.performClose(nil)
        try await wait(for: "one window") { document.books.count == 1 }
        XCTAssertEqual(one.assetStrip.frame.height, 220)
    }

    func testAHeightOfABetaIsTheWindowsUntilItHasItsOwn() async throws {
        let folder = try panelBook(), (document, book) = try await open(folder), id = try XCTUnwrap(book.assetStrip.model.state.book)
        XCTAssertNil(book.workspace.assetsHeight)
        try await close(document)
        preferences.set(Data(#"{"photoSort":"name","height":250}"#.utf8), "AssetStrip.view." + id)
        let (same, again) = try await open(folder)
        layout(again)
        XCTAssertEqual(again.assetStrip.frame.height, 250, accuracy: 1)
        XCTAssertNil(preferences.layout.assetsHeight, "Nobody has dragged it")
        drag(to: 200, again)
        try await close(same)
        let (_, last) = try await open(folder)
        layout(last)
        XCTAssertEqual(last.assetStrip.frame.height, 200, accuracy: 1)
    }

    func testTheCardsOfTextsAndFiles() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip
        let headlines = ["heading": "Towards Kegety", "plain": "Karakol valley.md", "long": Self.long, "twice": "Written twice", "empty": "Empty.md"]
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1440, height: 900), display: true)
        for height in [Self.smallest, Self.usual, 400] {
            drag(to: height, book)
            for tab in [AssetKind.text, .file] {
                strip.model.setTab(tab)
                let ids = strip.displayedIDs
                var seen: Set<String> = []
                for id in ids {
                    strip.select(ids: [id], chooses: true)
                    layout(book)
                    let cards = strip.cardParts, size = try XCTUnwrap(strip.tileFrames.first).size
                    for (card, parts) in cards where seen.insert(card).inserted {
                        let what = "\(card) at \(height): "
                        func text(_ name: String) -> String { parts.first { $0.name == name }?.text ?? "" }
                        XCTAssertTrue(areApart(parts.map(\.frame)), what + "\(parts)")
                        for part in parts { XCTAssertTrue(NSRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5).contains(part.frame), what + part.name + " is not inside") }
                        XCTAssertFalse(text("title").isEmpty || text("line").isEmpty, what + "a headline and a last line")
                        if card == "gone" || card == "lost" { XCTAssertTrue(parts.contains { $0.text.contains("Missing") }, what + "\(parts.map(\.text))") }
                        guard tab == .text else { continue }
                        XCTAssertTrue(parts.contains { $0.name == "edit" }, what + "the pencil")
                        if let headline = headlines[card] { XCTAssertEqual(text("title"), headline) }
                        let excerpt = text("excerpt")
                        XCTAssertFalse(!excerpt.isEmpty && excerpt.hasPrefix(text("title")), what + "its headline twice")
                        if card != "empty", headlines[card] != nil { XCTAssertTrue(excerpt.hasPrefix("We left early"), what + "goes on with: " + excerpt.prefix(60)) }
                    }
                }
                XCTAssertEqual(Set(ids).subtracting(seen), [], "Every card was seen at \(height)")
            }
        }
    }

    func testTheWheelOverThePanelStaysInIt() async throws {
        let (_, book) = try await open(panelBook()), strip = book.assetStrip, window = book.bookWindow
        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 900), display: true)
        try await drawn(book)
        // The live sheet is larger than the canvas, so that it goes on behind the panel.
        surface(zoom: 1.5, down: 200, book)
        try await aligned(book)
        for (tab, extent) in [(AssetKind.file, Self.smallest), (.file, 400), (.photo, Self.usual)] {
            strip.model.setTab(tab)
            drag(to: extent, book)
            let tiles = strip.tileFrames
            XCTAssertGreaterThan(tiles.count, 1)
            XCTAssertTrue(tiles.allSatisfy { abs($0.minY - tiles[0].minY) < 1 && $0.height > strip.frame.height - 60 }, "\(tab.rawValue): one row of whole height at \(extent)")
        }
        let panel = strip.convert(strip.bounds, to: nil), before = book.canvas.wheelTurns
        func turn(_ place: NSPoint, x: Int32 = 0, y: Int32 = 0) throws {
            let turn = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
            NSApp.sendEvent(WheelTurn(turn, at: place, in: window))
        }
        let scroll = views(window).compactMap { $0 as? NSScrollView }.first { $0.isDescendant(of: strip) }
        let displayAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        for (what, y) in [("the header", panel.maxY - 6), ("the gap below it", panel.maxY - 36), ("the tiles", panel.minY + 60), ("the edge below them", panel.minY + 3)] {
            let place = NSPoint(x: panel.midX, y: y), from = strip.scrolledBy
            let inTiles = y < panel.maxY - 37
            try turn(place, x: -60)
            if !(inTiles && displayAsleep) {
                try await wait(for: what + " scrolls the tiles sideways", within: 5) { strip.scrolledBy > from + 20 }
            } else {
                // AppKit's NSScrollView wheel animation relies on CVDisplayLink and drops events while the display sleeps.
                XCTAssertTrue(window.contentView?.hitTest(place)?.isDescendant(of: strip) == true, what + ": hit-tests inside the strip")
            }
            let there = strip.scrolledBy
            try turn(place, y: -60)
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(strip.scrolledBy, there, what + ": up and down does nothing")
            XCTAssertEqual(book.canvas.wheelTurns, before, what + ": the canvas got it")
            // The turns of one frame are added up: the next one would be lost in this.
            try turn(place, x: 1000)
            if !(inTiles && displayAsleep) {
                try await wait(for: what + ": the beginning of the tiles", within: 5) { strip.scrolledBy == 0 && (scroll?.contentView.bounds.minX ?? 0) == 0 }
            }
            XCTAssertEqual(book.canvas.wheelTurns, before, what + ": return wheel stayed off the canvas")
        }
        let canvas = book.canvas.convert(book.canvas.bounds, to: nil)
        try turn(NSPoint(x: canvas.midX, y: canvas.midY), y: -60)
        XCTAssertEqual(book.canvas.wheelTurns, before + 1, "Over the canvas it is the canvas’s")
    }

    /// Tooltips and what VoiceOver reads.
    func testNoDescriptionNamesAPlaceOfTheApp() async throws {
        let (_, book) = try await open(panelBook())
        try await wait(for: "the pictures of the photos") { book.assets?.photos.allSatisfy { $0.thumbnailPath != nil } == true }
        for tab in [AssetKind.photo, .text, .file] {
            book.assetStrip.model.setTab(tab)
            var said: [String] = []
            func look(at view: NSView) {
                said += [view.toolTip, view.accessibilityLabel(), view.accessibilityHelp(), (view as? NSImageView)?.image?.accessibilityDescription].compactMap(\.self).filter { !$0.isEmpty }
                view.subviews.forEach(look)
            }
            // SwiftUI has them only once it has drawn its views.
            try await wait(for: "what the window says of itself") {
                said = []
                self.layout(book)
                book.bookWindow.contentView.map(look)
                said += book.sidebar.sheets.descriptions
                return said.count > 20
            }
            // A file that is missing is said with the place the user gave it, in the book.
            XCTAssertEqual(said.filter { $0.range(of: #"/var/|/Users/|Caches?\b|\.png\b|^file:"#, options: .regularExpression) != nil && $0.range(of: "missing", options: .caseInsensitive) == nil }, [], tab.rawValue)
        }
    }

    // MARK: Where a photo comes from

    func testThePanelSaysWhereAPhotoComesFrom() async throws {
        let stand = try LightroomStandIn(), picked = [1, 2].map(FakePhotosLibrary.Asset.made), photos = try FakePhotosLibrary.use(picked)
        lightroom = stand
        let folder = try panelBook()
        var list = try manifest(folder)
        for number in 0..<2 {
            stand.add(number, number == 0 ? "#e0d0b0" : "#406080")
            list["lr\(number)"] = ["lightroom": ["catalog": stand.catalog, "uuid": stand.uuid(number), "name": "DSC_000\(number).ARW"]]
            list["ph\(number)"] = ["photos": ["cloud": picked[number].cloud, "name": picked[number].filename!]]
        }
        try JSONSerialization.data(withJSONObject: list).write(to: folder.appendingPathComponent("photos.json"))
        let (_, book) = try await open(folder), strip = book.assetStrip, header = strip.headerState
        try await wait(for: "the file by which the plugin finds the app") { stand.isExpected }
        try await stand.connect()
        func states(_ wanted: [SourceProvider: PictureReport.State]) async throws {
            try await wait(for: "\(wanted)", within: 60) {
                return wanted.allSatisfy { provider, state in
                    let some = book.assets?.photos.filter { $0.provider == provider } ?? []
                    return some.count == 2 && some.allSatisfy { ($0.state ?? .available) == state && $0.thumbnailPath != nil }
                }
            }
        }
        func badges(_ source: SourceProvider) async throws -> [String] {
            strip.model.setFilter(.init(sources: [source]))
            XCTAssertEqual(strip.displayedIDs.count, 2)
            layout(book)
            try await wait(for: "the tiles from " + source.rawValue) { strip.tileBadgeTexts.count == 2 && strip.tileBadgeTexts.values.allSatisfy { $0.contains("source") } }
            return strip.tileBadgeTexts.values.flatMap(\.self).filter { $0 != "source" && !$0.hasPrefix("count:") }
        }
        func offered() -> [String] {
            header.showFilter(true)
            defer { header.showFilter(false) }
            XCTAssertTrue(header.showsFilter)
            return header.filter.controlTitles()
        }

        try await states([.lightroom: .available, .photos: .available])
        let titles = offered()
        for name in ["In Book", "Lightroom Classic", "Apple Photos"] { XCTAssertTrue(titles.contains(name), name + " in " + titles.joined(separator: " | ")) }
        for source in [.lightroom, .photos] as [SourceProvider] {
            let said = try await badges(source)
            XCTAssertEqual(said, [], "No tile complains")
        }

        // Lightroom is closed, and the access to Photos taken away.
        await stand.quit()
        photos.setStatus("denied")
        try await states([.lightroom: .offline, .photos: .denied])
        for (source, words) in [(.lightroom, "Offline"), (.photos, "No access")] as [(SourceProvider, String)] {
            let said = try await badges(source)
            XCTAssertEqual(said, Array(repeating: "state:" + words, count: 2))
        }
        strip.model.setFilter(.all)
        for name in ["Lightroom Classic", "Apple Photos"] { XCTAssertTrue(offered().contains(name), name) }
    }

    // MARK: What is done with an asset

    func testNewTextRenameAndRemove() async throws {
        let folder = try panelBook(), (_, book) = try await open(folder), strip = book.assetStrip
        func texts() throws -> [String: Any] { try XCTUnwrap(project(of: folder)["texts"] as? [String: Any]) }
        let before = Set(try texts().keys)

        // The button of the header, and the name of the text.
        strip.model.setTab(.text)
        strip.onCommand?(.newText, [])
        try await press("Create", book) { $0.stringValue = "The last day.md" }
        try await wait(for: "the window of the text") { !book.textEditors.windows.isEmpty }
        try await settled(book)
        let id = try XCTUnwrap(book.textEditors.windows.first).key, file = try XCTUnwrap(place(texts()[id]))
        XCTAssertEqual(Set(try texts().keys).subtracting(before), [id])
        XCTAssertEqual(file, "texts/\(id)-The last day.md")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(file)), Data())
        XCTAssertEqual(book.editing.undoLabel, "New text")
        book.textEditors.windows[id]?.window?.performClose(nil)
        try await wait(for: "no window of the text") { book.textEditors.windows.isEmpty }
        try await listed(id, .text, book)

        // Its name, which is no step of Undo.
        strip.select(ids: [id], chooses: true)
        try choose("Rename…", book)
        try await press("Rename", book) { field in
            XCTAssertTrue(field.stringValue.hasSuffix("The last day.md"), field.stringValue)
            field.stringValue = "The first day.md"
        }
        try await settled(book)
        XCTAssertEqual(book.statusText, "Renamed to The first day.md.")
        let renamed = try XCTUnwrap(place(texts()[id]))
        XCTAssertTrue(renamed.hasSuffix("The first day.md"), renamed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(renamed).path))
        XCTAssertEqual(book.editing.undoLabel, "New text")

        // What is in no place of the book goes at once.
        strip.select(ids: [id], chooses: true)
        try choose("Remove from Book", book)
        try await wait(for: "no such text") { try texts()[id] == nil }
        XCTAssertNil(book.bookWindow.attachedSheet)
        try await settled(book)

        // What is placed is asked about, and leaves its places. Undo brings all of it back.
        let spreads = try XCTUnwrap(project(of: folder)["spreads"] as? NSArray)
        strip.model.setTab(.photo)
        strip.select(ids: ["aurora"], chooses: true)
        try choose("Remove from Book", book)
        try await press("Cancel", book, asked: "Remove “")
        XCTAssertNotNil(try manifest(folder)["aurora"])
        try choose("Remove from Book", book)
        try await press("Remove", book, asked: "Remove “")
        try await wait(for: "no such photo") { try self.manifest(folder)["aurora"] == nil }
        try await settled(book)
        XCTAssertFalse(try String(contentsOf: folder.appendingPathComponent("project.json"), encoding: .utf8).contains("\"aurora\""))
        XCTAssertEqual(book.editing.undoLabel, "Remove asset")
        book.editing.undo()
        try await settled(book)
        XCTAssertNotNil(try manifest(folder)["aurora"])
        XCTAssertEqual(try project(of: folder)["spreads"] as? NSArray, spreads)

        // To its places in the book.
        try await listed("aurora", .photo, book)
        strip.select(ids: ["aurora"], chooses: true)
        let places = try XCTUnwrap(photo("aurora", book)?.sheets)
        XCTAssertEqual(places.map(\.sheet), ["coast", "frames"])
        let menu = try XCTUnwrap(strip.contextMenu()?.items.first { $0.title == "Show Placements" }?.submenu)
        XCTAssertEqual(menu.items.map(\.title), places.map(\.label))
        try XCTUnwrap(menu.items.last as? AssetMenuItem).fire()
        try await wait(for: "the sheet with it") { book.workspace.requestedSheetID == places[1].sheet }
    }

    func testWhatWasTypedInTheInspectorIsEnteredForItsPhoto() async throws {
        let folder = try panelBook(), (_, book) = try await open(folder), asset = book.inspector.sections.asset
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: ["segla"], chooses: true)
        try await inspected("photo:segla", book)
        let field = try XCTUnwrap(asset.fields.first { $0.key == "title" })
        XCTAssertEqual(field.text, "The ridge in low sun")
        field.text = "The pier"
        book.assetStrip.select(ids: ["shore"], chooses: true)
        try await inspected("photo:shore", book)
        try await wait(for: "the title in the book") { (try self.manifest(folder)["segla"] as? [String: Any])?["title"] as? String == "The pier" }
        XCTAssertEqual((try manifest(folder)["shore"] as? [String: Any])?["title"] as? String, "The breakwater")
        XCTAssertEqual(asset.fields.first { $0.key == "title" }?.text, "The breakwater")
        XCTAssertEqual(book.editing.undoLabel, "Title updated")
        try await wait(for: "the title in the panel") { self.title("segla", book) == "The pier" }
        // Two of them have no fields in common.
        book.assetStrip.select(ids: ["shore", "segla"], chooses: true)
        try await wait(for: "the Inspector of the sheet") { asset.item == nil }
    }

    func testTheCropOfAPhotoItsReplacementAndItsPlaceInThePanel() async throws {
        let folder = try panelBook(), (_, book) = try await open(folder), coast = try index("coast", book), contents = book.inspector.sections.contents
        func box() throws -> [String: Any]? { (try spread("coast", folder)["boxes"] as? [String: Any])?["hero"] as? [String: Any] }
        try await select(coast, book)
        try await wait(for: "the photo in the Inspector") { contents.items.contains { $0.id == "hero" } }
        let hero = try XCTUnwrap(contents.items.first { $0.id == "hero" })
        var asked = 0
        try await wait(for: "the bar of the crop") {
            // A page that has just come may miss the first click.
            if asked % 50 == 0 { contents.onSelect?(hero) }
            asked += 1
            return book.editBarState.kind.rawValue == "crop" && book.editBarState.center != nil
        }
        func set(_ key: String, _ value: Double) throws {
            let control = try XCTUnwrap(book.editBar.settings.cropValues.states.first { $0.field.target.key.text == key }, key)
            XCTAssertTrue(control.commit(.number(value)), key)
        }
        try set("zoom", 2)
        try await wait(for: "the zoom in the page") { book.editBarState.zoom == 2 }
        try set("centerX", 0.4)
        try await wait(for: "the crop in the book") {
            guard let crop = (try box()?["crops"] as? [String: Any])?["opener"] as? [String: Any], let zoom = crop["zoom"] as? Double, let x = crop["centerX"] as? Double else { return false }
            return zoom == 2 && abs(x - 0.4) < 0.001
        }
        // The picker of the Inspector.
        try await wait(for: "the box in the Inspector") { book.inspector.sections.photo.onReplacePhoto != nil }
        book.inspector.sections.photo.onReplacePhoto?("cottage")
        try await wait(for: "the other photo") { try box()?["photo"] as? String == "cottage" }
        book.editBar.pressDone()
        try await wait(for: "no bar") { book.editBarState.kind == .none }
        try await settled(book)

        // Show in Assets, whatever the panel hides.
        book.assetStrip.model.setTab(.text)
        book.assetsPane.set(.hidden)
        XCTAssertTrue(book.showInAssets(.photo, "cottage"))
        XCTAssertEqual([book.assetsPane.mode.rawValue, book.assetStrip.model.activeTab.rawValue, book.assetStrip.selectedIDs.joined()], ["expanded", "photo", "cottage"])
        try await inspected("photo:cottage", book)
    }

    func testPlaceOnCurrentSpread() async throws {
        let folder = try panelBook(), (_, book) = try await open(folder)
        // A photo on its left page, which has it, and a grid on its right one, with two of its boxes filled.
        let details = try index("details", book)
        func pages() throws -> [String: Any] { try XCTUnwrap(spread("details", folder)["pages"] as? [String: Any]) }
        func held() throws -> [String] { try ((pages()["right"] as? [String: Any])?["boxes"] as? [String: Any])?.values.compactMap { ($0 as? [String: Any])?["photo"] as? String } ?? [] }
        try await select(details, book)
        book.assetStrip.model.setTab(.photo)
        book.assetStrip.select(ids: ["hiker"], chooses: true)
        let before = try pages()
        book.choosePage(.left)
        try choose("Place on Current Spread", book)
        try await wait(for: "that there is no room") { book.statusText == "There are no empty matching boxes in the spread." }
        XCTAssertEqual(try pages() as NSDictionary, before as NSDictionary)

        book.choosePage(.right)
        XCTAssertEqual(book.selectedPage, .right)
        try choose("Place on Current Spread", book)
        try await wait(for: "the photo in a box of the page") { try held().contains("hiker") }
        try await wait(for: "what was done") { book.statusText == "Placed 1 of 1 assets." }
        XCTAssertEqual(try pages()["left"] as? NSDictionary, before["left"] as? NSDictionary)
        XCTAssertEqual(book.editing.undoLabel, "Placed 1 of 1 assets")
        try await settled(book)
        book.editing.undo()
        try await wait(for: "the empty box") { try !held().contains("hiker") }
        try await settled(book)
    }

    // MARK: Manage Assets

    func testCopyIntoBookLeavesTheOriginalsAlone() async throws {
        let folder = try panelBook(), (_, book) = try await open(folder), outside = try originals(), manager = FileManager.default
        let (pier, note) = try await linked(outside, folder, book), picture = try Data(contentsOf: outside.pier)
        // Its editor asks first, for the original is the user's own file.
        book.assetOperations.editText(note)
        try await press("Edit Original", book)
        try await wait(for: "the editor") { book.textEditors.windows[note] != nil }
        let editor = try XCTUnwrap(book.textEditors.windows[note])
        func type(_ words: String) {
            let view = editor.textView
            view.insertText(words, replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
            view.endUndoStep()
        }
        let undo = book.editing.undoLabel, model = try await manage(book), window = try XCTUnwrap(book.assetManager?.window)
        func item(_ key: AssetKey) -> AssetItem? { model.items.first { $0.id == key } }
        func copy() throws {
            let choice = try XCTUnwrap(model.buttons.first { $0.title == "Copy All 2 into Book…" }, model.buttons.map(\.title).joined(separator: ", "))
            model.run(choice)
        }
        try await wait(for: "the assets") { item(AssetKey(.photo, pier))?.provider == .linked && item(AssetKey(.text, note))?.provider == .linked }

        // An original that is away is said before anything is asked, with the others to go on with.
        let away = try trash().appendingPathComponent("pier.jpg")
        try manager.moveItem(at: outside.pier, to: away)
        try await wait(for: "the photo is missing") { item(AssetKey(.photo, pier))?.state == .missing }
        try copy()
        try await wait(for: "what cannot be read") { window.attachedSheet?.sheetState(UnreachableCopiesState.self) != nil }
        let unreachable = try XCTUnwrap(window.attachedSheet?.sheetState(UnreachableCopiesState.self)), texts = unreachable.texts
        XCTAssertTrue(texts[0].hasPrefix("1 of 2 originals") && texts.contains("pier.jpg") && texts.contains { $0.hasSuffix("/outside") }, texts.joined(separator: "|"))
        XCTAssertTrue(unreachable.press(title: "Copy List"))
        XCTAssertTrue(record.copied.last?.hasSuffix("/outside\n\tpier.jpg") == true, record.copied.last ?? "nothing")
        XCTAssertTrue(unreachable.press(title: "Copy the Other One…"))
        try await press("Cancel", book, asked: "“Note.md” into the book?", on: window)
        XCTAssertEqual([item(AssetKey(.photo, pier))?.provider, item(AssetKey(.text, note))?.provider], [.linked, .linked])

        try manager.moveItem(at: away, to: outside.pier)
        try await wait(for: "the photo is back") { item(AssetKey(.photo, pier))?.state == .available }
        try copy()
        try await wait(for: "the question") { self.labels(window.attachedSheet).contains { $0.contains("into the book?") } }
        // What is typed last is in the copy and in the original, and the editor goes on with the copy.
        type("Typed late.")
        try await press("Copy into Book", book, on: window)
        try await wait(for: "copies of all", within: 60) { !model.items.isEmpty && model.items.allSatisfy { $0.provider == .package } }
        try await settled(book)
        let copied = try XCTUnwrap(place(manifest(folder)[pier]))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(copied)), picture)
        XCTAssertEqual(try Data(contentsOf: outside.pier), picture)
        XCTAssertEqual(book.editing.undoLabel, undo, "It is no step of Undo")
        let own = folder.appendingPathComponent(try XCTUnwrap(place((project(of: folder)["texts"] as? [String: Any])?[note]))), words = "We left ==early==.\nTyped late."
        XCTAssertEqual(try [own, outside.note].map { try String(contentsOf: $0, encoding: .utf8) }, [words, words])
        try await wait(for: "the editor on the copy") { editor.model.linkedPath == nil && editor.textView.string == words && editor.model.status == .saved }
        type(" And more.")
        try await wait(for: "the copy") { try String(contentsOf: own, encoding: .utf8) == words + " And more." }
        XCTAssertEqual(try String(contentsOf: outside.note, encoding: .utf8), words)
        editor.window?.performClose(nil)
        try await wait(for: "no editor") { book.textEditors.windows.isEmpty }
        window.performClose(nil)
    }

    func testAFileThatNothingUsesGoesToTheTrash() async throws {
        let folder = try panelBook(), trash = self.folder.appendingPathComponent("trash"), old = "photos/ph-0123abcd-012-Old.jpg"
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        record.trash.withLock { $0 = trash }
        // What an import that was undone long ago has left.
        try Data("a photo of long ago".utf8).write(to: folder.appendingPathComponent(old))
        let (_, book) = try await open(folder), outside = try originals()
        book.assetOperations.importFiles(paths: [outside.pier.path], mode: .copy)
        try await settled(book)
        let pier = try XCTUnwrap(manifest(folder).first { ($0.value as? [String: Any])?["path"].map { "\($0)".hasSuffix("pier.jpg") } == true || ($0.value as? String)?.hasSuffix("pier.jpg") == true }?.key)
        let file = try XCTUnwrap(place(manifest(folder)[pier])), model = try await manage(book), window = try XCTUnwrap(book.assetManager?.window)
        try await wait(for: "the photo in the list") { model.items.contains { $0.id == AssetKey(.photo, pier) } }
        model.selection = [AssetKey(.photo, pier)]
        model.run(try XCTUnwrap(model.menu(for: model.selection).joined().first { $0.title == "Remove from Book" }))
        try await wait(for: "no such photo") { try self.manifest(folder)[pier] == nil }
        try await settled(book)
        // Undo needs the file of the photo that was just removed: it is not offered.
        try await wait(for: "the files that nothing uses") { !model.unusedFiles.isEmpty }
        XCTAssertEqual(model.unusedFiles.map(\.id), [old])
        // Nothing is chosen for the user.
        XCTAssertEqual(model.chosenFiles, [])
        model.trash()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
        model.chosenFiles = [old]
        model.trash()
        try await wait(for: "the file in the Trash") { try !FileManager.default.contentsOfDirectory(atPath: trash.path).isEmpty }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), ["ph-0123abcd-012-Old.jpg"])
        try await wait(for: "what was done") { book.statusText == "Moved 1 file to the Trash." }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(old).path))
        book.editing.undo()
        try await settled(book)
        XCTAssertEqual(try place(manifest(folder)[pier]), file)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(file)), try Data(contentsOf: outside.pier))
        window.performClose(nil)
    }
}

@MainActor
private extension AssetPanelAppTests {
    /// The starter with texts whose first line is their name, in each of the ways to say it, and files of each kind; one of each is missing.
    func panelBook() throws -> URL {
        let body = Array(repeating: "We left early and drove along the lake for hours, stopping whenever the light changed.", count: 12).joined(separator: " ")
        let texts = [("heading", "Kegety.md", "# Towards Kegety\n\n" + body), ("plain", "Karakol valley.md", "Karakol valley\n\n" + body), ("long", "Day 14.md", "# \(Self.long)\n\n" + body),
                     ("twice", "Twice.md", "---\ntitle: Written twice\n---\n\nWritten twice\n\n" + body), ("empty", "Empty.md", "")]
        let files = [("notes", "notes.txt", "Some notes"), ("track", "Day 14 from Bishkek over the Kegety pass to Issyk-Kul, recorded by the bicycle computer.gpx", "<gpx/>")]
        let folder = try starterBook("Panel") { project in
            func add(_ list: String, _ more: [(String, String)]) { project[list] = (project[list] as? [String: Any] ?? [:]).merging(more.map { ($0.0, list + "/" + $0.1) }) { $1 } }
            add("texts", texts.map { ($0.0, $0.1) } + [("gone", "Gone.md")])
            add("files", files.map { ($0.0, $0.1) } + [("map", "map.jpg"), ("lost", "lost.gpx")])
        }
        for (list, some) in [("texts", texts), ("files", files)] { for (_, name, words) in some { try Data(words.utf8).write(to: folder.appendingPathComponent(list + "/" + name)) } }
        try FileManager.default.copyItem(at: folder.appendingPathComponent("photos/segla.jpg"), to: folder.appendingPathComponent("files/map.jpg"))
        return folder
    }
    func originals() throws -> (pier: URL, note: URL) {
        let place = folder.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let (pier, note) = (place.appendingPathComponent("pier.jpg"), place.appendingPathComponent("Note.md"))
        try TestPicture.data("#5a7d2b", width: 900, height: 600).write(to: pier)
        try Data("We left ==early==.\n".utf8).write(to: note)
        return (pier, note)
    }
    /// Links them in the book, and says as what.
    func linked(_ files: (pier: URL, note: URL), _ folder: URL, _ book: BookWindowController) async throws -> (pier: String, note: String) {
        book.assetOperations.importFiles(paths: [files.pier.path, files.note.path], mode: .link)
        try await settled(book)
        XCTAssertEqual(book.editing.refusals.count, 0, book.editing.refusals.words)
        let texts = try XCTUnwrap(project(of: folder)["texts"] as? [String: Any])
        return (try XCTUnwrap(manifest(folder).first { place($0.value) == files.pier.lastPathComponent }?.key), try XCTUnwrap(texts.first { place($0.value) == files.note.lastPathComponent }?.key))
    }
    func manifest(_ folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("photos.json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    // MARK: The window

    func layout(_ book: BookWindowController) { book.bookWindow.contentView?.layoutSubtreeIfNeeded() }
    func index(_ sheet: String, _ book: BookWindowController) throws -> Int { try XCTUnwrap(book.workspace.sheets?.ids.firstIndex(of: sheet)) }
    func spread(_ id: String, _ folder: URL) throws -> [String: Any] { try XCTUnwrap((project(of: folder)["spreads"] as? [[String: Any]])?.first { $0["id"] as? String == id }) }
    func photo(_ id: String, _ book: BookWindowController) -> AssetItem? { book.assets?[AssetKey(.photo, id)] }
    func title(_ id: String, _ book: BookWindowController) -> String { photo(id, book)?.name ?? "" }

    /// As the pointer does, which lets go there.
    func drag(to extent: CGFloat, _ book: BookWindowController) {
        let column = book.canvasColumn.convert(NSPoint(x: book.canvasColumn.bounds.midX, y: 0), to: nil), place = NSPoint(x: column.x, y: column.y + extent)
        for type in [NSEvent.EventType.leftMouseDragged, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: book.bookWindow.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return XCTFail("No event") }
            if type == .leftMouseUp { book.assetsPane.edge.mouseUp(with: event) } else { book.assetsPane.edge.mouseDragged(with: event) }
        }
        layout(book)
    }
    func surface(zoom: Double, down: Double, _ book: BookWindowController) {
        let canvas = book.canvas, clip = canvas.contentView
        canvas.magnify(by: zoom / canvas.magnification - 1, atWindowPoint: canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil))
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: down)).origin)
        canvas.reflectScrolledClipView(clip)
    }
    /// The live sheet lies on its place in the canvas.
    func aligned(_ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: "the live sheet on its place", within: 60, line: line) {
            guard book.editorShowsSheet, let frame = book.editorContainer?.frame else { return false }
            let place = book.expectedEditorFrame(for: book.requested)
            return abs(frame.minX - place.minX) <= 1 && abs(frame.minY - place.minY) <= 1 && abs(frame.width - place.width) <= 1 && abs(frame.height - place.height) <= 1
        }
    }
    func drawn(_ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: "the previews", within: 90, line: line) { book.previewTask == nil && !book.canvas.document.sheets.isEmpty && book.canvas.document.sheets.allSatisfy(\.isReadable) }
    }
    func select(_ sheet: Int, _ book: BookWindowController, line: UInt = #line) async throws {
        // Before the canvas has its first sheets there is no place to open one in, and the selection would go back.
        try await wait(for: "the sheets in the canvas", line: line) { book.canvas.document.sheetFrames.indices.contains(sheet) }
        book.select(sheet)
        try await wait(for: "sheet \(sheet) in the editor", within: 60, line: line) { book.editorShowsSheet && book.active == sheet && book.pending == nil }
    }
    /// The window has the book as it is, and so has the disk.
    func settled(_ book: BookWindowController, line: UInt = #line) async throws {
        await book.editing.whenDone()
        try await wait(for: "the book saved and shown", line: line) {
            let isSaved = await !book.editing.session.current.hasUnsavedEdits
            return isSaved && !book.previews.hasChangesToDraw
        }
    }
    func listed(_ id: String, _ kind: AssetKind, _ book: BookWindowController, line: UInt = #line) async throws {
        try await wait(for: id + " in the panel", line: line) {
            return book.assetStrip.model.state[AssetKey(kind, id)] != nil
        }
    }
    func inspected(_ key: String, _ book: BookWindowController, line: UInt = #line) async throws {
        let sections = book.inspector.sections
        try await wait(for: "the Inspector of " + key, line: line) { sections.isAssetSelected && sections.asset.item?.id.text == key }
    }
    func manage(_ book: BookWindowController) async throws -> ManageAssetsModel {
        book.manageAssets()
        let window = try XCTUnwrap(book.assetManager)
        try await wait(for: "Manage Assets") { window.window?.isVisible == true && !window.model.items.isEmpty }
        return window.model
    }

    // MARK: Menus and questions

    /// From the context menu of what is selected.
    func choose(_ title: String, _ book: BookWindowController, line: UInt = #line) throws {
        let items = book.assetStrip.contextMenu()?.items ?? []
        let item = try XCTUnwrap(items.first { $0.title == title } as? AssetMenuItem, title + " is not among: " + items.map(\.title).joined(separator: ", "), line: line)
        XCTAssertTrue(item.isEnabled, title, line: line)
        item.fire()
    }
    func views(_ window: NSWindow?) -> [NSView] {
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        return window?.contentView.map(all) ?? []
    }
    func labels(_ window: NSWindow?) -> [String] { views(window).compactMap { ($0 as? NSTextField)?.stringValue } }
    /// Waits for the question on the window that has this button, and these words; fills its field in, and presses the button.
    func press(_ title: String, _ book: BookWindowController, asked words: String = "", on window: NSWindow? = nil, line: UInt = #line, fill: (NSTextField) -> Void = { _ in }) async throws {
        let window = window ?? book.bookWindow
        func button() -> NSButton? { views(window.attachedSheet).lazy.compactMap { $0 as? NSButton }.first { $0.title == title } }
        try await wait(for: "the question with " + title, line: line) { button() != nil && (words.isEmpty || self.labels(window.attachedSheet).contains { $0.contains(words) }) }
        let sheet = window.attachedSheet
        if let field = views(sheet).first(where: { $0.accessibilityIdentifier() == "assets.nameField" }) as? NSTextField { fill(field) }
        button()?.performClick(nil)
        try await wait(for: "no question", line: line) { window.attachedSheet !== sheet }
        await book.editing.whenDone()
    }
    func areApart(_ frames: [NSRect]) -> Bool {
        frames.indices.allSatisfy { one in frames[(one + 1)...].allSatisfy { let both = $0.intersection(frames[one]); return both.isNull || both.width <= 0.5 || both.height <= 0.5 } }
    }
}

/// A turn of the wheel in a window, as `TestWheel` of the app has it: only the window server says where one is that it did not deliver itself.
private final class WheelTurn: NSEvent {
    private var turn: NSEvent!, place = NSPoint.zero, inside: NSWindow!

    convenience init(_ turn: NSEvent, at place: NSPoint, in window: NSWindow) {
        self.init()
        (self.turn, self.place, inside) = (turn, place, window)
    }
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { inside }
    override var windowNumber: Int { inside.windowNumber }
    override var locationInWindow: NSPoint { place }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var phase: NSEvent.Phase { [] }
    override var momentumPhase: NSEvent.Phase { [] }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var scrollingDeltaX: CGFloat { turn.scrollingDeltaX }
    override var scrollingDeltaY: CGFloat { turn.scrollingDeltaY }
    override var deltaX: CGFloat { turn.deltaX }
    override var deltaY: CGFloat { turn.deltaY }
    override var cgEvent: CGEvent? { turn.cgEvent }
}
#endif
