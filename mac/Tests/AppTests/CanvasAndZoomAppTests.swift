#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// The canvas with its sheets, and the live sheet on it: what is shown over them, which of them is selected, what keeps the selected one in view (mac/checks/canvas.mjs),
/// and what Chromium paints of the live one at each zoom (mac/checks/zoom.mjs).
@MainActor
class CanvasTestCase: AppTestCase {
    override class var sheets: Set<String>? { ["title", "contents", "coast", "arriving", "headlands", "turning", "notebook", "weather", "road", "closing"] }
}

@MainActor
final class CanvasAppTests: CanvasTestCase {
    // MARK: Over and around the sheets

    func testCaptionsGuidesAndTheHoverOutline() async throws {
        let book = try await settledBook(), document = book.canvas.document, bar = menus(book.bookWindow)
        XCTAssertEqual(book.ids.first, ".cover", "The starter book has a cover")
        try await wait(for: "the captions") { document.captions.count == book.ids.count && document.captions[1].symbolName != nil }
        XCTAssertTrue(document.captions[0].title.hasPrefix("Cover"), document.captions[0].title)
        XCTAssertNotNil(document.captions[1].title.range(of: #"^Pages? \d"#, options: .regularExpression), document.captions[1].title)
        XCTAssertTrue(["Spread layout", "Two page layouts", "Single page"].contains(document.captions[1].symbolName))
        XCTAssertEqual(Set(document.sheetFrames.map(\.minX)).count, 1, "One column")

        XCTAssertTrue(document.guideViews.isEmpty, "No guides until they are asked for")
        try bar.choose("View", "Show Guides")
        try await wait(for: "the guides") { document.showsGuides && document.guideViews[0] != nil && document.guideViews[1] != nil }
        let spread = try XCTUnwrap(document.guideViews[1]), cover = try XCTUnwrap(document.guideViews[0])
        XCTAssertEqual(spread.frame, document.sheetFrames[1], "They lie on their sheet")
        XCTAssertTrue(Set(spread.guides.map(\.kind)).isSuperset(of: [.trim, .safe]))
        XCTAssertTrue(cover.guides.contains { $0.kind == .fold }, "The cover shows its spine and flaps")
        XCTAssertTrue(document.guideViews.values.contains { $0 === document.subviews.last }, "Over the live editor")
        try bar.choose("View", "Show Guides")
        XCTAssertTrue(!document.showsGuides && document.guideViews.isEmpty)

        document.hover(at: document.point(in: 2, 0.25, 0.5))
        var hovered = document.sheetFrames[2]
        // A page with a layout of its own is what a click would select.
        if document.isSplit?(2) == true { hovered.size.width /= 2 }
        XCTAssertEqual(document.hoverView?.hover?.sheet, hovered)
        document.hover(at: document.point(in: 1))
        XCTAssertNil(document.hoverView?.hover, "The edited sheet is marked by its editor")
    }

    func testTheMenuOfAnotherSheetSelectsIt() async throws {
        let book = try await settledBook(), document = book.canvas.document
        let titles = try XCTUnwrap(document.onMenu?(2)).items.map(\.title)
        XCTAssertTrue(Set(titles).isSuperset(of: ["Duplicate Spread", "Delete Spread"]), titles.joined(separator: ", "))
        try await wait(for: "its sheet selected") { book.requested == 2 }
        XCTAssertEqual(document.onMenu?(0)?.items.map(\.title), ["Hide Cover"])
    }

    func testTheGridAndTheHiddenCover() async throws {
        let (document, book) = try await settled(starterBook()), canvas = book.canvas, bar = menus(book.bookWindow), folder = try XCTUnwrap(document.fileURL)
        func frames() -> [CGRect] { canvas.document.sheetFrames }
        try bar.choose("View", "Canvas Layout", "Grid")
        XCTAssertTrue(book.canvasShows.isGrid && canvas.document.columns == 2)
        XCTAssertEqual(frames()[0].minY, frames()[1].minY, "Two sheets in the first row")
        XCTAssertGreaterThan(frames()[1].minX, frames()[0].maxX, "Side by side")
        try bar.choose("View", "Canvas Layout", "Columns", "3 Columns")
        XCTAssertEqual(canvas.document.columns, 3)
        XCTAssertEqual(frames()[2].minY, frames()[0].minY)
        book.step("down")
        XCTAssertEqual(book.requested, 4, "Down is the sheet below, in the same column")
        try bar.choose("View", "Canvas Layout", "Vertical")
        XCTAssertTrue(!book.canvasShows.isGrid && canvas.document.columns == 1)

        book.goToSheet(0)
        let top = frames()[0].minY
        try bar.choose("View", "Show Cover")
        XCTAssertEqual([book.canvasShows.showsCover, frames()[0].height == 0, book.requested == 1], [false, true, true])
        XCTAssertEqual(frames()[1].minY, top, "The first spread stands where the cover did")
        book.choose(0)
        try await wait(for: "a cover that is chosen is shown") { book.canvasShows.showsCover && frames()[0].height > 0 }

        // It is remembered for the book, which opens on a spread. Without spreads the cover is all there is to show.
        book.goToSheet(1)
        try bar.choose("View", "Show Cover")
        XCTAssertFalse(book.canvasShows.showsCover)
        try await close(document)
        // Also under another name.
        let renamed = folder.deletingLastPathComponent().appendingPathComponent("Renamed.imageflow")
        try FileManager.default.moveItem(at: folder, to: renamed)
        let next = try await settled(renamed)
        XCTAssertEqual([next.book.canvasShows.showsCover, next.book.canvas.document.sheetFrames[0].height == 0, next.book.requested == 1], [false, true, true])
        try await close(next.document)
        var project = try project(of: renamed)
        project["spreads"] = [Any]()
        try JSONSerialization.data(withJSONObject: project).write(to: renamed.appendingPathComponent("project.json"))
        let last = try await open(renamed).book
        try await wait(for: "the cover of a book that has nothing else") { last.ids == [".cover"] && last.canvas.document.sheetFrames.first.map { $0.height > 0 } == true }
    }

    func testSpaceAndADragMoveAZoomedCanvas() async throws {
        let book = try await settledBook(), canvas = book.canvas, bar = menus(book.bookWindow)
        func pan(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            XCTAssertTrue(book.bookWindow.makeFirstResponder(canvas.document))
            let before = canvas.contentView.bounds.origin, start = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: nil), end = NSPoint(x: start.x + x, y: start.y + y)
            book.send(.keyDown, 49, " ")
            for (type, at) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, end), (.leftMouseUp, end)] { book.send(type, at) }
            book.send(.keyUp, 49, " ")
            return CGPoint(x: canvas.contentView.bounds.minX - before.x, y: canvas.contentView.bounds.minY - before.y)
        }
        XCTAssertEqual(pan(0, 60), .zero, "At fit there is nowhere to go")
        for _ in 0..<4 { try bar.choose("View", "Zoom In") }
        XCTAssertNotEqual(pan(-40, 60).y, 0)
    }

    // MARK: The selection

    /// However far away the canvas rests. What was open stays open there.
    func testAScrollSelectsNothing() async throws {
        let book = try await settledBook()
        try book.click(0.73, 0.83)
        try await wait(for: "the heading is open") { book.isBoxOpen && !book.editBar.isHidden }
        book.scroll(to: 6)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual([book.requested == 1, book.isSelectionVisible, book.editBar.isHidden], [true, false, true], "Nothing is selected, and the bar of an unseen sheet is away")
        book.inspector.setMode(.hidden)
        XCTAssertFalse(book.isSelectionVisible, "A panel does not take the canvas back to it")
        book.inspector.setMode(.expanded)
        book.scroll(to: 1)
        try await wait(for: "the bar is back with its sheet") { book.isSelectionVisible && !book.editBar.isHidden && book.isBoxOpen && book.requested == 1 }
        book.performEditBarAction(.done)
        try await wait(for: "the heading is closed") { book.editBar.isHidden && !book.isBoxOpen }

        book.scroll(to: 6)
        book.step("down")
        try await wait(for: "an arrow key goes from the selected sheet, and shows where it went") { book.requested == 2 && book.isSelectionVisible }
        book.scroll(to: 6)
        try book.clickSheet(6)
        try await wait(for: "a click selects") { book.requested == 6 && book.isSelectionVisible }
    }

    /// What would change a sheet that is out of view brings it back first, and a key does only that.
    func testNothingChangesASheetThatIsOutOfView() async throws {
        let book = try await settledBook(), left = (UInt16(123), "\u{F702}"), delete = (UInt16(51), "\u{7F}")
        func away() async throws {
            book.scroll(to: 7)
            try await wait(for: "sheet 4 out of view") { book.requested == 4 && !book.isSelectionVisible }
        }
        func press(_ key: (UInt16, String)) { for type in [NSEvent.EventType.keyDown, .keyUp] { book.send(type, key.0, key.1) } }
        try await show(4, in: book)
        try book.click(0.3, 0.4)
        try await wait(for: "its photo is open") { book.isBoxOpen && !book.editBar.isHidden && book.pageHasKeys }
        try await away()
        press(left)
        try await wait(for: "an arrow brings the photo back") { book.isSelectionVisible && !book.editBar.isHidden }
        // Longer than the page waits before it saves a crop.
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertNil(book.editing.undoLabel, "And does not move it")
        press(left)
        try await wait(for: "the next one moves it") { book.editing.undoLabel == "Crop updated" }
        book.performEditBarAction(.done)
        try await wait(for: "nothing is open") { book.editBar.isHidden && !book.isBoxOpen && book.pageHasKeys }
        // The crop covers the sheet until the frame below has its photo again, and so long the page takes no key for the sheet.
        try await wait(for: "the crop is off the sheet") { try await book.evaluate("document.querySelector('.crop-editor') === null", as: Bool.self) }

        let sheets = book.ids
        try await away()
        press(delete)
        try await wait(for: "Delete shows the sheet") { book.isSelectionVisible }
        XCTAssertEqual([book.ids == sheets, book.editing.undoLabel == "Crop updated"], [true, true], "And deletes nothing")
        press(delete)
        try await wait(for: "the next one deletes it") { book.ids.count == sheets.count - 1 }
        try menus(book.bookWindow).choose(menus(book.bookWindow).undo())
        try await wait(for: "Undo has it back") { book.ids == sheets && book.requested == 4 && book.isSelectionVisible }

        let picker = book.inspector.layoutPicker
        try await wait(for: "its layouts") { picker.state.spreadId == sheets[4] }
        try await settle(book)
        try await away()
        picker.onChoose?(try XCTUnwrap(picker.state.choices.first { $0.allowed && $0.id != picker.state.current }).id)
        try await wait(for: "a layout shows the sheet that gets it") { book.requested == 4 && book.isSelectionVisible }
        try await wait(for: "the layout is in the book") { book.editing.undoLabel != "Crop updated" }
        try await away()
        book.sidebar.sheets.click(4, .only)
        try await wait(for: "a click on the selected tile shows its sheet") { book.requested == 4 && book.isSelectionVisible }
    }

    /// One page goes from sheet to sheet, and only to the last that was asked for.
    func testTheLiveEditorGoesFromSheetToSheet() async throws {
        let book = try await settledBook(), browser = try XCTUnwrap(book.browser), page = book.page?.page
        XCTAssertEqual(book.editorContainer?.frame, book.canvas.document.sheetFrames[1])
        for sheet in [3, 5, 6] { book.choose(sheet) }
        XCTAssertFalse(book.editorShowsSheet)
        try await settle(book)
        XCTAssertEqual([book.requested, book.active, book.canvas.document.selection], [6, 6, 6])
        let shown = try await book.evaluate("document.querySelector('iframe.canvas-live-frame[data-current][data-ready]').dataset.spread", as: String.self)
        XCTAssertEqual(shown, book.ids[6])
        XCTAssertTrue(book.browser === browser && book.page?.page == page, "The same page")
        XCTAssertEqual(book.editorContainer?.frame, book.canvas.document.sheetFrames[6])
        // What is open is finished before the page leaves the sheet.
        try await show(1, in: book)
        try book.click(0.73, 0.32)
        try await wait(for: "the photo is open") { book.editBarState.kind == .crop }
        try await show(2, in: book)
        XCTAssertEqual(book.editBarState.kind, .none)
        XCTAssertFalse(book.isBoxOpen)
        XCTAssertNil(book.editing.undoLabel, "Looking at a photo changes nothing")
    }

    // MARK: Several spreads of the list at once

    func testSeveralSpreadsAreSelectedInTheList() async throws {
        let book = try await settledBook(), list = book.sidebar.list, sheets = book.sidebar.sheets, ids = book.ids, (a, b, d) = (ids[2], ids[3], ids[5])
        book.goToSheet(2)
        sheets.click(3, .extends)
        XCTAssertEqual([sheets.selectedIDs, [ids[book.requested]]], [[a, b], [b]], "⇧-click selects two")
        sheets.click(5, .toggles)
        XCTAssertEqual([sheets.selectedIDs, [ids[book.requested]]], [[a, b, d], [d]], "⌘-click adds a third")
        sheets.click(5, .toggles)
        XCTAssertEqual(sheets.selectedIDs, [a, b], "And takes it away again")
        list.press(code: 125, characters: "\u{F701}", modifiers: .shift)
        XCTAssertEqual(sheets.selectedIDs.count, 3, "⇧↓ extends")
        sheets.click(2, .only)
        XCTAssertEqual([sheets.selectedIDs, [ids[book.requested]]], [[a], [a]], "A plain click selects one")
        list.press(code: 0, characters: "a", modifiers: .command)
        XCTAssertEqual(sheets.selectedIDs, Array(ids.dropFirst()), "⌘A selects the spreads, not the cover")
        XCTAssertEqual(book.requested, 2, "The sheet on show stays")

        // A sheet chosen on the canvas is meant alone, though it is one of those selected: nothing there shows that others are.
        let ways: [(String, () throws -> Void, String)] = [
            ("a click in the live editor", { try book.clickSheet(3, 0.25) }, b), ("a click on the preview of another of them", { try book.clickSheet(2) }, a),
            ("a menu of the canvas", { _ = book.canvas.document.onMenu?(2) }, a), ("an arrow key on the canvas", { book.step("down") }, ids[4]),
        ]
        for (how, act, shown) in ways {
            sheets.click(2, .only)
            sheets.click(3, .extends)
            XCTAssertEqual(sheets.selectedIDs, [a, b])
            try await settle(book)
            try act()
            try await wait(for: how + " leaves one") { sheets.selectedIDs == [shown] }
            XCTAssertTrue(try menus(book.bookWindow).items("Book").contains { $0.title == "Delete Spread" }, how)
        }
    }

    func testSelectedSpreadsMoveAndAreCopiedAsOneStep() async throws {
        let book = try await settledBook(), list = book.sidebar.list, model = book.sidebar.model, sheets = book.sidebar.sheets, bar = menus(book.bookWindow), before = book.ids, (a, b, c, d, e, f) = (before[2], before[3], before[4], before[5], before[6], before[7])
        func choose(_ title: String, _ what: String, _ isSo: () -> Bool) async throws {
            try await wait(for: title + " is offered") { try bar.offers("Book", title) }
            try bar.choose("Book", title)
            try await wait(for: what) { isSo() }
        }
        // The window hears of the sheets and of what Undo offers by two ways, in either order.
        func offersUndo(of label: String) async throws { try await wait(for: "Undo of “\(label)”") { book.editing.undoLabel == label } }
        func undo() async throws {
            try bar.choose(bar.undo())
            try await wait(for: "one Undo takes it back") { book.ids == before }
        }
        book.goToSheet(2)
        sheets.click(3, .extends)
        let titles = try XCTUnwrap(list.contextMenu(forRow: 3)).items.map(\.title)
        XCTAssertEqual(sheets.selectedIDs, [a, b], "A right click within the selection keeps it")
        XCTAssertTrue(Set(titles).isSuperset(of: ["Duplicate 2 Spreads", "Delete 2 Spreads"]) && Set(titles).isDisjoint(with: ["Change Layout", "Swap Pages"]), titles.joined(separator: ", "))
        let can = try XCTUnwrap(model.groupActions?([a, b]))
        XCTAssertEqual([can.up, can.down, can.delete, can.duplicate], [false, true, true, true], "Nothing goes before the opening page")
        try await choose("Move Down", "both moved down, still selected") { Array(book.ids[2..<5]) == [c, a, b] && sheets.selectedIDs == [a, b] }
        try await offersUndo(of: "2 spreads moved")
        try await undo()

        // With sheets between them the rows move one past another, and the sheet on show goes along.
        sheets.click(2, .only)
        sheets.click(4, .extends)
        sheets.click(7, .toggles)
        let four = [a, b, c, f]
        XCTAssertEqual(sheets.selectedIDs, four)
        func goesAlong() -> Bool { sheets.selectedIDs == four && book.ids[book.requested] == f }
        try await choose("Move Down", "each block moved down") { Array(book.ids[2..<7]) == [d, a, b, c, e] && goesAlong() }
        try await choose("Move Up", "and up again") { book.ids == before && goesAlong() }
        try await choose("Move to End", "to the end, far from where the view was") { Array(book.ids.suffix(5).dropLast()) == four && goesAlong() }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(sheets.selectedIDs, four, "And stays selected when the canvas has settled")
        try await undo()

        sheets.click(2, .only)
        sheets.click(3, .extends)
        try await choose("Duplicate 2 Spreads", "the copies are selected") { book.ids.count == before.count + 2 && sheets.selectedIDs.count == 2 && Set(sheets.selectedIDs).isDisjoint(with: before) }
        try await offersUndo(of: "2 spreads duplicated")
        try await choose("Delete 2 Spreads", "the copies are gone") { book.ids == before && sheets.selectedIDs.count == 1 }
        try await offersUndo(of: "2 spreads deleted")
    }
}

