#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowMacViews
import ImageFlowPageChannel
import ImageFlowUI
import IOSurface
import XCTest

/// The live sheet, which Chromium draws off screen: what is painted and where the pointer is (mac/checks/surface.mjs), cursors, context menus and dropdowns (popups.mjs),
/// the keyboard and input methods in the page (text-input.mjs) and in a frame of the template (template-text.mjs), and the process that template code has for itself
/// (template-process.mjs). Events go to the view itself: the app is in the background, and no window of it has the keyboard.
@MainActor
final class SurfaceInputAndPopupsAppTests: AppTestCase {
    override class var sheets: Set<String>? { ["title", "coast", "still"] }

    private typealias Point = (x: Double, y: Double)

    // MARK: The surface

    func testTheSurfaceIsPaintedForEachZoomAndThePageNeverLearnsOfIt() async throws {
        let book = try await titlePage(), browser = try XCTUnwrap(book.browser)
        func layout() async throws -> [Double] {
            try await book.evaluate("(() => { const { width, height } = document.querySelector('iframe.canvas-live-frame[data-current]').getBoundingClientRect(); return [innerWidth, innerHeight, width, height, devicePixelRatio]; })()", as: [Double].self)
        }
        let first = try await layout()
        XCTAssertEqual(first.last, 2)
        try await book.run("""
            const patch = document.createElement('div');
            patch.style.cssText = 'position:fixed;top:20%;left:20%;width:10%;height:10%;background:#ff0000;z-index:2147483647';
            document.body.append(patch);
            """)
        var widths: Set<Int> = []
        for zoom in [0.6, 2.8, 1.1, 2.3, 1] {
            book.zoom(to: zoom)
            let frame = browser.convert(browser.bounds, to: book.canvas.document), expected = book.expectedEditorFrame(for: book.requested)
            for (one, other) in [(frame.minX, expected.minX), (frame.minY, expected.minY), (frame.width, expected.width), (frame.height, expected.height)] { XCTAssertEqual(one, other, accuracy: 0.001, "Off its sheet at \(zoom)") }
            try await painted(book)
            let now = try await layout()
            XCTAssertEqual(now, first, "The layout moved at \(zoom)")
            // A known pixel, read back from the layer's own IOSurface.
            try await wait(for: "the red patch at \(zoom)", within: 5) { book.pixel(0.25, 0.25) == [255, 0, 0, 255] }
            widths.insert(try XCTUnwrap(browser.layer?.contents as? IOSurface).width)
        }
        XCTAssertGreaterThan(widths.count, 1, "Zoom changes the resolution")
    }

    func testClicksKeysAndADragReachAFieldWhereItIs() async throws {
        let book = try await titlePage(), width = try await book.evaluate("innerWidth", as: Double.self)
        try await book.run("""
            const input = document.createElement('input');
            input.id = 'surface-input';
            input.style.cssText = 'position:fixed;inset:0;margin:auto;width:200px;height:50px;box-sizing:border-box;padding:0 8px;z-index:2147483647';
            input.onclick = e => input.dataset.x = e.clientX;
            document.body.append(input);
            """)
        try await Task.sleep(for: .milliseconds(150))
        func value() async throws -> String { try await book.evaluate("document.querySelector('#surface-input').value", as: String.self) }
        try book.click((0.5, 0.5))
        try await wait(for: "the click", within: 5) { try await book.evaluate("document.activeElement?.id === 'surface-input' && 'x' in document.activeElement.dataset", as: Bool.self) }
        let x = try await book.evaluate("Number(document.querySelector('#surface-input').dataset.x)", as: Double.self)
        XCTAssertEqual(x, width / 2)
        book.key("a", 0)
        try await wait(for: "a typed key", within: 5) { try await value() == "a" }
        book.key("\u{7F}", 51)
        try await wait(for: "Delete", within: 5) { try await value() == "" }
        book.mark("Grue")
        try await wait(for: "the composition", within: 5) { try book.input().marked?.length == 4 }
        book.insert("Grüezi")
        try await wait(for: "its end", within: 5) { let isOver = try book.input().marked == nil; return try await value() == "Grüezi" && isOver }

        // Through the transformed view: a drag from before the first letter past the last, and a key over what it selected. Chromium first has to have the zoomed page.
        book.zoom(to: 1.5)
        try await painted(book)
        try book.mouse(.leftMouseDown, (0.42, 0.5))
        for x in [0.43, 0.46, 0.5, 0.55] { try book.mouse(.leftMouseDragged, (x, 0.5)) }
        try book.mouse(.leftMouseUp, (0.55, 0.5))
        try await wait(for: "all of it selected", within: 5) { try await book.evaluate("[document.querySelector('#surface-input').selectionStart, document.querySelector('#surface-input').selectionEnd]", as: [Int].self) == [0, 6] }
        book.key("b", 11)
        try await wait(for: "a key over the selection", within: 5) { try await value() == "b" }
    }

