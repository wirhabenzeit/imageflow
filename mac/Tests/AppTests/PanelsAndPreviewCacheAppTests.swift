#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowBookCore
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// A test of a book whose sheets are drawn: what the tests of panels, presentations, exports and templates have in common.
@MainActor
class DrawnBookTestCase: AppTestCase {
    static let sites = "network: [mapOrigin, elevationOrigin],"

    /// A copy of the starter book whose template declares no sites. ImageFlow asks about a template that somebody changed and that wants to reach some, and a window with that question does not close.
    /// `change`: of `template/index.tsx`.
    func bookWithoutSites(_ name: String = "Book", change: (inout String) throws -> Void = { _ in }) throws -> URL {
        let book = try starterBook(name)
        try edit("template/index.tsx", of: book) {
            try replace(Self.sites, with: "", in: &$0)
            try change(&$0)
        }
        return book
    }
    func edit(_ path: String, of book: URL, _ change: (inout String) throws -> Void) throws {
        let file = book.appendingPathComponent(path)
        var text = try String(contentsOf: file, encoding: .utf8)
        try change(&text)
        try Data(text.utf8).write(to: file)
    }
    func replace(_ old: String, with new: String, in text: inout String, file: StaticString = #filePath, line: UInt = #line) throws {
        let range = try XCTUnwrap(text.range(of: old), "The starter has no " + old, file: file, line: line)
        text.replaceSubrange(range, with: new)
    }
    /// Changes `project.json` as another program does.
    func editProject(of book: URL, _ change: (inout [String: Any]) throws -> Void) throws {
        var project = try project(of: book)
        try change(&project)
        try JSONSerialization.data(withJSONObject: project, options: .prettyPrinted).write(to: book.appendingPathComponent("project.json"))
    }
    func swapSpreads(_ one: Int, _ other: Int, of book: URL) throws {
        try editProject(of: book) { project in
            var spreads = try XCTUnwrap(project["spreads"] as? [Any])
            spreads.swapAt(one, other)
            project["spreads"] = spreads
        }
    }

    /// Leaves the book only a few of its spreads: a PDF of all of them takes a minute or more.
    func shorten(_ book: URL) throws {
        let kept = ["title", "contents", "coast", "notebook", "closing"]
        try editProject(of: book) { project in
            var spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
            spreads.removeAll { !kept.contains($0["id"] as? String ?? "") }
            XCTAssertEqual(spreads.count, kept.count)
            project["spreads"] = spreads
        }
    }