/// A class of its own, as Xcode runs the tests of one class one after the other.
@MainActor
final class ZoomAppTests: CanvasTestCase {
    func testZoomInOutAndToFit() async throws {
        let book = try await settledBook(), canvas = book.canvas, bar = menus(book.bookWindow), frame = canvas.document.sheetFrames[1]
        XCTAssertTrue(canvas.isFitted)
        try bar.choose("View", "Zoom In")
        XCTAssertEqual(canvas.magnification, 1.2, accuracy: 0.001)
        try bar.choose("View", "Zoom Out")
        XCTAssertEqual(canvas.magnification, 1, accuracy: 0.001)
        for _ in 0..<30 where try bar.offers("View", "Zoom Out") { try bar.choose("View", "Zoom Out") }
        XCTAssertEqual(canvas.magnification, canvas.minMagnification, accuracy: 0.001)
        for _ in 0..<40 where try bar.offers("View", "Zoom In") { try bar.choose("View", "Zoom In") }
        XCTAssertEqual(canvas.magnification, canvas.maxMagnification, accuracy: 0.001)
        try bar.choose("View", "Zoom to Fit")
        XCTAssertTrue(canvas.isFitted)
        XCTAssertEqual(canvas.document.sheetFrames[1], frame, "Zoom lays nothing out")
        XCTAssertEqual(book.editorContainer?.frame, frame)
    }