    /// Starter title page: the photo fills the right page, with the heading near its foot.
    func testAnOpenEditorStaysWhereItIsAtEachZoom() async throws {
        let book = try await titlePage()
        func box() async throws -> [Double] {
            try await book.evaluate("(() => { const box = document.querySelector('.crop-editor, .inline-text-editor.showing')?.getBoundingClientRect(); return box ? [box.x, box.y, box.width, box.height] : []; })()", as: [Double].self)
        }
        for (kind, y) in [(EditBarState.Kind.crop, 0.32), (.text, 0.83)] {
            try book.click((0.73, y))
            var start: [Double] = []
            // The text frame reports its measured height after it is ready.
            try await wait(for: "the editor of the " + kind.rawValue, within: 10) {
                let before = start
                try await Task.sleep(for: .milliseconds(60))
                start = try await box()
                return book.editBarState.kind == kind && start.count == 4 && start == before && start[2] > 0
            }
            for zoom in [2.5, 0.9, 1.8, 1] {
                book.zoom(to: zoom)
                try await painted(book)
                try await Task.sleep(for: .milliseconds(100))
                let now = try await box()
                XCTAssertEqual(book.editBarState.kind, kind)
                // Blink rounds fractional glyph positions differently at different scales.
                XCTAssertTrue(now.count == 4 && zip(now, start).allSatisfy { abs($0 - $1) < 0.1 }, "\(kind.rawValue) moved at \(zoom): \(start) to \(now)")
            }
            book.performEditBarAction("done", nil)
            try await wait(for: "it is closed", within: 10) { let isGone = try await box().isEmpty; return isGone && book.editBarState.kind == .none }
        }
    }

    // MARK: The pointer, menus and dropdowns

    func testTheCursorIsThatOfWhatIsUnderThePointer() async throws {
        let book = try await titlePage()
        let cursors = [("pointer", "hand"), ("text", "ibeam"), ("crosshair", "cross"), ("nwse-resize", "northwest-southeast-resize"), ("ew-resize", "east-west-resize"), ("grab", "grab"), ("none", "none"), ("not-allowed", "not-allowed")]
        try await book.run("""
            \(cursors.map(\.0)).forEach((cursor, i) => {
              const probe = document.createElement('div');
              probe.style.cssText = 'position:fixed;z-index:2147483646;left:2%;width:6%;height:3%;background:#09f;top:' + (22 + i * 5) + '%;cursor:' + cursor;
              document.body.append(probe);
            });
            """)
        try await Task.sleep(for: .milliseconds(150))
        for (index, (css, name)) in cursors.enumerated() {
            try book.mouse(.mouseMoved, (0.05, 0.235 + Double(index) * 0.05))
            try await wait(for: "the cursor " + css, within: 5) { try book.surface().cursor == name }
        }
    }

    /// The native menu waits for its answer, and the app goes on meanwhile.
    func testTheContextMenuOfAFieldRunsItsCommands() async throws {
        let (paste, selectAll) = (114, 117), book = try await titlePage(), browser = try XCTUnwrap(book.browser)
        try await book.run("""
            window.__contextmenus = 0;
            const place = (one, id, top) => { one.id = id; one.style.cssText = 'position:fixed;z-index:2147483646;left:20%;width:20%;height:5%;background:#fff;top:' + top; document.body.append(one); return one; };
            const input = place(document.createElement('input'), 'popup-input', '23%');
            input.value = 'hello world';
            input.addEventListener('contextmenu', () => window.__contextmenus++);
            place(document.createElement('div'), 'popup-custom', '33%').addEventListener('contextmenu', e => { e.preventDefault(); window.__contextmenus++; });
            place(document.createElement('div'), 'popup-blank', '43%');
            """)
        try await Task.sleep(for: .milliseconds(150))
        func rightClick(_ y: Double) throws { for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] { try book.mouse(type, (0.3, y)) } }
        func heard() async throws -> Int { try await book.evaluate("window.__contextmenus", as: Int.self) }