    /// The live editor shows the sheet that is selected.
    func isLive(_ book: BookWindowController) -> Bool { book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 }
    /// Every sheet has a picture of the book as it is now, and nothing is being drawn.
    func isDrawn(_ book: BookWindowController) -> Bool {
        book.previewTask == nil && !book.previews.hasChangesToDraw && book.workspace.dirtyIDs.isEmpty && !book.canvas.document.sheets.isEmpty && book.canvas.document.sheets.allSatisfy(\.isReadable)
    }
    func drawn(_ book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(for: "the live sheet and all previews", within: 120, file: file, line: line) { isLive(book) && isDrawn(book) }
    }
    func ids(_ book: BookWindowController) -> [String] { book.workspace.sheets?.ids ?? [] }
    /// Selects a sheet as a click in the sidebar does, and waits until the Inspector is about it.
    func select(_ id: String, in book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws {
        let index = try XCTUnwrap(ids(book).firstIndex(of: id), "No sheet " + id, file: file, line: line)
        book.choose(index)
        try await wait(for: "the Inspector of " + id, within: 60, file: file, line: line) {
            book.requested == index && isLive(book) && book.inspector.layoutPicker.state.spreadId == id && book.inspector.sections.parameters.state.spreadId == id && !book.inspector.sections.parameters.state.isHeld
        }
    }
    /// Which file the preview of each sheet is. A preview that is taken from the cache is the same file as there; one that is drawn is another.
    func previewFiles(_ book: BookWindowController) throws -> [String: Int] {
        try Dictionary(uniqueKeysWithValues: ids(book).enumerated().map { index, id in
            (id, try XCTUnwrap(FileManager.default.attributesOfItem(atPath: book.previewFile(index).path)[.systemFileNumber] as? Int))
        })
    }
}

/// The side panes, Focus Mode, the layout picker and the settings of the Inspector, the edits of the sidebar, and the previews that are kept for the next time (mac/checks/swift-panels.mjs).
@MainActor
final class PanelsAndPreviewCacheAppTests: DrawnBookTestCase {
    /// A setting of several kinds for the chapter opener, some of them in groups that have a condition.
    private static let opener = "label: 'Chapter opener',\n      parameters: {"
    private static let openerWithSettings = """
    label: 'Chapter opener',
          controls: ['heading', 'eyebrow', 'mode', { group: 'Rich', description: 'Only for a rich opener', when: { mode: 'rich' }, controls: [
            'opened', 'season', { parameter: 'track', description: 'Below the control' }, 'tint', { group: 'Steps', when: { lined: true }, controls: ['steps'] }, 'lined', 'stops'] }],
          parameters: {
            mode: p.enum({ label: 'Mode', default: 'plain', options: { plain: 'Plain', rich: 'Rich' }, description: 'About the mode' }),
            opened: p.date({ label: 'Opened', default: '2024-02-01', min: '2020-01-01', max: '2030-12-31' }),
            season: p.date({ label: 'Season', default: '2024-03-01', precision: 'month' }),
            track: p.file({ label: 'Track', accept: ['.gpx'] }),
            tint: p.color({ label: 'Tint', default: '#aa3322' }),
            steps: p.integer({ label: 'Steps', default: 2, min: 0, max: 9, unit: 'km' }),
            lined: p.boolean({ label: 'Lined', default: false }),
            stops: p.list({ label: 'Stops', max: 3, item: { name: p.string({ label: 'Name', default: '' }), days: p.integer({ label: 'Days', default: 1, min: 0, max: 9 }), colour: p.color({ label: 'Colour', default: '#336699' }) } }),
            unlisted: p.string({ label: 'Unlisted', default: '' }),
    """

    private func showAll(_ book: BookWindowController) {
        book.sidebar.setMode(.expanded)
        book.inspector.setMode(.expanded)
        book.assetsPane.set(.expanded)
    }
    private func modes(_ book: BookWindowController) -> [PanelMode] { [book.sidebar.mode, book.assetsPane.mode, book.inspector.mode] }

    // MARK: The panes

    func testTheSidePanesKeepTheirWidthsThroughTheRailAndHidden() async throws {
        let (_, book) = try await open(starterBook()), window = book.bookWindow, shell = book.shell!
        defer { showAll(book) }
        showAll(book)
        window.setContentSize(NSSize(width: 1300, height: 800))
        func lay() { window.contentView?.layoutSubtreeIfNeeded() }
        lay()
        struct Side { let name: String, pane: SidePane, width: CGFloat }
        let sides = [Side(name: "sidebar", pane: shell.sidebar, width: 260), Side(name: "inspector", pane: shell.inspector, width: 300)]
        for side in sides {
            func isWide(_ what: String) {
                XCTAssertEqual(side.pane.occupiedWidth, side.width, accuracy: 1, "\(side.name) \(what)")
                XCTAssertEqual(side.pane.savedWidth, side.width, accuracy: 1, "\(side.name) \(what)")
            }
            side.pane.placeDivider(width: side.width)
            lay()
            side.pane.noteWidth(side.pane.occupiedWidth)
            isWide("as it was dragged")
            // More than once: a point too many each time adds up.
            for _ in 0..<4 {
                side.pane.set(.compact)
                lay()
                XCTAssertTrue(side.pane.isRail)
                XCTAssertEqual(side.pane.occupiedWidth, PanelMode.compactExtent, side.name)
                side.pane.set(.expanded)
                lay()
                isWide("after the rail")
            }
            side.pane.set(.hidden)
            lay()
            XCTAssertEqual(side.pane.occupiedWidth, 0, side.name)
            side.pane.set(.expanded)
            lay()
            isWide("after it was hidden")
        }

        // A window that gets narrow leaves the canvas its room, and does not change what is remembered.
        window.setContentSize(NSSize(width: 300, height: 300))
        lay()
        let widths = [book.sidebar.occupiedWidth, book.canvas.frame.width, book.inspector.occupiedWidth]
        XCTAssertLessThanOrEqual(widths.reduce(0, +), 824, "\(widths)")
        XCTAssertTrue(widths[0] >= 180 && widths[1] >= 400 && widths[2] >= 200, "\(widths)")
        window.setContentSize(NSSize(width: 1300, height: 800))
        lay()
        XCTAssertEqual(book.inspector.savedWidth, 300, accuracy: 1)
        XCTAssertEqual(book.sidebar.savedWidth, 260, accuracy: 1)
    }