    /// The page says that a sheet is open before Chromium has painted it so: its last frame then is of a white page, for a moment. A page that takes long to paint makes that moment long.
    func testTheEditorIsShownOnlyOnceItIsPaintedAsItIsNow() async throws {
        let book = try await settledBook(), browser = try XCTUnwrap(book.browser)
        _ = try await painted(book)
        for (color, hex) in [("rgb(200, 30, 60)", "c81e3c"), ("rgb(20, 90, 200)", "145ac8"), ("rgb(30, 160, 70)", "1ea046")] {
            book.setEditorVisible(browser, false)
            IFSurfaceWatch(browser, 600, 200)
            _ = try await book.evaluate("""
                (() => {
                  const cover = document.getElementById('cover') ?? document.body.appendChild(Object.assign(document.createElement('div'), { id: 'cover' }));
                  cover.style.cssText = 'position:fixed;inset:0;z-index:99999;background:\(color)';
                  requestAnimationFrame(() => { const end = performance.now() + 150; while (performance.now() < end); });
                  return true;
                })()
                """, as: Bool.self)
            book.setEditorVisible(browser, true)
            try await wait(for: "a frame", within: 5) { try !book.surface().paint.colors.isEmpty }
            _ = try await painted(book)
            let colors = try book.surface().paint.colors.map { String($0.split(separator: " ")[8]) }
            XCTAssertEqual(colors.filter { $0 != hex }, [], "Every frame shown is of the page as it is now")
        }
    }