        try rightClick(0.255)
        try await wait(for: "the menu", within: 5) { try book.surface().menu.open }
        let menu = try book.surface().menu, ids = menu.items.map(\.id)
        XCTAssertTrue(ids.contains(paste) && ids.contains(selectAll), "\(menu.items)")
        XCTAssertEqual(menu.items.filter { $0.title.isEmpty || $0.title.contains("&") }.map(\.id), [], "Without a title, or with the mark of a key")
        XCTAssertTrue(Set(ids).isDisjoint(with: 100...104), "No navigation")
        let once = try await heard()
        XCTAssertEqual(once, 1, "The page hears of it, and answers while the menu waits")
        XCTAssertTrue(IFSurfaceChooseMenuItem(browser, Int32(selectAll)))
        try await wait(for: "all selected", within: 5) { try await book.evaluate("(({ id, selectionStart, selectionEnd }) => [id, selectionStart, selectionEnd].join())(document.activeElement)", as: String.self) == "popup-input,0,11" }
        XCTAssertFalse(try book.surface().menu.open)

        try rightClick(0.255)
        try await wait(for: "the second menu", within: 5) { try book.surface().menu.open }
        XCTAssertTrue(IFSurfaceChooseMenuItem(browser, -1))
        XCTAssertFalse(try book.surface().menu.open)
        XCTAssertFalse(IFSurfaceChooseMenuItem(browser, Int32(selectAll)), "There is no menu to choose in")
        let text = try await book.evaluate("document.getElementById('popup-input').value", as: String.self)
        XCTAssertEqual(text, "hello world")