    /// The pointer takes hold of the divider of `pane`, goes to where it would be as wide as each of `widths`, and lets go there.
    private func drag(_ pane: SidePane, to widths: [CGFloat], in book: BookWindowController, each: (CGFloat) -> Void = { _ in }) throws {
        let split = try XCTUnwrap(pane.splitView), window = book.bookWindow, from = pane.occupiedWidth
        let edge = split.convert(NSPoint(x: split.arrangedSubviews[0].frame.maxX, y: split.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ width: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: edge.x + (pane === book.shell.sidebar ? width - from : from - width), y: edge.y), modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        split.mouseDown(with: try event(.leftMouseDown, from))
        for width in widths {
            split.mouseDragged(with: try event(.leftMouseDragged, width))
            window.contentView?.layoutSubtreeIfNeeded()
            each(width)
        }
        if let last = widths.last { split.mouseUp(with: try event(.leftMouseUp, last)) }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func testADragOfADividerSnapsToTheRailAndToNothing() async throws {
        let (_, book) = try await open(starterBook()), window = book.bookWindow, shell = book.shell!
        defer { showAll(book) }
        showAll(book)
        window.setContentSize(NSSize(width: 1300, height: 800))
        window.contentView?.layoutSubtreeIfNeeded()
        let rail = PanelMode.compactExtent
        for (name, pane) in [("sidebar", shell.sidebar), ("inspector", shell.inspector)] {
            let least = pane.widths.lowerBound, half = (least + rail) / 2, kept = least + 50
            try drag(pane, to: [least + 20, kept], in: book)
            XCTAssertEqual(pane.occupiedWidth, kept, accuracy: 1, name)
            XCTAssertEqual(pane.savedWidth, kept, accuracy: 1, name)

            // There and back in one drag: each place by where the pointer is.
            var shown: [CGFloat: (PanelMode, CGFloat)] = [:]
            let places: [(CGFloat, PanelMode, CGFloat)] = [(least + 10, .expanded, least + 10), (half + 5, .expanded, least), (half - 5, .compact, rail), (rail / 2 + 2, .compact, rail),
                                                           (rail / 2 - 2, .hidden, 0), (rail, .compact, rail), (least + 30, .expanded, least + 30), (5000, .expanded, pane.widths.upperBound), (half - 6, .compact, rail)]
            try drag(pane, to: places.map(\.0), in: book) { shown[$0] = (pane.mode, pane.occupiedWidth) }
            for (extent, mode, width) in places {
                XCTAssertEqual(shown[extent]?.0, mode, "\(name) at \(extent)")
                XCTAssertEqual(try XCTUnwrap(shown[extent]).1, width, accuracy: 1, "\(name) at \(extent)")
            }
            // What it passed on the way is no width to keep.
            XCTAssertEqual(pane.mode, .compact, name)
            XCTAssertEqual(pane.savedWidth, kept, accuracy: 1, name)
            XCTAssertFalse(pane.isDragged)
            // The rail is pulled open again.
            try drag(pane, to: [least + 40], in: book)
            XCTAssertEqual(pane.mode, .expanded, name)
            XCTAssertEqual(pane.occupiedWidth, least + 40, accuracy: 1, name)
            try drag(pane, to: [10], in: book)
            XCTAssertEqual(pane.mode, .hidden, name)
            pane.set(.expanded)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(pane.occupiedWidth, least + 40, accuracy: 1, name)
        }
        XCTAssertEqual(window.contentView?.frame.width ?? 0, 1300, accuracy: 1, "The window stays as it is")
    }

    /// As it is for the user: the panels slide, and arrive where the pointer went meanwhile.
    func testAPanelSlidesToWhereThePointerIsByThen() async throws {
        let (_, book) = try await open(starterBook()), window = book.bookWindow, shell = book.shell!
        defer { showAll(book) }
        showAll(book)
        window.setContentSize(NSSize(width: 1300, height: 800))
        window.contentView?.layoutSubtreeIfNeeded()
        PanelMotion.isForced = true
        defer { PanelMotion.isForced = false }
        for (name, pane) in [("sidebar", shell.sidebar), ("inspector", shell.inspector)] {
            pane.slides = true
            defer { pane.slides = false }
            let least = pane.widths.lowerBound
            try drag(pane, to: [100], in: book)
            XCTAssertEqual(pane.mode, .compact, name)
            XCTAssertGreaterThan(pane.occupiedWidth, PanelMode.compactExtent + 20, "\(name) is on its way")
            try await wait(for: "the rail") { !pane.isSetting }
            XCTAssertEqual(pane.occupiedWidth, PanelMode.compactExtent, accuracy: 1, name)
            try drag(pane, to: [least, least + 30, least + 60], in: book)
            XCTAssertLessThan(pane.occupiedWidth, least, "\(name) is on its way")
            var widest: CGFloat = 0
            try await wait(for: "the pane") { widest = max(widest, pane.occupiedWidth); return !pane.isSetting }
            XCTAssertEqual(pane.occupiedWidth, least + 60, accuracy: 1, name)
            XCTAssertLessThanOrEqual(widest, least + 61, name)
            // A pointer between two points, on the way there and back.
            for (width, mode) in [(CGFloat(99.3), PanelMode.compact), (least + 41.7, .expanded), (100.6, .compact), (least + 23.35, .expanded)] {
                try drag(pane, to: mode == .compact ? [width] : [least + 0.4, least + 11.3, width], in: book)
                try await wait(for: "the pane at \(width)") { !pane.isSetting }
                XCTAssertEqual(pane.occupiedWidth, mode == .compact ? PanelMode.compactExtent : width, accuracy: 1, name)
            }
            try drag(pane, to: [least + 60], in: book)
            try await wait(for: "the pane at rest") { !pane.isSetting }
            // Another command takes over on the way.
            pane.set(.compact, animated: true)
            pane.set(.hidden, animated: true)
            pane.set(.expanded, animated: true)
            try await wait(for: "the pane again") { !pane.isSetting }
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(pane.occupiedWidth, least + 60, accuracy: 1, name)
        }
        let assets = book.assetsPane!, strip = book.assetStrip, usual = strip.frame.height
        assets.slides = true
        defer { assets.slides = false }
        XCTAssertTrue(assets.edge.accessibilityPerformIncrement())
        XCTAssertEqual((assets.edge.accessibilityValue() as? NSNumber)?.doubleValue ?? 0, usual + PanelEdgeView.step, accuracy: 1, "Where it is going")
        XCTAssertTrue(assets.edge.accessibilityPerformIncrement())
        try await wait(for: "two steps") { abs(strip.frame.height - usual - 2 * PanelEdgeView.step) < 1 && !assets.isSliding }
        for (height, mode) in [(AssetStripView.compactHeight, PanelMode.compact), (200, .expanded), (0, .hidden), (220, .expanded)] {
            assets.edge.setAccessibilityValue(NSNumber(value: Double(height)))
            XCTAssertEqual(assets.mode, mode)
            XCTAssertTrue(assets.isSliding)
            try await wait(for: "the assets at \(height)") { !assets.isSliding }

            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(strip.isHidden ? 0 : strip.frame.height, height, accuracy: 1)
            XCTAssertEqual(strip.compact, mode == .compact)
        }
    }

    /// What is in a panel turns from one form into the other step by step, laid out as wide as the full one, and one that leaves does not turn on the way.
    func testAPanelTurnsIntoItsRailAndLeavesAsItWas() async throws {
        let (_, book) = try await open(starterBook()), window = book.bookWindow, shell = book.shell!
        defer { showAll(book) }
        showAll(book)
        window.setContentSize(NSSize(width: 1300, height: 800))
        window.contentView?.layoutSubtreeIfNeeded()
        PanelMotion.isForced = true
        defer { PanelMotion.isForced = false }
        let list = book.sidebar.model.list, sections = book.inspector.sections
        for (name, pane, content, slide) in [("sidebar", shell.sidebar, book.sidebar.list as NSView, { list.slide }), ("inspector", shell.inspector, book.inspector.pane as NSView, { sections.slide })] {
            pane.slides = true
            defer { pane.slides = false }
            let usual = pane.savedWidth
            func turn(to mode: PanelMode) async throws {
                pane.set(mode, animated: true)
                var openings = [try XCTUnwrap(slide()?.opening, name)]
                XCTAssertEqual(openings[0], mode == .compact ? 1 : 0, name)
                try await wait(for: "\(name) \(mode)") {
                    if let slide = slide() {
                        XCTAssertEqual(content.frame.width, usual, accuracy: 1, "\(name) on its way to \(mode)")
                        openings.append(slide.opening)
                    }
                    return !pane.isSetting
                }
                XCTAssertEqual(openings, openings.sorted { mode == .compact ? $0 > $1 : $0 < $1 }, name)
                XCTAssertNil(slide(), name)
            }
            try await turn(to: .compact)
            XCTAssertEqual(content.frame.width, PanelMode.compactExtent, accuracy: 1, name)
            XCTAssertTrue(pane.isRail)
            pane.set(.hidden, animated: true)
            XCTAssertTrue(pane.isRail && (pane === shell.sidebar ? list.isCompact : sections.isCompact), "\(name) leaves as the rail it was")
            XCTAssertNil(slide(), name)
            try await wait(for: "\(name) hidden") { !pane.isSetting }
            pane.set(.compact)
            try await turn(to: .expanded)
            XCTAssertEqual(pane.occupiedWidth, usual, accuracy: 1, name)
            // It turns round where it is.
            pane.set(.compact, animated: true)
            try await wait(for: "\(name) half way") { (slide()?.opening ?? 1) < 0.8 }
            let half = try XCTUnwrap(slide()?.opening)
            pane.set(.expanded, animated: true)
            XCTAssertEqual(try XCTUnwrap(slide()?.opening), half, accuracy: 0.001, name)
            try await wait(for: "\(name) back") { !pane.isSetting }
            XCTAssertNil(slide(), name)
        }
        let assets = book.assetsPane!, strip = book.assetStrip
        assets.slides = true
        defer { assets.slides = false }
        for (mode, height) in [(PanelMode.compact, AssetStripView.compactHeight), (.expanded, AssetStripView.stripHeight)] {
            assets.set(mode, animated: true)
            XCTAssertEqual(strip.tiles.opening, mode == .compact ? 1 : 0)
            try await wait(for: "the assets \(mode)") { !assets.isSliding }
            XCTAssertNil(strip.tiles.opening)
            window.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(strip.frame.height, height, accuracy: 1)
            XCTAssertEqual(strip.barFrame == .zero, mode == .compact)
        }
    }

    func testFocusModeHidesThePanelsAndBringsThemBackAsTheyWere() async throws {
        let (_, book) = try await open(starterBook())
        defer { showAll(book) }
        showAll(book)
        book.sidebar.setMode(.compact)
        let before = modes(book)
        XCTAssertFalse(book.workspace.isFocusMode)

        book.toggleFocusMode()
        try await wait(for: "Focus Mode") { book.workspace.isFocusMode }
        XCTAssertEqual(modes(book), [.hidden, .hidden, .hidden])
        XCTAssertEqual(book.workspace.layout.modes, PanelModes(sidebar: .compact), "What is kept of the window")
        XCTAssertEqual(preferences.layout.modes, PanelModes(sidebar: .compact), "The next book does not open without panels")
        book.toggleFocusMode()
        try await wait(for: "the panels of before") { modes(book) == before }
        XCTAssertFalse(book.workspace.isFocusMode)
        XCTAssertNil(book.workspace.modesBeforeFocus)

        // One panel that comes back ends it: the next time all three are hidden again, and that one is what comes back.
        book.toggleFocusMode()
        try await wait(for: "Focus Mode again") { book.workspace.isFocusMode }
        book.inspector.setMode(.expanded)
        try await wait(for: "the end of Focus Mode") { book.workspace.modesBeforeFocus == nil }
        XCTAssertFalse(book.workspace.isFocusMode)
        XCTAssertEqual(modes(book), [.hidden, .hidden, .expanded])
        XCTAssertEqual(preferences.layout.modes, PanelModes(sidebar: .hidden, assets: .hidden))
        book.toggleFocusMode()
        try await wait(for: "Focus Mode a third time") { book.workspace.isFocusMode }
        book.toggleFocusMode()
        try await wait(for: "only the Inspector") { modes(book) == [.hidden, .hidden, .expanded] }
    }

    // MARK: The Inspector

    func testTheLayoutPickerDrawsItsTilesAndSwitchesTheLayout() async throws {
        let (_, book) = try await open(starterBook()), picker = book.inspector.layoutPicker
        showAll(book)
        try await drawn(book)
        try await select("coast", in: book)
        try await wait(for: "a tile for every layout", within: 90) { picker.renderedTileCount > 0 && picker.renderedTileCount == picker.state.choices.count }
        let allowed = picker.state.choices.filter(\.allowed).map(\.id), before = picker.state
        XCTAssertTrue(allowed.contains("__blank__") && allowed.contains("panorama"), "\(allowed)")
        XCTAssertEqual(before.current, "opener")

        picker.onChoose?("panorama")
        try await wait(for: "the other layout") { picker.state.current == "panorama" && book.workspace.sheets?.rows[book.requested].layout == "panorama" }
        XCTAssertEqual(picker.state.spreadId, "coast")
        XCTAssertNotEqual(picker.state.previewKey, before.previewKey)
        try await drawn(book)
        book.bookWindow.undoBook(nil)
        try await wait(for: "Undo") { picker.state.current == "opener" }
        try await wait(for: "the tiles of before") { picker.state.previewKey == before.previewKey && picker.renderedTileCount == picker.state.choices.count }
    }

    func testTheSettingsFollowTheirConditionsAndEveryKindIsSaved() async throws {
        let folder = try bookWithoutSites { try replace(Self.opener, with: Self.openerWithSettings, in: &$0) }
        let (document, book) = try await open(folder), form = book.inspector.sections.parameters, picker = book.inspector.layoutPicker
        showAll(book)
        try await drawn(book)
        try await select("coast", in: book)
        // The page tells which texts it has itself. They are not among the settings.
        try await wait(for: "only the mode") { form.visibleFieldKeys == ["mode"] }
        XCTAssertEqual(form.state.title, "Spread settings")
        let key = picker.state.previewKey
        func set(_ key: String, _ value: Value) async throws {
            form.onChangeParameter?(ParameterAddress(sheet: "coast", key: ExactString(key)), value, form.basis)
            try await wait(for: key) { form.state.sheet.values[ExactString(key)] == value && !form.state.isHeld }
        }

        try await set("mode", .text("rich"))
        XCTAssertEqual(form.visibleFieldKeys, ["mode", "opened", "season", "track", "tint", "lined", "stops"])
        try await wait(for: "the picker follows") { picker.state.previewKey != key }
        try await set("lined", .bool(true))
        XCTAssertEqual(form.visibleFieldKeys, ["mode", "opened", "season", "track", "tint", "steps", "lined", "stops"])
        for _ in 0..<2 { book.bookWindow.undoBook(nil) }
        try await wait(for: "Undo of both") { form.visibleFieldKeys == ["mode"] }
        try await wait(for: "the same book has the same tiles") { picker.state.previewKey == key }

        // A control keeps what is typed until it is committed, and then changes the book once.
        try await set("mode", .text("rich"))
        try await set("lined", .bool(true))
        let revision = book.workspace.currentRevision
        XCTAssertEqual(form.settings.state(forKey: "steps")?.text, "2")
        form.settings.state(forKey: "steps")?.text = "7"
        XCTAssertEqual(form.uncommittedEdit?.value, .number(7))
        XCTAssertEqual(book.workspace.currentRevision, revision, "Typing alone changes nothing")
        form.commitPending()
        try await wait(for: "the number") { form.state.sheet.values["steps"] == .number(7) }
        XCTAssertNil(form.uncommittedEdit)

        try await set("opened", .text("2025-06-30"))
        try await set("season", .text("2025-07-01"))
        try await set("tint", .text("#00aa11"))
        let stops = [["id": "one", "name": "Bern", "days": 2, "colour": "#112233"], ["id": "two", "name": "Basel", "days": 1, "colour": "#336699"]] as [[String: Any]]
        try await set("stops", .list([
            .record(Record(["id": .text("one"), "name": .text("Bern"), "days": .number(2), "colour": .text("#112233")])),
            .record(Record(["id": .text("two"), "name": .text("Basel"), "days": .number(1), "colour": .text("#336699")])),
        ]))
        try await save(document)
        let spreads = try XCTUnwrap(project(of: folder)["spreads"] as? [[String: Any]])
        var saved = try XCTUnwrap(spreads.first { $0["id"] as? String == "coast" }?["params"] as? [String: Any])
        saved["heading"] = nil
        XCTAssertEqual(saved as NSDictionary, ["mode": "rich", "lined": true, "opened": "2025-06-30", "season": "2025-07-01", "tint": "#00aa11", "steps": 7, "stops": stops] as NSDictionary)

        // One of the whole book, in the sidebar.
        let settings = book.sidebar.model.settings
        settings.onChangeParameter?(ParameterAddress(sheet: nil, key: "textSize"), .number(12), settings.basis)
        try await wait(for: "a setting of the book") { form.state.book.values["textSize"] == .number(12) }
    }

    func testTheAxisOfAFamilySwitchesTheLayoutOfItsPage() async throws {
        let (_, book) = try await open(starterBook()), form = book.inspector.sections.parameters
        showAll(book)
        try await drawn(book)
        try await select("contents", in: book)
        try await wait(for: "the axis of the left page") { !form.state.axes.isEmpty }
        let axis = form.state.axes[0]
        XCTAssertEqual([axis.tag, axis.current, form.state.title], ["style", "bleed", "Page settings"])
        let framed = try XCTUnwrap(axis.options.first { $0.value == "framed" })
        form.choose(framed.value, on: axis)
        try await wait(for: "the axis") { form.state.axes.first?.current == "framed" }
        try await wait(for: "the picker and the settings follow") { book.inspector.layoutPicker.state.current == framed.layout && !form.state.isHeld && form.visibleFieldKeys.contains("align") }
        XCTAssertNil(form.state.notice)
    }

    // MARK: The sidebar

    func testTheSidebarShowsEveryEditAtOnceAndKeepsTheOtherPreviews() async throws {
        let (_, book) = try await open(starterBook()), list = book.sidebar.model
        showAll(book)
        try await drawn(book)
        func pictures() -> [String: UUID] { Dictionary(uniqueKeysWithValues: zip(ids(book), book.canvas.document.sheets.map(\.id))) }
        func names() -> [String] { book.workspace.sheets?.rows.map(\.name) ?? [] }
        func layouts() -> [String?] { book.workspace.sheets?.rows.map(\.layout) ?? [] }
        /// One edit and its Undo. The list has it at once, and only a sheet that is new (or came back) has no picture.
        func step(_ what: String, on sheet: String, _ act: (Int) -> Void, _ shows: (_ before: [String]) -> Bool) async throws {
            try await select(sheet, in: book)
            try await drawn(book)
            let before = (ids: ids(book), names: names(), layouts: layouts(), pictures: pictures())
            act(book.requested)
            try await wait(for: what, within: 10) { shows(before.ids) }
            let now = pictures()
            // The live sheet leaves its picture as it leaves the page.
            for (id, picture) in now where id != sheet { if let old = before.pictures[id] { XCTAssertEqual(picture, old, what + ": " + id) } }
            book.bookWindow.undoBook(nil)
            try await wait(for: "Undo of " + what, within: 10) { ids(book) == before.ids && names() == before.names && layouts() == before.layouts }
        }
        let state = try XCTUnwrap(book.workspace.sheets), kinds = layouts()
        try await step("add", on: "coast", { book.ask(.newSpread, $0) }) { ids(book).count == $0.count + 1 && state.spreadCount + 1 == book.workspace.sheets?.spreadCount }
        try await step("duplicate", on: "coast", { book.ask(.duplicate, $0) }) { ids(book).count == $0.count + 1 }
        try await step("delete", on: "coast", { book.ask(.delete, $0) }) { ids(book).count == $0.count - 1 && !ids(book).contains("coast") }
        let from = try XCTUnwrap(state.rows.indices.first { state.rows[$0].isMovable && $0 + 1 < state.rows.count && state.rows[$0 + 1].isMovable }), moved = state.ids[from]
        try await step("move", on: moved, { book.ask(.moveDown, $0) }) { _ in ids(book)[from + 1] == moved && book.requested == from + 1 }
        let pair = try XCTUnwrap(state.rows.firstIndex(where: \.canSwapPages))
        try await step("swap", on: state.ids[pair], { book.ask(.swapPages, $0) }) { _ in layouts()[pair] != kinds[pair] }
        let coast = try XCTUnwrap(state.ids.firstIndex(of: "coast"))
        try await step("change of the layout", on: "coast", { book.ask(.chooseLayout("panorama"), $0) }) { _ in layouts()[coast] == "panorama" }
        try await drawn(book)
        XCTAssertEqual(ids(book), state.ids)
    }

    // MARK: The previews of the last time

    func testABookThatIsOpenedAgainShowsItsPreviewsAndDrawsNoneAgain() async throws {
        let folder = try starterBook()
        var (document, book) = try await open(folder)
        try await drawn(book)
        book.ask(.delete, ids(book).count - 2)
        let count = ids(book).count
        try await wait(for: "one spread less") { ids(book).count == count - 1 }
        try await drawn(book)
        try await save(document)
        let first = try previewFiles(book), directory = book.directory
        try await close(document)

        (document, book) = try await open(folder)
        XCTAssertNotEqual(book.directory, directory, "Another window, which has files of its own")
        try await drawn(book)
        XCTAssertEqual(try previewFiles(book), first, "Every preview is the one of the last time")

        // Changed while it was closed: the pictures of before are there at once, until each sheet is drawn again.
        try await close(document)
        try swapSpreads(1, 2, of: folder)
        (document, book) = try await open(folder)
        try await wait(for: "all pictures, before they are drawn again", within: 60) { !ids(book).isEmpty && book.canvas.document.sheets.allSatisfy(\.isReadable) }
        try await drawn(book)
        let third = try previewFiles(book)
        XCTAssertEqual(Set(third.keys), Set(first.keys))
        for (id, file) in third { XCTAssertNotEqual(file, first[id], id + " is drawn again") }

        try await close(document)
        (document, book) = try await open(folder)
        try await drawn(book)
        XCTAssertEqual(try previewFiles(book), third, "And those are kept")
    }

    func testAChangeByAnotherProgramDrawsTheSheetsAgain() async throws {
        let folder = try starterBook(), (_, book) = try await open(folder)
        try await drawn(book)
        let before = ids(book), files = try previewFiles(book), revision = book.workspace.currentRevision
        try editProject(of: folder) { project in
            var spreads = try XCTUnwrap(project["spreads"] as? [[String: Any]])
            let at = try XCTUnwrap(spreads.firstIndex { $0["id"] as? String == "coast" })
            var params = spreads[at]["params"] as? [String: Any] ?? [:]
            params["heading"] = "The other coast"
            spreads[at]["params"] = params
            project["spreads"] = spreads
        }
        try await wait(for: "the changed book") { book.workspace.currentRevision != revision }
        try await drawn(book)
        XCTAssertEqual(ids(book), before)
        let after = try previewFiles(book)
        XCTAssertNotEqual(after["coast"], files["coast"], "The changed sheet is drawn again")
    }
}
#endif