    /// The sheet is drawn in a process of its own. A heavy one, such as a map, is on the screen only long after its frame and the page around it have said that it is there.
    func testAHeavySheetThatIsSelectedIsNeverShownEmpty() async throws {
        let book = try await settledBook(heavyToDraw()), browser = try XCTUnwrap(book.browser)
        for turn in 0..<4 {
            let (sheet, color) = turn % 2 == 0 ? (2, "1464c8") : (1, "c81e3c")
            book.choose(sheet)
            try await wait(for: "the sheet before goes", within: 5) { browser.alphaValue == 0 }
            IFSurfaceWatch(browser, 600, 200)
            try await settle(book)
            _ = try await painted(book)
            try await Task.sleep(for: .milliseconds(300))
            let colors = try book.surface().paint.colors.map { String($0.split(separator: " ")[8]) }
            XCTAssertFalse(colors.isEmpty)
            XCTAssertEqual(colors.filter { $0 != color }, [], "Every frame shown has the sheet, turn \(turn)")
        }
    }

    /// The sheet's frame is made slow at every new scale or size, as a full page of a real book is: that is when a frame of the wrong scale has time to show.
    func testTheLiveSheetIsSharpAtEveryZoomAndNeverOfAnotherScale() async throws {
        let book = try await settledBook(slowToScale()), canvas = book.canvas, browser = try XCTUnwrap(book.browser), scale = 2.0
        // A Retina display and a window that fills most of it, wherever the test runs.
        EditorPresentation.backingScale = scale
        defer { EditorPresentation.backingScale = nil }
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1700, height: 1050), display: true)
        book.bookWindow.contentView?.layoutSubtreeIfNeeded()
        let size = try await book.evaluate("[innerWidth, innerHeight]", as: [Double].self), (width, height) = (size[0], size[1]), corner = (0.97, 0.94), green = "10c030"
        book.zoom(to: 0.5)
        _ = try await painted(book)
        // A point just inside the left edge of the patch in the sheet's lower right corner.
        IFSurfaceWatch(browser, width - 39.5, height - 25)
        for zoom in [0.8, 1.5, 2.4, 4, 1] {
            book.zoom(to: zoom, corner)
            let paint = try await painted(book)
            XCTAssertEqual(paint.needed, canvas.magnification * scale * canvas.document.sheetFrames[1].width / width, accuracy: 0.02)
            // Longer than the frame is slow: what is wrong shows by then.
            try await Task.sleep(for: .milliseconds(300))
        }
        // A pinch, whose steps come faster than the page can follow.
        for step in 0..<35 { book.zoom(to: pow(1.04, Double(step)), corner) }
        for step in 0..<48 { book.zoom(to: 4 / pow(1.04, Double(step)), corner) }
        _ = try await painted(book)
        try await Task.sleep(for: .milliseconds(300))
        var colors = try book.surface().paint.colors
        XCTAssertGreaterThanOrEqual(colors.count, 6, "Frames were presented at the steps")
        XCTAssertEqual(colors.filter { $0.split(separator: " ")[10] != green }, [], "The sheet’s corner is where it is in every frame")

        book.zoom(to: 9, corner)
        let most = try await painted(book)
        XCTAssertGreaterThanOrEqual(canvas.magnification, 4)
        XCTAssertGreaterThan(most.needed, 8)
        XCTAssertGreaterThanOrEqual(most.density, most.needed - 0.001)
        XCTAssertLessThan(most.width * most.height * 4, 64e6, "A buffer is of the size of the window")
        // The patch's edge is as sharp as the texture: a stretched one has a ramp of pixels there. The ground is a photo, of nearly one color there.
        try await wait(for: "a sharp edge", within: 3) {
            let row = try XCTUnwrap(book.surface().paint.colors.last).split(separator: " ").compactMap { Int($0, radix: 16) }
            func like(_ color: Int) -> Int { row.filter { one in [16, 8, 0].allSatisfy { abs((one >> $0 & 255) - (color >> $0 & 255)) < 24 } }.count }
            return row.count == 17 && like(row[16]) >= 6 && row.count - like(row[16]) - like(row[0]) <= 2
        }

        // Scrolled out of the part that is painted, and back.
        for (x, y) in [(-300.0, -60.0), (-300, -60), (600, 120)] {
            let clip = canvas.contentView
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: x, dy: y)).origin)
            canvas.reflectScrolledClipView(clip)
            let paint = try await painted(book)
            XCTAssertGreaterThanOrEqual(paint.density, paint.needed - 0.001)
            if x < 0 { XCTAssertNotEqual(paint.part, most.part, "The part follows the scroll") }
        }
        try await Task.sleep(for: .milliseconds(200))
        colors = try book.surface().paint.colors
        XCTAssertEqual(colors.filter { $0.split(separator: " ")[10] != green }, [])

        try await inputReachesThePart(of: book, width, height)
        XCTAssertEqual(try book.surface().paint.colors.last?.split(separator: " ")[10], Substring(green))
    }

    /// The pointer, the caret and a dropdown where only a part of the sheet is painted.
    private func inputReachesThePart(of book: BookWindowController, _ width: Double, _ height: Double) async throws {
        let left = width - 130
        try await book.run("""
            const add = (tag, id, css) => { const one = document.createElement(tag); one.id = id; one.style.cssText = 'position:fixed;z-index:9999;' + css; document.body.append(one); return one; };
            const area = add('textarea', 'zoom-text', 'left:\(left)px;top:\(height - 60)px;width:80px;height:24px;font:10px/12px sans-serif');
            area.onmousedown = event => { area.dataset.at = event.clientX + ',' + event.clientY; };
            const select = add('select', 'zoom-select', 'left:\(left)px;top:\(height - 100)px;width:80px;height:20px');
            for (let i = 0; i < 3; i++) select.add(new Option('Choice ' + i, i));
            """)
        try await Task.sleep(for: .milliseconds(200))
        try book.click((left + 30.5) / width, (height - 49.5) / height)
        try await wait(for: "the click where it was", within: 3) { try await book.evaluate("document.querySelector('#zoom-text').dataset.at ?? ''", as: String.self) == "\(Int(left + 30)),\(Int(height - 50))" }
        book.bookWindow.firstResponder?.insertText("Zoom")
        try await wait(for: "the text", within: 3) { try await book.evaluate("document.querySelector('#zoom-text').value", as: String.self) == "Zoom" }
        let client = try XCTUnwrap(book.bookWindow.firstResponder as? NSTextInputClient), browser = try XCTUnwrap(book.browser)
        try await wait(for: "the caret in view", within: 3) {
            let caret = client.firstRect(forCharacterRange: client.selectedRange(), actualRange: nil), screen = book.bookWindow.convertToScreen(browser.convert(browser.bounds, to: nil))
            return client.selectedRange().location == 4 && screen.intersects(caret.insetBy(dx: -1, dy: -1))
        }
        try book.click((left + 40) / width, (height - 90) / height)
        try await wait(for: "the dropdown", within: 3) { let popup = try book.surface().popup; return popup.visible && popup.painted }
        let list = try book.surface().popup.rect
        XCTAssertEqual(list[0], left, accuracy: 3)
        XCTAssertTrue((70..<140).contains(list[2]) && (abs(list[1] - (height - 80)) <= 3 || abs(list[1] + list[3] - (height - 100)) <= 3), "The dropdown is at its control: \(list)")
        try book.click((list[0] + 20) / width, (list[1] + list[3] * 0.85) / height)
        try await wait(for: "the choice", within: 3) { try await book.evaluate("document.querySelector('#zoom-select').value", as: String.self) == "2" }

        // Keys that would scroll the zoomed page, and a focus out of view, leave the part where it is.
        let part = NSRectFromString(try book.surface().paint.part)
        try await book.run("""
            for (const id of ['#zoom-text', '#zoom-select']) document.querySelector(id).remove();
            const far = document.createElement('input'); far.id = 'zoom-far'; far.style.cssText = 'position:fixed;left:5px;top:5px'; document.body.append(far); far.focus();
            """)
        book.bookWindow.firstResponder?.insertText("far")
        try await Task.sleep(for: .milliseconds(300))
        let offset = try await book.evaluate("[visualViewport.offsetLeft, visualViewport.offsetTop]", as: [Double].self)
        XCTAssertEqual(offset[0], part.minX, accuracy: 0.6)
        XCTAssertEqual(offset[1], part.minY, accuracy: 0.6)
        try await book.run("document.querySelector('#zoom-far').remove()")
    }

    /// A text, a photo, the settings of a story and a map: one bar, at one place, however large the sheet is.
    func testTheEditBarStandsAtOnePlaceAtEveryZoom() async throws {
        let folder = try starterBook { project in
            // A map in place of the first panorama.
            var spreads = project["spreads"] as? [[String: Any]] ?? []
            if let at = spreads.firstIndex(where: { $0["definition"] as? String == "panorama" }) { spreads[at] = ["id": "where", "definition": "map", "params": [String: Any](), "boxes": [String: Any]()] }
            project["spreads"] = spreads
        }
        let book = try await settledBook(folder), bar = book.editBar, contents = book.inspector.sections.contents
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1700, height: 1050), display: true)
        var places: Set<[CGFloat]> = []
        for (kind, spread, id) in [(EditBarState.Kind.text, "title", "field:heading"), (.crop, "title", "hero"), (.popover, "turning", "body"), (.element, "where", "map")] {
            book.zoom(to: 1)
            try await show(try XCTUnwrap(book.ids.firstIndex(of: spread)), in: book)
            try await wait(for: "what is on " + spread) { book.inspector.sections.parameters.state.spreadId == spread && !contents.items.isEmpty }
            if kind == .element { try await book.run("await window.__imageflowSheetTest.openEditor({ element: '\(id)' })") }
            else { contents.onSelect?(try XCTUnwrap(contents.items.first { $0.id == id }, id + " among " + contents.items.map(\.id).joined(separator: ", "))) }
            try await wait(for: "the bar of the " + kind.rawValue) { book.editBarState.kind == kind && !bar.isHidden }
            book.bookWindow.contentView?.layoutSubtreeIfNeeded()
            let wide = bar.frame.width
            for zoom in [1, 2.5, 3.6] {
                book.zoom(to: zoom)
                _ = try await painted(book)
                book.bookWindow.contentView?.layoutSubtreeIfNeeded()
                let what = "\(kind.rawValue) at \(zoom)", frame = bar.convert(bar.bounds, to: nil), canvas = book.canvas.convert(book.canvas.bounds, to: nil)
                XCTAssertFalse(bar.isHidden, what)
                XCTAssertEqual(frame.width, wide, what)
                XCTAssertEqual(frame.midX, canvas.midX, accuracy: 1.5, what)
                places.insert([frame.minY - canvas.minY, frame.height])
                // Nothing of the page's own bars shows, which grow with the sheet.
                let own = try await book.evaluate("[...document.querySelectorAll('.edit-popover, .bar-keys > *')].filter(one => getComputedStyle(one).visibility !== 'hidden' && getComputedStyle(one).display !== 'none').map(one => one.className)", as: [String].self)
                XCTAssertEqual(own, [], what)
            }
            bar.pressDone()
            try await wait(for: "the bar goes") { bar.isHidden }
        }
        XCTAssertEqual(places.count, 1, "One place and height above the panel: \(places)")
    }

    /// A heavy sheet is drawn at the new scale long after the page around it, and nothing else changes then: what comes last has to be shown too. The sheets
    /// beside it, which only have previews, are drawn anew where they are looked at.
    func testAHeavySheetIsSharpWhereItIsZoomedInOn() async throws {
        let book = try await settledBook(finelyRuled()), browser = try XCTUnwrap(book.browser), document = book.canvas.document
        EditorPresentation.backingScale = 2
        defer { EditorPresentation.backingScale = nil }
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1700, height: 1050), display: true)
        book.bookWindow.contentView?.layoutSubtreeIfNeeded()
        for zoom in [4, 3.7] {
            book.zoom(to: 1)
            _ = try await painted(book)
            try await Task.sleep(for: .milliseconds(200))
            book.zoom(to: zoom)
            _ = try await painted(book)
            try await wait(for: "sharp lines at \(zoom)", within: 4) { try XCTUnwrap((browser.layer?.sublayers?.first?.contents ?? browser.layer?.contents) as? IOSurface).softness < 4.5 }
        }

        document.scroll(CGPoint(x: document.visibleRect.minX, y: document.sheetFrames[3].midY - document.visibleRect.height / 2))
        try await wait(for: "the sheet in view is drawn as large as it is shown", within: 20) {
            document.detailNeeds.contains { $0.index == 3 } && document.detailNeeds.allSatisfy { $0.isMet(by: document.details[$0.itemID]) }
        }
        XCTAssertEqual(book.active, 1, "It is not selected for that")
        let detail = try XCTUnwrap(document.details[document.sheets[3].id])
        XCTAssertEqual(Double(detail.image.width), Double(detail.pixelWidth * detail.part.width), accuracy: 4)
        XCTAssertLessThan(try detail.image.softness, 4.5)
        book.canvas.resetZoomToFit()
        try await wait(for: "the previews do again") { document.details.isEmpty }
    }

    /// A part that the page paints is the same as in a picture of the page: at the right place, and sharp also right after the scale changed.
    func testAPaintedPartIsThatOfThePicture() async throws {
        let book = try await settledBook(withCanvas())
        defer { EditorPresentation.backingScale = nil }
        func renderer() -> HiddenPagePreviewRenderer { book.engine.makePreviewRenderer(window: book.bookWindow, source: book.editing.pages) }
        for scale in [2.0] {
            EditorPresentation.backingScale = scale
            let painter = renderer(), capturer = renderer()
            capturer.onlyCaptures = true
            func compare(_ index: Int, _ width: CGFloat, _ part: CGRect) async throws {
                let url = book.workspace.previewURLs[index], what = "sheet \(index), \(width) px, \(part), display \(scale)"
                let drawn = try await painter.detail(url: url, part: part, pixelWidth: width), painted = try XCTUnwrap(drawn, what)
                let picture = try await capturer.detail(url: url, part: painted.part, pixelWidth: width), captured = try XCTUnwrap(picture, what)
                XCTAssertEqual(Double(painted.image.width), Double(captured.image.width), accuracy: 1, what)
                let apart = try difference(painted.image, captured.image)
                XCTAssertLessThan(apart, 0.005, what)
            }
            try await compare(2, 3500, CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5))
            try await compare(3, 9000, CGRect(x: 0.5, y: 0.4, width: 0.15, height: 0.3))
            try await compare(3, 5200, CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4))
            XCTAssertFalse(painter.onlyCaptures, "Every part was painted")
            // As when a page does not paint: nothing of the part before is left in a capture.
            painter.onlyCaptures = true
            try await compare(3, 5200, CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4))
            await painter.close()
            await capturer.close()
        }
    }
    /// Every sheet with a picture that is drawn only once, by WebGL as a map is.
    private func withCanvas() throws -> URL {
        let folder = try starterBook(), template = folder.appendingPathComponent("template/index.tsx")
        try (String(contentsOf: template, encoding: .utf8) + """

            if (typeof document !== 'undefined' && document.documentElement) {
              const map = document.createElement('canvas');
              map.width = map.height = 900;
              map.style.cssText = 'position:fixed;left:25%;top:15%;width:35%;height:60%;z-index:9999;pointer-events:none';
              document.documentElement.append(map);
              const gl = map.getContext('webgl');
              if (gl) {
                gl.enable(gl.SCISSOR_TEST);
                for (let n = 0; n < 900; n++) {
                  gl.scissor(n % 30 * 30, Math.floor(n / 30) * 30, 30, 30);
                  gl.clearColor(n % 7 / 7, n % 11 / 11, n % 2, 1);
                  gl.clear(gl.COLOR_BUFFER_BIT);
                }
              }
            }

            """).write(to: template, atomically: true, encoding: .utf8)
        return folder
    }
    /// The share of the pixels that differ plainly.
    private func difference(_ one: CGImage, _ other: CGImage) throws -> Double {
        let width = min(one.width, other.width), height = min(one.height, other.height)
        func pixels(_ image: CGImage) throws -> [UInt8] {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: height - image.height, width: image.width, height: image.height))
            return [UInt8](UnsafeRawBufferPointer(start: context.data, count: width * height * 4))
        }
        let first = try pixels(one), second = try pixels(other)
        return Double(stride(from: 0, to: first.count, by: 4).filter { at in (0..<3).contains { abs(Int(first[at + $0]) - Int(second[at + $0])) > 24 } }.count) / Double(width * height)
    }

    /// As a map is without the network: the preview may be from a time when it could be drawn, and stays.
    func testASheetWhosePicturesFailIsNotLaidOverItsPreview() async throws {
        let folder = try starterBook { project in
            var spreads = project["spreads"] as? [[String: Any]] ?? []
            spreads[2] = ["id": "where", "definition": "map", "params": [String: Any](), "boxes": [String: Any]()]
            project["spreads"] = spreads
        }
        let map = folder.appendingPathComponent("template/map.tsx"), code = try String(contentsOf: map, encoding: .utf8)
        let broken = code.replacingOccurrences(of: "draw={(target) => drawMap(", with: "draw={(target) => target.signal && Promise.reject(new Error('no map')) || drawMap(")
        XCTAssertNotEqual(broken, code)
        try broken.write(to: map, atomically: true, encoding: .utf8)
        let book = try await settledBook(folder), url = try book.workspace.previewURLs[XCTUnwrap(book.ids.firstIndex(of: "where"))]
        let renderer = book.engine.makePreviewRenderer(window: book.bookWindow, source: book.editing.pages)
        let preview = try await renderer.sheet(url: url, pixelWidth: 1200, waitForPictures: true)
        XCTAssertEqual(preview.pictures, .failed)
        let detail = try await renderer.detail(url: url, part: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4), pixelWidth: 5000)
        XCTAssertNil(detail)
        await renderer.close()
    }

    /// The cover has other proportions than the spreads, which are known only once it is drawn: until then it stands there like one of them.
    func testTheCoverStandsInItsOwnProportionsOnceItIsDrawn() async throws {
        let book = try await settledBook(), document = book.canvas.document
        func check(_ what: String) throws {
            for (item, frame) in zip(document.sheets, document.sheetFrames) { XCTAssertEqual(frame.width / frame.height, item.aspectRatio, accuracy: 0.01, what) }
            XCTAssertEqual(book.editorContainer?.frame, try book.expectedEditorFrame(for: XCTUnwrap(book.active)), what)
        }
        try check("Opened")
        // As a cover whose preview in the cache is out of date. This one is nearly like a spread, unlike one with flaps.
        document.sheets[0] = SheetItem(url: document.sheets[0].url, placeholderSize: CGSize(width: 2400, height: 800))
        book.canvas.updateDocumentLayout(preservingViewport: true)
        XCTAssertEqual(document.sheetFrames[0].width / document.sheetFrames[0].height, 3, accuracy: 0.01)
        let middle = document.visibleRect.midY - document.sheetFrames[1].minY
        try book.beginPreviewPass(book.workspace.previewURLs, first: XCTUnwrap(book.active), refreshing: [0])
        try await wait(for: "the cover") { document.sheets[0].isReadable && book.previewTask == nil }
        try check("Drawn")
        XCTAssertEqual(document.visibleRect.midY - document.sheetFrames[1].minY, middle, accuracy: 2, "What is looked at stays where it is")
    }

    /// Twice the print size is far more than 4 times the fit in a small window, and only a small part of the sheet is in view.
    func testTheLiveSheetIsPaintedAtTheLargestZoomOfASmallWindow() async throws {
        let book = try await settledBook()
        EditorPresentation.backingScale = 2
        defer { EditorPresentation.backingScale = nil }
        book.bookWindow.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 800), display: true)
        book.bookWindow.contentView?.layoutSubtreeIfNeeded()
        book.canvas.zoomToActualSize()
        for zoom in [0.5, 0.75, 1] {
            book.zoom(to: book.canvas.maxMagnification * zoom)
            _ = try await painted(book)
        }
        XCTAssertEqual(book.canvas.printZoom, 2, accuracy: 0.01)
        XCTAssertLessThan(try XCTUnwrap(book.browser).visibleRect.width, 300, "The page is 1200 px wide, and Chromium does not show a quarter of it alone")
    }

    /// Fine black lines over every sheet, on much that takes long to draw.
    private func finelyRuled() throws -> URL {
        let folder = try starterBook(), template = folder.appendingPathComponent("template/index.tsx")
        try (String(contentsOf: template, encoding: .utf8) + """

            if (typeof document !== 'undefined' && document.documentElement) {
              const ruled = document.createElement('div'), text = (n: number) => `<text x="${n * 37 % 1100}" y="${n * 53 % 520}" fill="#eee" stroke="#ddd" stroke-width=".3">Heavy ${n}</text>`;
              ruled.style.cssText = 'position:fixed;inset:0;background:#fff;z-index:9999;pointer-events:none';
              ruled.innerHTML = '<svg width="100%" height="100%">' + Array.from({ length: 20000 }, (_, n) => text(n)).join('')
                + Array.from({ length: 400 }, (_, n) => `<rect x="${n * 4}" y="0" width="1" height="100%"/>`).join('') + '</svg>';
              document.documentElement.append(ruled);
            }

            """).write(to: template, atomically: true, encoding: .utf8)
        return folder
    }

    /// Sheets with a picture that takes long to decode, as the terrain below a map does, and that is loaded but not decoded once they are laid out. In the middle of their upper half they are
    /// red or blue.
    private func heavyToDraw() throws -> URL {
        let folder = try starterBook(), template = folder.appendingPathComponent("template/index.tsx")
        try (String(contentsOf: template, encoding: .utf8) + """

            if (typeof document !== 'undefined' && document.documentElement && location.search.includes('view=sheet')) {
              const noise = new OffscreenCanvas(4000, 2600), dots = new ImageData(noise.width, noise.height), values = new Uint32Array(dots.data.buffer);
              for (let n = 0, of = 1; n < values.length; n++) { of = of * 48271 % 2147483647; values[n] = 0xff000000 | of; }
              noise.getContext('2d')!.putImageData(dots, 0, 0);
              const picture = noise.convertToBlob();
              const loads = new Set<Promise<unknown>>();
              // A sheet waits for this before it is laid out. Until then its frame is empty, and is drawn so.
              Object.defineProperty(document.fonts, 'ready', { get: () => Promise.all(loads) });
              new MutationObserver(() => {
                for (const sheet of document.querySelectorAll<HTMLElement>('.if-spread:not([data-heavy])')) {
                  sheet.dataset.heavy = '';
                  const map = document.createElement('div'), image = new Image(), patch = document.createElement('div');
                  // The page decodes the other pictures of a sheet itself before it says that it is ready.
                  map.className = 'if-rendered-image';
                  map.style.cssText = 'position:absolute;inset:0;z-index:9999;pointer-events:none';
                  image.decoding = 'sync';
                  image.style.cssText = 'position:absolute;inset:0;width:100%;height:100%';
                  patch.style.cssText = 'position:absolute;left:40%;top:20%;width:20%;height:40%;background:' + (sheet.closest<HTMLElement>('[data-spread]')?.dataset.spread === 'title' ? '#c81e3c' : '#1464c8');
                  map.append(image, patch);
                  sheet.append(map);
                  loads.add(picture.then((blob) => new Promise((resolve) => {
                    image.onload = image.onerror = resolve;
                    image.src = URL.createObjectURL(blob);
                  })));
                }
              }).observe(document.documentElement, { subtree: true, childList: true });
            }

            """).write(to: template, atomically: true, encoding: .utf8)
        return folder
    }

    /// A green patch in the lower right corner of every live sheet, and 120 ms of work whenever its scale or size is another one.
    private func slowToScale() throws -> URL {
        let folder = try starterBook(), template = folder.appendingPathComponent("template/index.tsx")
        try (String(contentsOf: template, encoding: .utf8) + """

            if (typeof window !== 'undefined' && location.search.includes('view=sheet')) {
              const w: any = window, patch = document.createElement('div'), now = () => [w.innerWidth, w.innerHeight, w.devicePixelRatio].join();
              patch.style.cssText = 'position:fixed;right:0;bottom:0;width:40px;height:40px;background:#10c030;z-index:9999';
              document.documentElement.append(patch);
              let was = now();
              const look = () => {
                if (was !== now()) for (const end = performance.now() + 120; performance.now() < end;);
                was = now();
                w.requestAnimationFrame(look);
              };
              look();
            }

            """).write(to: template, atomically: true, encoding: .utf8)
        return folder
    }
}