        // A page that handles the click itself gets no native menu, and neither does empty ground.
        let shows = try book.surface().menu.shows
        for (name, y) in [("popup-custom", 0.355), ("popup-blank", 0.455)] {
            try rightClick(y)
            try await Task.sleep(for: .milliseconds(250))
            let now = try book.surface().menu
            XCTAssertTrue(!now.open && now.shows == shows, name + " showed a menu")
        }
        let all = try await heard()
        XCTAssertEqual(all, 3)
        XCTAssertNil(NSApp.modalWindow)
    }

    func testADropdownOpensInTheSheetAtEachZoomAndTakesClicksAndKeys() async throws {
        let book = try await bookWithDropdowns()
        for zoom in [1, 2.3, 0.7] {
            book.zoom(to: zoom, (0.6, 0.335))
            try await painted(book)
            // Chromium closes what is open when the resolution changes, so not before the page has settled.
            try await Task.sleep(for: .milliseconds(200))
            try await choose("popup-small", "a", in: book)
            let list = try await openDropdown(0.335, in: book)
            // Five options share the height of the list. This is the fourth.
            try book.click(at((list.minX + list.width / 2, list.minY + list.height * 0.7), in: book))
            try await wait(for: "the choice at \(zoom)", within: 5) { try await self.chosen("popup-small", in: book) == "d" }
            try await wait(for: "the list closes", within: 5) { try !book.surface().popup.visible }
        }
        book.zoom(to: 1)
        try await painted(book)
        // Keys go to the list and not to the editor below it.
        try await choose("popup-small", "a", in: book)
        _ = try await openDropdown(0.335, in: book)
        book.key("\u{F701}", 125)
        book.key("\r", 36)
        try await wait(for: "the choice of the keys", within: 5) { try await self.chosen("popup-small", in: book) == "b" }
        try await wait(for: "the list closes", within: 5) { try !book.surface().popup.visible }
    }

    func testTheWheelAClickElsewhereAndZoomEndADropdown() async throws {
        let book = try await bookWithDropdowns(), browser = try XCTUnwrap(book.browser), size = browser.bounds.size
        // Over a long list the wheel scrolls it; elsewhere it closes the list and is the canvas's.
        let list = try await openDropdown(0.625, in: book), middle = CGPoint(x: list.midX, y: list.midY)
        XCTAssertTrue(IFSurfaceWheelAt(browser, inView(middle, of: book), 0, -400, true, 0))
        try await Task.sleep(for: .milliseconds(300))
        try book.click(at((middle.x, middle.y), in: book))
        try await wait(for: "a choice", within: 5) { try await self.chosen("popup-long", in: book) != "0" }
        let row = try await chosen("popup-long", in: book)
        XCTAssertGreaterThan(Int(row) ?? 0, 18, "The list did not scroll")
        try await wait(for: "the list closes", within: 5) { try !book.surface().popup.visible }

        func closes(_ how: String, _ act: () throws -> Void) async throws {
            try act()
            try await wait(for: how + " closes the list", within: 5) { try !book.surface().popup.visible }
            XCTAssertFalse(try book.surface().popup.layerHasContents, "A closed list keeps its picture")
        }
        _ = try await openDropdown(0.625, in: book)
        try await closes("the wheel elsewhere") { XCTAssertFalse(IFSurfaceWheelAt(browser, NSPoint(x: size.width * 0.9, y: size.height * 0.1), 0, -50, true, 0)) }
        _ = try await openDropdown(0.335, in: book)
        try await closes("the app") { IFDismissPopup(browser) }
        _ = try await openDropdown(0.335, in: book)
        try await closes("a click in the status bar") {
            let place = book.statusBar.convert(NSPoint.zero, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { NSApp.sendEvent(try XCTUnwrap(book.event(type, place))) }
        }
        _ = try await openDropdown(0.335, in: book)
        let before = try book.surface().paint.density
        try await closes("a zoom") { book.zoom(to: 2.9) }
        try await painted(book)
        XCTAssertNotEqual(try book.surface().paint.density, before)
    }

    // MARK: Text in the page

    func testKeysAndCommandsInAField() async throws {
        let book = try await titlePage(), kept = Clipboard()
        defer { kept.restore() }
        try await book.run("""
            window.__keys = [];
            const area = document.createElement('textarea');
            area.id = 'text-area';
            area.style.cssText = 'position:fixed;inset:0;margin:auto;width:320px;height:120px;z-index:2147483647;font:16px/20px sans-serif';
            for (const type of ['keydown', 'keypress']) area.addEventListener(type, e => window.__keys.push([type, e.key, e.metaKey, e.isComposing].join()));
            // The page has ⌘B for itself and, while told to, ⌘Z, as the rich text editor has its own Undo.
            area.addEventListener('keydown', e => { if (e.metaKey && (e.key === 'b' || (e.key === 'z' && area.dataset.ownUndo))) e.preventDefault(); });
            document.body.append(area);
            """)
        struct Area: Decodable { let value: String, start, end: Int, focused: Bool }
        func area() async throws -> Area { try await book.evaluate("(area => ({ value: area.value, start: area.selectionStart, end: area.selectionEnd, focused: document.activeElement === area }))(document.querySelector('#text-area'))", as: Area.self) }
        func has(_ value: String, _ what: String) async throws { try await wait(for: what, within: 5) { try await area().value == value } }
        func selects(_ start: Int, _ end: Int, _ what: String) async throws { try await wait(for: what, within: 5) { let now = try await area(); return now.start == start && now.end == end } }
        let (left, right) = ("\u{F702}", "\u{F703}")
        try await Task.sleep(for: .milliseconds(150))
        try book.click((0.5, 0.5))
        try await wait(for: "the focus", within: 5) { try await area().focused }

        // Characters arrive as keydown and keypress, Return as a line break.
        book.key("a", 0)
        book.key("b", 11)
        try await has("ab", "typed characters")
        book.key("\r", 36)
        book.key("c", 8)
        try await has("ab\nc", "Return")
        try await wait(for: "the caret", within: 5) { let now = try book.input(); return now.selection == NSRange(location: 4, length: 0) && now.isCaretInView }
        // Chromium says what is selected, and its text.
        book.key(left, 123, .shift)
        try await wait(for: "⇧←", within: 5) { let now = try book.input(); return now.selection == NSRange(location: 3, length: 1) && now.selected == "c" }
        book.key("\u{7F}", 51)
        try await has("ab\n", "Delete over the selection")
        // Steps by words and lines come from Blink's key bindings for the Mac.
        book.insert("one two")
        try await has("ab\none two", "inserted text")
        book.key(left, 123, .option)
        try await selects(7, 7, "⌥←")
        book.key(left, 123, .command)
        try await selects(3, 3, "⌘←")

        // A key with ⌘ that the page handles reaches it once, and only as keydown.
        try await book.run("window.__keys.length = 0")
        book.key("b", 11, .command)
        try await wait(for: "⌘B", within: 5) { try await !book.evaluate("window.__keys", as: [String].self).isEmpty }
        let keys = try await book.evaluate("window.__keys.filter((key) => key.split(',')[1] === 'b')", as: [String].self)
        XCTAssertEqual(keys, ["keydown,b,true,false"])

        // What it leaves alone is the Edit menu's.
        let text = "ab\none two"
        book.key("a", 0, .command)
        try await selects(0, 10, "⌘A")
        book.key("c", 8, .command)
        try await wait(for: "⌘C", within: 5) { NSPasteboard.general.string(forType: .string) == text }
        book.key(right, 124)
        try await selects(10, 10, "→")
        book.key("v", 9, .command)
        try await has(text + text, "⌘V")
        book.key("z", 6, .command)
        try await has(text, "⌘Z")
        book.key("Z", 6, [.command, .shift])
        try await has(text + text, "⇧⌘Z")
        try await book.run("document.querySelector('#text-area').dataset.ownUndo = '1'")
        book.key("z", 6, .command)
        try await Task.sleep(for: .milliseconds(300))
        let own = try await area().value
        XCTAssertEqual(own, text + text, "A page that takes ⌘Z itself has no other Undo as well")
        XCTAssertNil(book.editing.undoLabel, "None of this was the book's")
    }

    func testAnInputMethodComposesInThePage() async throws {
        let book = try await titlePage()
        func field(_ make: String) async throws {
            try await book.run("""
                document.querySelector('#text-field')?.remove();
                \(make)
                field.id = 'text-field';
                field.style.cssText = 'position:fixed;inset:0;margin:auto;width:320px;height:60px;z-index:2147483647;font:16px/20px sans-serif;background:#fff';
                document.body.append(field);
                """)
            try await Task.sleep(for: .milliseconds(150))
            try book.click((0.5, 0.5))
            try await wait(for: "the focus", within: 5) { try await book.evaluate("document.activeElement?.id === 'text-field'", as: Bool.self) }
        }
        try await field("const field = document.createElement('textarea');")
        book.mark("に")
        try await wait(for: "the first marked text", within: 5) { let now = try book.input(); return now.marked?.length == 1 && now.isCaretInView }
        book.mark("にほ")
        try await wait(for: "the next, with the caret at its end", within: 5) { let now = try book.input(); return now.marked?.length == 2 && now.selection.location == 2 && now.isCaretInView }
        book.insert("日本")
        try await wait(for: "the end of the composition", within: 5) {
            let now = try book.input()
            return try await book.evaluate("document.querySelector('#text-field').value", as: String.self) == "日本" && now.marked == nil && now.selection.location == 2
        }

        // In text of a page an input method reads what is before the caret, which goes with the text.
        try await field("const field = document.createElement('div'); field.contentEditable = 'true';")
        book.insert("hello")
        try await wait(for: "the text before the caret", within: 5) { let now = try book.input(); return now.selection.location == 5 && now.before == "hello" }
        let short = try book.input()
        book.insert(" world")
        try await wait(for: "the text before the caret", within: 5) { let now = try book.input(); return now.selection.location == 11 && now.before == "world" && now.isCaretInView }
        XCTAssertGreaterThan(try book.input().caret.minX, short.caret.minX + 10, "The caret follows the text")
    }

    // MARK: Text in a frame of the template

    /// The heading that is edited on the page: typed, inserted, replaced and composed text, and what an input method reads there.
    func testAnInputMethodComposesInAFrameOfTheTemplate() async throws {
        let book = try await titlePage(), heading = "Along the coast"
        func draft() async throws -> String { try await book.evaluate("window.__imageflowEditBar.getState().draft?.text ?? ''", as: String.self) }
        /// Waits until the heading has this text and the input method is told this state.
        @discardableResult
        func becomes(_ what: String, _ text: String, _ caret: Int, _ before: String, marked: Int? = nil, line: UInt = #line) async throws -> TextInput {
            try await wait(for: what + ": the text", within: 5, line: line) { try await draft() == text }
            try await wait(for: what + ": what the input method reads", within: 5, line: line) {
                let now = try book.input()
                return now.selection == NSRange(location: caret, length: 0) && now.before == before && now.isCaretInView && now.marked?.length == marked
            }
            return try book.input()
        }
        try book.click((0.73, 0.83))
        try await wait(for: "the heading selected in its editor", within: 10) { (try? book.input().selected) == heading }
        let element = try await book.evaluate("document.activeElement?.tagName", as: String.self)
        XCTAssertEqual(element, "IFRAME", "The heading is edited in a frame")

        book.key("\u{F703}", 124)
        try await becomes("Right", heading, 15, "coast")
        book.key("a", 0)
        try await becomes("A typed key", heading + "a", 16, "oasta")
        book.insert("TXT")
        try await becomes("Inserted text", heading + "aTXT", 19, "taTXT")
        // Kept as it was composed, the text stands where it stood: so the caret then says where the composition had to be.
        book.mark("にほ")
        let marked = try await becomes("Marked text", heading + "aTXTにほ", 21, "にほ", marked: 2)
        book.insert("にほ")
        let kept = try await becomes("The composition kept", heading + "aTXTにほ", 21, "TXTにほ")
        for (one, other) in [(marked.caret.minX, kept.caret.minX), (marked.caret.minY, kept.caret.minY), (marked.caret.width, kept.caret.width), (marked.caret.height, kept.caret.height)] { XCTAssertEqual(one, other, accuracy: 2) }
        // As long as what was composed, so the caret keeps its offset and Chromium reports no other selection.
        book.mark("かな")
        try await becomes("Marked again", heading + "aTXTにほかな", 23, "かな", marked: 2)
        book.insert("仮名")
        try await becomes("A composition of the same length", heading + "aTXTにほ仮名", 23, "Tにほ仮名")
        book.mark("に")
        try await becomes("Marked a third time", heading + "aTXTにほ仮名に", 24, "に", marked: 1)
        book.insert("日本語")
        try await becomes("A longer composition", heading + "aTXTにほ仮名日本語", 26, "仮名日本語")
        book.mark("xy")
        try await becomes("Marked before it is dropped", heading + "aTXTにほ仮名日本語xy", 28, "xy", marked: 2)
        book.mark("")
        try await becomes("A dropped composition", heading + "aTXTにほ仮名日本語", 26, "仮名日本語")
        // An accent menu replaces the letter before the caret, which stays at its offset too.
        book.insert("é", over: NSRange(location: 25, length: 1))
        try await becomes("A replaced letter", heading + "aTXTにほ仮名日本é", 26, "仮名日本é")

        let whole = heading + "aTXTにほ仮名日本é"
        book.key("a", 0, .command)
        try await wait(for: "⌘A", within: 5) { let now = try book.input(); return now.selected == whole && now.selection == NSRange(location: 0, length: (whole as NSString).length) }
        book.performEditBarAction("done", nil)
        try await wait(for: "the heading is saved") { let isOpen = try await book.evaluate("document.querySelector('.inline-text-editor.showing') !== null", as: Bool.self); return !isOpen && book.editing.undoLabel != nil }
    }

    // MARK: The process of the template

    /// A layout that computes for 4 s in the live sheet's frame holds up neither the page nor what the app asks it: the frame is of another origin, and the
    /// app's `Origin-Agent-Cluster` gives it a process of its own.
    func testTemplateCodeThatComputesHoldsUpOnlyItsOwnProcess() async throws {
        let folder = try starterBook(), template = folder.appendingPathComponent("template/index.tsx"), source = try String(contentsOf: template, encoding: .utf8)
        let line = "  const { document, pageNumbers: page } = context;\n", busy = 4.0
        XCTAssertTrue(source.contains(line), "The line of the starter template after which the slow code goes")
        // Once in each document of the live editor's frames: previews and the reading of the template stay fast.
        try source.replacingOccurrences(of: line, with: line + """
              const view = globalThis as any;
              if (view.parent !== view && !view.burnt && (context as any).spread === 'still' && /view=sheet/.test(view.location?.search ?? '')) {
                view.burnt = true;
                for (const end = Date.now() + \(Int(busy * 1000)); Date.now() < end;) { /* a layout that takes long */ }
                view.parent.postMessage({ slow: true, cluster: view.originAgentCluster }, '*');
              }

            """).write(to: template, atomically: true, encoding: .utf8)
        let book = try await settled(folder), page = try XCTUnwrap(book.page)
        try await book.run("""
            const watch = window.__stuck = { longest: 0, last: performance.now(), done: false, cluster: false };
            addEventListener('message', ({ data }) => { if (data?.slow) { watch.done = true; watch.cluster = data.cluster; } });
            watch.timer = setInterval(() => { const now = performance.now(); watch.longest = Math.max(watch.longest, now - watch.last); watch.last = now; }, 5);
            """)
        let started = ProcessInfo.processInfo.systemUptime
        var slowest = 0.0
        book.sidebar.model.onSelect?(try XCTUnwrap(book.sidebar.state?.ids.firstIndex(of: "still")))
        try await wait(for: "the slow sheet", within: 60) {
            let asked = ProcessInfo.processInfo.systemUptime
            _ = try await page.request(PageAsksPing(text: "ping"))
            slowest = max(slowest, ProcessInfo.processInfo.systemUptime - asked)
            return try await book.evaluate("window.__stuck.done && document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread === 'still'", as: Bool.self)
        }
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - started, busy, "The layout did not take its time, so this shows nothing")
        struct Stuck: Decodable { let longest: Double, cluster: Bool }
        let stuck = try await book.evaluate("(clearInterval(window.__stuck.timer), window.__stuck)", as: Stuck.self)
        XCTAssertTrue(stuck.cluster, "The frame has no agent cluster of its own origin")
        // In one process with the frame it would be all of the 4 s.
        XCTAssertLessThan(stuck.longest / 1000, busy / 2, "The page was stuck")
        XCTAssertLessThan(slowest, busy / 2, "The page answered late")
    }

    // MARK: Dropdowns

    private func bookWithDropdowns() async throws -> BookWindowController {
        let book = try await titlePage()
        try await book.run("""
            const add = (id, top, values) => { const one = document.createElement('select'); one.id = id; for (const [text, value] of values) one.add(new Option(text, value));
              one.style.cssText = 'position:fixed;z-index:2147483646;left:50%;width:20%;height:5%;top:' + top; document.body.append(one); };
            add('popup-small', '31%', ['a', 'b', 'c', 'd', 'e'].map(one => [one, one]));
            add('popup-long', '60%', Array.from({ length: 80 }, (_, i) => ['row ' + i, String(i)]));
            """)
        try await Task.sleep(for: .milliseconds(150))
        return book
    }
    private func choose(_ id: String, _ value: String, in book: BookWindowController) async throws { try await book.run("document.getElementById('\(id)').value = '\(value)'") }
    private func chosen(_ id: String, in book: BookWindowController) async throws -> String { try await book.evaluate("document.getElementById('\(id)').value", as: String.self) }
    /// Opens the one at this height by a click, and answers where its list is on the page.
    private func openDropdown(_ y: Double, in book: BookWindowController) async throws -> CGRect {
        try book.click((0.6, y))
        try await wait(for: "the list", within: 5) { let popup = try book.surface().popup; return popup.visible && popup.painted && popup.layerHasContents }
        let popup = try book.surface().popup, list = CGRect(x: popup.rect[0], y: popup.rect[1], width: popup.rect[2], height: popup.rect[3]), size = try await book.evaluate("[innerWidth, innerHeight]", as: [Double].self)
        XCTAssertTrue(list.width > 20 && list.height > 20, "An empty list")
        XCTAssertTrue(CGRect(x: -1, y: -1, width: size[0] + 2, height: size[1] + 2).contains(list), "The list leaves the sheet: \(list)")
        XCTAssertEqual(popup.pixels[0] / list.width, popup.pixels[1] / list.height, accuracy: 0.05, "Its picture is stretched")
        XCTAssertFalse(popup.layerHidden)
        pageSize = CGSize(width: size[0], height: size[1])
        return list
    }
    private var pageSize = CGSize.zero
    /// A place of the page in parts of its size.
    private func at(_ place: (Double, Double), in book: BookWindowController) -> (Double, Double) { (place.0 / pageSize.width, place.1 / pageSize.height) }
    private func inView(_ place: CGPoint, of book: BookWindowController) -> NSPoint {
        let size = book.browser?.bounds.size ?? .zero
        return NSPoint(x: place.x / pageSize.width * size.width, y: place.y / pageSize.height * size.height)
    }
}