private extension CanvasTestCase {
    func settledBook(_ folder: URL? = nil) async throws -> BookWindowController { try await settled(folder ?? starterBook()).book }
    /// A book whose first spread is live and whose sheets are all drawn.
    func settled(_ folder: URL) async throws -> (document: BookDocument, book: BookWindowController) {
        let opened = try await open(folder)
        try await settle(opened.book)
        return opened
    }
    func settle(_ book: BookWindowController) async throws {
        try await wait(for: "the live sheet and all previews", within: 120) {
            // A template that was changed is no longer the app's own, and asks for its sites.
            if book.trustQuestion.isAsking { book.trustQuestion.state?.decline() }
            guard book.bookWindow.attachedSheet == nil, let frame = book.editorContainer?.frame else { return false }
            return book.pending == nil && book.active == book.requested && book.browser?.alphaValue == 1 && book.browser?.layer?.contents != nil
                && book.previewTask == nil && book.canvas.document.sheets.allSatisfy(\.isReadable) && frame == book.expectedEditorFrame(for: book.requested)
        }
    }
    func show(_ sheet: Int, in book: BookWindowController) async throws {
        book.choose(sheet)
        try await settle(book)
        XCTAssertEqual(book.requested, sheet)
    }
    /// Once the surface shows what is in view at the screen's own resolution or better.
    func painted(_ book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws -> SurfaceState.Paint {
        var paint = try book.surface().paint
        try await wait(for: "the surface settles", within: 10, file: file, line: line) {
            paint = try book.surface().paint
            return paint.steady && paint.covers && paint.density > paint.needed - 0.001
        }
        return paint
    }
}

/// What `IFSurfaceDebugState` says.
private struct SurfaceState: Decodable {
    struct Paint: Decodable { let steady, covers: Bool, density, needed, width, height: Double, colors: [String], part: String }
    struct Popup: Decodable { let visible, painted: Bool, rect: [Double] }
    let paint: Paint, popup: Popup
}

private extension BookWindowController {
    var ids: [String] { workspace.sheets?.ids ?? [] }
    /// The page has the outline of what its open editor edits on the canvas.
    var isBoxOpen: Bool { canvas.document.isEditingBox }
    var pageHasKeys: Bool { browser.map { (bookWindow.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false }

    /// The value of an expression in the editor page.
    func evaluate<Value: Decodable>(_ expression: String, as type: Value.Type) async throws -> Value {
        let answer = try await engine.evaluate(XCTUnwrap(browser), "(async () => JSON.stringify(await (\(expression)) ?? null))()")
        return try JSONDecoder().decode(type, from: Data(XCTUnwrap(answer).utf8))
    }
    func run(_ statements: String) async throws { _ = try await evaluate("(async () => { \(statements)\n return true; })()", as: Bool.self) }
    func surface() throws -> SurfaceState { try JSONDecoder().decode(SurfaceState.self, from: Data(XCTUnwrap(IFSurfaceDebugState(XCTUnwrap(browser))).utf8)) }

    func zoom(to zoom: Double, _ at: (Double, Double) = (0.5, 0.5)) {
        guard let browser else { return }
        canvas.magnify(by: zoom / canvas.magnification - 1, atWindowPoint: browser.convert(NSPoint(x: at.0 * browser.bounds.width, y: at.1 * browser.bounds.height), to: nil))
    }
    /// As the wheel does: a scroll on its way ends, the clip view moves, and the selection stays.
    func scroll(to sheet: Int) {
        canvas.document.stopScroll()
        canvas.contentView.scroll(to: CGPoint(x: canvas.contentView.bounds.minX, y: canvas.document.sheetFrames[sheet].minY))
        canvas.reflectScrolledClipView(canvas.contentView)
    }

    /// Events by the way of real ones, past the app's monitors. They go to this window alone, which is not the key one.
    func send(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String) {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map(NSApp.sendEvent)
    }
    func send(_ type: NSEvent.EventType, _ place: NSPoint) { mouse(type, place).map(NSApp.sendEvent) }
    private func mouse(_ type: NSEvent.EventType, _ place: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
    /// A click on a sheet of the canvas, on its preview or in its live editor.
    func clickSheet(_ sheet: Int, _ x: Double = 0.5) throws {
        let document = canvas.document, point = try XCTUnwrap(document.point(in: sheet, x))
        document.ensureRectVisible(NSRect(origin: point, size: CGSize(width: 1, height: 1)), padding: 5)
        let place = document.convert(point, to: nil)
        XCTAssertEqual(bookWindow.contentView?.hitTest(place)?.isDescendant(of: document), true, "The click would miss the canvas")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { send(type, place) }
    }
    /// A click in the live sheet, at parts of its size, as its view gets it.
    func click(_ x: Double, _ y: Double) throws {
        let view = try XCTUnwrap(browser), place = view.convert(NSPoint(x: x * view.bounds.width, y: y * view.bounds.height), to: nil)
        XCTAssertTrue(bookWindow.contentView?.hitTest(place) === view, "The click would miss the live sheet")
        mouse(.leftMouseDown, place).map(view.mouseDown)
        mouse(.leftMouseUp, place).map(view.mouseUp)
    }
}

private extension IOSurface {
    var softness: Double {
        lock(options: .readOnly, seed: nil)
        defer { unlock(options: .readOnly, seed: nil) }
        return ImageFlowAppTests.softness(of: baseAddress.assumingMemoryBound(to: UInt8.self) + height / 2 * bytesPerRow, width)
    }
}
private extension CGImage {
    var softness: Double {
        get throws {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(self, in: CGRect(x: 0, y: -height / 2, width: width, height: height))
            return try ImageFlowAppTests.softness(of: XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self), width)
        }
    }
}
/// How many pixels of a row are neither dark nor light, for each line of `finelyRuled` in it. At 4 times the fit a sharp line has one or two on each side, a stretched one more.
private func softness(of row: UnsafePointer<UInt8>, _ width: Int) -> Double {
    let values = (0..<width).map { row[$0 * 4 + 1] }
    let lines = zip(values, values.dropFirst()).filter { $0 >= 128 && $1 < 128 }.count
    return lines > 20 ? Double(values.filter { (20...205).contains($0) }.count) / Double(lines) : .infinity
}

private extension SheetDocumentView {
    func point(in sheet: Int, _ x: Double = 0.5, _ y: Double = 0.5) -> CGPoint? {
        guard sheetFrames.indices.contains(sheet) else { return nil }
        let frame = sheetFrames[sheet]
        return CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
    }
}
#endif