private extension SurfaceInputAndPopupsAppTests {
    func settled(_ folder: URL) async throws -> BookWindowController {
        let book = try await open(folder).book
        try await wait(for: "the live sheet and all previews", within: 120) {
            // A template that was changed is no longer the app's own, and asks for its sites.
            if book.trustQuestion.isAsking { book.trustQuestion.state?.decline() }
            guard book.bookWindow.attachedSheet == nil, book.pending == nil, book.active == book.requested, book.browser?.alphaValue == 1, book.browser?.layer?.contents != nil,
                  book.page?.isConnected == true, book.previewTask == nil, book.canvas.document.sheets.allSatisfy(\.isReadable) else { return false }
            return book.editorContainer?.frame == book.expectedEditorFrame(for: book.requested)
        }
        return book
    }
    /// The starter book, with its title page live.
    func titlePage() async throws -> BookWindowController {
        let book = try await settled(starterBook())
        XCTAssertEqual(book.selectedSpread, "title", "A book opens on its first spread")
        try await wait(for: "the frame of the title page") { try await book.evaluate("document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread ?? ''", as: String.self) == "title" }
        try await painted(book)
        return book
    }
    /// Waits until the surface shows what is in view at the screen's own resolution or better.
    func painted(_ book: BookWindowController, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait(for: "the surface settles", within: 10, file: file, line: line) {
            let paint = try book.surface().paint
            return paint.steady && paint.covers && paint.density > paint.needed - 0.001
        }
    }
}

/// What `IFSurfaceDebugState` says.
private struct SurfaceState: Decodable {
    struct Paint: Decodable { let steady, covers: Bool, density, needed: Double }
    struct Popup: Decodable { let visible, painted, layerHidden, layerHasContents: Bool, rect, pixels: [Double] }
    struct Menu: Decodable {
        struct Item: Decodable { let id: Int, title: String }
        let open: Bool, shows: Int, items: [Item]
    }
    let cursor: String, paint: Paint, popup: Popup, menu: Menu
}

/// What an input method reads. `before`: up to five characters before the selection.
private struct TextInput {
    let selection: NSRange, marked: NSRange?, selected, before: String, caret: NSRect, isCaretInView: Bool
}

/// All that is on the clipboard, which belongs to the user of this Mac.
@MainActor
private struct Clipboard {
    private let items = (NSPasteboard.general.pasteboardItems ?? []).map { item in item.types.compactMap { type in item.data(forType: type).map { (type, $0) } } }
    func restore() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(items.map { kept in
            let item = NSPasteboardItem()
            for (type, data) in kept { item.setData(data, forType: type) }
            return item
        })
    }
}

private extension BookWindowController {
    /// The value of an expression in the editor page.
    func evaluate<Value: Decodable>(_ expression: String, as type: Value.Type) async throws -> Value {
        let answer = try await engine.evaluate(XCTUnwrap(browser), "(async () => JSON.stringify(await (\(expression)) ?? null))()")
        return try JSONDecoder().decode(type, from: Data(XCTUnwrap(answer).utf8))
    }
    func run(_ statements: String) async throws { _ = try await evaluate("(async () => { \(statements)\n return true; })()", as: Bool.self) }
    func surface() throws -> SurfaceState { try JSONDecoder().decode(SurfaceState.self, from: Data(XCTUnwrap(IFSurfaceDebugState(XCTUnwrap(browser))).utf8)) }

    /// `at`, here and below: parts of the size of the live sheet, from its upper left.
    private func place(_ at: (Double, Double)) throws -> NSPoint {
        let view = try XCTUnwrap(browser)
        return view.convert(NSPoint(x: at.0 * view.bounds.width, y: at.1 * view.bounds.height), to: nil)
    }
    func zoom(to zoom: Double, _ at: (Double, Double) = (0.5, 0.5)) {
        guard let place = try? place(at) else { return }
        canvas.magnify(by: zoom / canvas.magnification - 1, atWindowPoint: place)
    }
    /// Red, green, blue and alpha of the picture that the layer has of the sheet.
    func pixel(_ x: Double, _ y: Double) -> [UInt8] {
        guard let surface = browser?.layer?.contents as? IOSurface, surface.lock(options: .readOnly, seed: nil) == 0 else { return [] }
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let bytes = surface.baseAddress.advanced(by: Int(Double(surface.height) * y) * surface.bytesPerRow + Int(Double(surface.width) * x) * 4).assumingMemoryBound(to: UInt8.self)
        return [bytes[2], bytes[1], bytes[0], bytes[3]]
    }

    func event(_ type: NSEvent.EventType, _ place: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    }
    func mouse(_ type: NSEvent.EventType, _ at: (Double, Double)) throws {
        let view = try XCTUnwrap(browser), place = try place(at), event = try XCTUnwrap(event(type, place))
        if type != .leftMouseDragged, type != .leftMouseUp { XCTAssertTrue(bookWindow.contentView?.hitTest(place) === view, "\(at) is not on the live sheet") }
        switch type {
        case .leftMouseDown: view.mouseDown(with: event)
        case .leftMouseDragged: view.mouseDragged(with: event)
        case .leftMouseUp: view.mouseUp(with: event)
        case .rightMouseDown: view.rightMouseDown(with: event)
        case .rightMouseUp: view.rightMouseUp(with: event)
        case .mouseMoved: view.mouseMoved(with: event)
        default: XCTFail("No such event of the mouse")
        }
    }
    func click(_ at: (Double, Double)) throws { for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { try mouse(type, at) } }

    /// A key as AppKit gives it to the view that has the keyboard; with ⌘ the view and then the menu bar are asked first.
    func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: bookWindow.windowNumber, context: nil,
                                               characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code) else { continue }
            if type == .keyUp { bookWindow.firstResponder?.keyUp(with: event)
            } else if !flags.contains(.command) || browser?.performKeyEquivalent(with: event) != true && NSApp.mainMenu?.performKeyEquivalent(with: event) != true { bookWindow.firstResponder?.keyDown(with: event) }
        }
    }

    private var client: (any NSTextInputClient)? { bookWindow.firstResponder as? NSTextInputClient }
    func mark(_ text: String) { client?.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func insert(_ text: String) { bookWindow.firstResponder?.insertText(text) }
    /// As an accent menu or a correction does.
    func insert(_ text: String, over range: NSRange) { client?.insertText(text, replacementRange: range) }
    func input() throws -> TextInput {
        let client = try XCTUnwrap(client), view = try XCTUnwrap(browser), selection = client.selectedRange(), caret = client.firstRect(forCharacterRange: selection, actualRange: nil)
        let screen = bookWindow.convertToScreen(view.convert(view.bounds, to: nil)), length = min(5, selection.location == NSNotFound ? 0 : selection.location)
        func text(_ range: NSRange) -> String { range.length == 0 ? "" : client.attributedSubstring(forProposedRange: range, actualRange: nil)?.string ?? "" }
        return TextInput(selection: selection, marked: client.hasMarkedText() ? client.markedRange() : nil, selected: text(selection), before: text(NSRange(location: selection.location - length, length: length)),
                         caret: caret, isCaretInView: screen.intersects(caret.insetBy(dx: -1, dy: -1)))
    }
}
#endif
