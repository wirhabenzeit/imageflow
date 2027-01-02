import AppKit
@testable import ImageFlowMacViews
@testable import ImageFlowUI
import SwiftUI
import XCTest

/// The tiles as the user has them: clicks, keys and scrolls go to the window as events, and what is on the screen is compared with what the model says.
@MainActor
final class AssetTilesTests: XCTestCase {
    private var window: NSWindow!
    private var strip: AssetStripView!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        strip = AssetStripView(frame: NSRect(x: 0, y: 0, width: 900, height: AssetStripView.stripHeight))
        window.contentView?.addSubview(strip)
        // On the screen, and not to be seen.
        window.alphaValue = 0.001
        window.ignoresMouseEvents = true
        window.orderBack(nil)
    }
    override func tearDown() async throws { window.close() }

    private func fill(_ count: Int, grouping: AssetViewOptions.Grouping = .none) {
        strip.model.apply(AssetState(photos: (0..<count).map { n in
            AssetItem(.photo(.init(aspectRatio: [1.5, 0.67, 1.78, 1][n % 4], captured: String(format: "2024-07-%02dT10:%02d:00", 8 + n / 12, n % 60))), source: "p\(n)", name: "p\(n)", fileName: "p\(n).jpg", provider: .package, path: "/nowhere/p\(n).jpg")
        }, texts: (0..<3).map { AssetItem(.text(.init(excerpt: "It begins", words: 12)), source: "t\($0)", name: "A text", fileName: "t\($0).md", provider: .package, path: "/nowhere/t\($0).md") },
            files: (0..<3).map { AssetItem(.file, source: "f\($0)", name: "f\($0).gpx", fileName: "f\($0).gpx", provider: .package) }))
        strip.model.updateView { $0.grouping = grouping }
        settle()
    }
    private func settle(_ seconds: Double = 0.08) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
    private var scroll: NSScrollView {
        func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
        return find(strip.subviews.first { $0 is AssetTilesHost }!)!
    }
    private func assertDrawn(_ what: String = "", line: UInt = #line) { XCTAssertEqual(scroll.contentView.bounds.minX, strip.scrolledBy, accuracy: 1, what, line: line) }

    private func mouse(_ type: NSEvent.EventType, _ place: NSPoint, _ flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        window.sendEvent(NSEvent.mouseEvent(with: type, location: place, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                            eventNumber: 1, clickCount: clicks, pressure: 1)!)
    }
    private func click(_ place: NSPoint, _ flags: NSEvent.ModifierFlags = [], times: Int = 1) {
        for n in 1...times {
            mouse(.leftMouseDown, place, flags, clicks: n)
            mouse(.leftMouseUp, place, flags, clicks: n)
        }
        settle()
    }
    private func middle(_ tile: Int) -> NSPoint { let frame = strip.tileFrames[tile]; return NSPoint(x: frame.midX, y: frame.midY) }
    private func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        window.firstResponder?.keyDown(with: event)
        settle()
    }
    private func wheel(_ dx: Int32, _ dy: Int32 = 0) {
        let before = scroll.contentView.bounds.minX
        let event = NSEvent(cgEvent: CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!)!
        scroll.scrollWheel(with: event)
        settle(0.25)
        // AppKit's wheel animation relies on CVDisplayLink and drops events while the display sleeps (see mac/README.md).
        if dx != 0, abs(scroll.contentView.bounds.minX - before) < 0.5 {
            let maxX = max(0, (scroll.documentView?.frame.width ?? 0) - scroll.contentView.bounds.width)
            let target = min(maxX, max(0, before - CGFloat(dx)))
            scroll.contentView.scroll(to: NSPoint(x: target, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle(0.1)
        }
    }

    func testClicksSelect() {
        fill(40)
        var chosen = 0
        strip.onChoose = { chosen += 1 }
        click(middle(1))
        XCTAssertEqual(strip.selectedIDs, ["p1"])
        click(middle(3), .shift)
        XCTAssertEqual(strip.selectedIDs, ["p1", "p2", "p3"])
        click(middle(2), .command)
        XCTAssertEqual(strip.selectedIDs, ["p1", "p3"])
        var opened = 0
        strip.tiles.onOpen = { opened += 1 }
        click(middle(0))
        // SwiftUI counts by the time between them, whatever the events say: sooner, these are the two clicks that open a tile, and it is not said whether the second counts alone as well.
        settle(NSEvent.doubleClickInterval + 0.1)
        let before = chosen
        click(middle(0))
        XCTAssertEqual(strip.selectedIDs, ["p0"])
        XCTAssertEqual([chosen, opened], [before + 1, 0], "a click on what is selected is told, too")
        let beside = strip.tileFrames[0]
        click(NSPoint(x: beside.minX - 6, y: beside.midY))
        XCTAssertEqual(strip.selectedIDs, [])
    }

    func testAClickBesideOrBelowAShortListClearsTheSelection() throws {
        fill(2)
        let tile = try XCTUnwrap(strip.tileFrames.last)
        XCTAssertLessThan(tile.maxX, 700)
        for place in [NSPoint(x: 800, y: tile.midY), NSPoint(x: 800, y: 3), NSPoint(x: tile.midX, y: 3)] {
            strip.select(ids: ["p0"])
            click(place)
            XCTAssertEqual(strip.selectedIDs, [], "at \(place)")
        }
        XCTAssertEqual(scroll.documentView?.frame.width, 900, "it does not scroll")
    }

    /// As the menu sends it.
    func testSelectAllTakesTheTabWhileTheStripHasTheKeys() {
        fill(40)
        let all = #selector(NSResponder.selectAll(_:))
        window.makeFirstResponder(nil)
        XCTAssertNotEqual(window.firstResponder?.tryToPerform(all, with: nil), true, "the strip has no keys yet")
        click(middle(1))
        var chosen = 0
        strip.onChoose = { chosen += 1 }
        XCTAssertEqual(window.firstResponder?.tryToPerform(all, with: nil), true)
        XCTAssertEqual(strip.selectedIDs.count, 40)
        XCTAssertEqual(chosen, 1)
        strip.model.setTab(.text)
        XCTAssertEqual(window.firstResponder?.tryToPerform(all, with: nil), true)
        XCTAssertEqual(strip.selectedIDs, ["t0", "t1", "t2"])
    }

    func testKeysMoveTheSelectionOfTheClickedTile() {
        fill(40)
        click(middle(1))
        key(124, "\u{F703}")
        XCTAssertEqual(strip.selectedIDs, ["p2"])
        key(124, "\u{F703}", .shift)
        XCTAssertEqual(strip.selectedIDs, ["p2", "p3"])
        key(123, "\u{F702}", .shift)
        XCTAssertEqual(strip.selectedIDs, ["p2"])
        key(119, "\u{F72B}")
        XCTAssertEqual(strip.selectedIDs, ["p39"])
        assertDrawn("the end")
        XCTAssertEqual(strip.scrolledBy, strip.tiles.layout.width - 900, accuracy: 1)
        key(115, "\u{F729}")
        XCTAssertEqual(strip.selectedIDs, ["p0"])
        assertDrawn("the beginning")
    }

    func testTwoClicksOpenAndARightClickSelects() {
        fill(40)
        var opened = 0
        strip.tiles.onOpen = { opened += 1 }
        click(middle(2), times: 2)
        XCTAssertEqual([opened, strip.selectedIDs.count], [1, 1])
        let place = middle(0), host = strip.subviews.first { $0 is AssetTilesHost }!
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        XCTAssertTrue(window.contentView!.hitTest(place)!.isDescendant(of: host))
        XCTAssertEqual(host.menu(for: event)?.items.first?.title, "Quick Look “p0”")
        XCTAssertEqual(strip.selectedIDs, ["p0"])
    }

    func testThePencilEditsAndSelectsNothing() throws {
        fill(4)
        strip.model.setTab(.text)
        settle()
        var edited: [String] = []
        strip.onCommand = { if $0 == .edit { edited += $1.map(\.source) } }
        let tile = strip.tileFrames[1], pencil = try XCTUnwrap(strip.cardParts["t1"]?.first { $0.name == "edit" }?.frame).offsetBy(dx: tile.minX, dy: tile.minY)
        click(NSPoint(x: pencil.midX, y: pencil.midY))
        XCTAssertEqual(edited, ["t1"])
        XCTAssertEqual(strip.selectedIDs, [])
        strip.isReadOnly = true
        strip.model.apply(strip.model.state)
        settle()
        click(NSPoint(x: pencil.midX, y: pencil.midY))
        XCTAssertEqual(edited, ["t1"])
    }

    func testAHeadingSelectsItsGroup() {
        fill(40, grouping: .day)
        let tile = strip.tileFrames[0]
        click(NSPoint(x: tile.minX + 12, y: tile.maxY + 9))
        XCTAssertEqual(strip.selectedIDs, (0..<12).map { "p\($0)" })
    }

    func testOnlyTheTilesInSightAreMadeWhereverItIsScrolled() {
        fill(1200)
        XCTAssertLessThan(strip.tiles.shown.count, 20)
        for _ in 0..<4 { wheel(-900) }
        XCTAssertGreaterThan(strip.scrolledBy, 2000)
        assertDrawn()
        XCTAssertLessThan(strip.tiles.shown.count, 25)
        XCTAssertGreaterThan(strip.tileFrames.last!.maxX, 900)
        // A tile that is drawn where the model has it takes the click.
        let id = strip.tiles.inSight[2].id.id
        click(middle(2))
        XCTAssertEqual(strip.selectedIDs, [id])
    }

    /// As the scroller does, or VoiceOver: no turn of a wheel, and nothing that the strip asked for.
    func testTheTilesFollowAScrollFromElsewhere() {
        fill(1200)
        for x in [CGFloat(5000), 5040, 60000, 0, 900] {
            scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            settle()
            XCTAssertEqual(strip.scrolledBy, x, accuracy: 1)
            assertDrawn("at \(x)")
        }
        strip.setFrameSize(NSSize(width: 900, height: 300))
        settle()
        XCTAssertGreaterThan(strip.scrolledBy, 1000, "the middle is held after it, too")
        assertDrawn()
    }

    /// As with "Show scroll bars: Always", which AppKit asks for once per process: `xcrun xctest -AppleShowScrollBars Always -XCTest CanvasTests.AssetTilesTests …/CanvasTests.xctest`.
    func testAScrollerThatIsAlwaysShownCoversNoTile() throws {
        try XCTSkipUnless(NSScroller.preferredScrollerStyle == .legacy, "the scrollers of this process come only with a scroll")
        fill(40)
        for isCompact in [false, true] {
            strip.compact = isCompact
            strip.setFrameSize(NSSize(width: 900, height: isCompact ? AssetStripView.compactHeight : AssetStripView.stripHeight))
            settle()
            let scroller = try XCTUnwrap(scroll.horizontalScroller), shown = strip.convert(scroller.bounds, from: scroller)
            XCTAssertEqual(scroll.scrollerStyle, .legacy)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(strip.tileFrames.first).minY, shown.maxY, "compact \(isCompact)")
        }
    }

    func testWhatIsDrawnKeepsTheMiddle() throws {
        fill(300, grouping: .day)
        for _ in 0..<5 { wheel(-900) }
        let middle = try XCTUnwrap(strip.centreID), offset = strip.scrolledBy
        for height in [CGFloat(200), 260, 420, 126, 300, AssetStripView.stripHeight] {
            strip.setFrameSize(NSSize(width: 900, height: height))
            window.layoutIfNeeded()
            CATransaction.flush()
            assertDrawn("at once at \(height)")
            settle()
            assertDrawn("at \(height)")
            XCTAssertEqual(strip.centreID, middle, "at \(height)")
        }
        XCTAssertEqual(strip.scrolledBy, offset, accuracy: 1)
        for isCompact in [true, false] {
            strip.compact = isCompact
            strip.setFrameSize(NSSize(width: 900, height: isCompact ? AssetStripView.compactHeight : AssetStripView.stripHeight))
            settle()
            assertDrawn("compact \(isCompact)")
            XCTAssertEqual(strip.centreID, middle)
        }
        // After a scroll it is another one.
        wheel(-900)
        XCTAssertNotEqual(strip.centreID, middle)
        assertDrawn()
    }

    /// What is dragged is read as the canvas reads it.
    func testADragOfASelectedTileTakesTheSelection() throws { try drag(tile: 2, takes: ["p1", "p2", "p3"]) }
    func testADragOfAnotherTileTakesItAlone() throws { try drag(tile: 0, takes: ["p0"]) }
    func testADragOfTextsAndFiles() throws {
        try drag(.text, tile: 1, selected: ["t0", "t1"], takes: ["t0", "t1"])
        try drag(.file, tile: 2, selected: ["f0", "f1"], takes: ["f2"])
    }
    private func drag(_ kind: AssetKind = .photo, tile: Int, selected: [String] = ["p1", "p2", "p3"], takes wanted: [String]) throws {
        fill(40)
        strip.model.setTab(kind)
        let begin = NSSelectorFromString("beginDraggingSessionWithItems:event:source:")
        let own = try XCTUnwrap(class_getInstanceMethod(NSView.self, begin)), spy = try XCTUnwrap(class_getInstanceMethod(NSView.self, #selector(NSView.beganDrag(_:event:source:))))
        method_exchangeImplementations(own, spy)
        defer { method_exchangeImplementations(own, spy) }
        strip.select(ids: selected)
        settle()
        NSView.dragged = nil
        let place = middle(tile)
        mouse(.leftMouseDown, place)
        for step in 1...12 where NSView.dragged == nil {
            settle(0.03)
            mouse(.leftMouseDragged, NSPoint(x: place.x + CGFloat(step) * 4, y: place.y + CGFloat(step) * 4))
        }
        let items = try XCTUnwrap(NSView.dragged, "a drag began"), pasteboard = NSPasteboard(name: .init("tiles-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects(items.compactMap { $0.item as? NSPasteboardWriting }))
        XCTAssertEqual(DraggedAsset.all(pasteboard), wanted.map { DraggedAsset(kind: kind, id: $0) })
        XCTAssertEqual(strip.selectedIDs, selected, "a drag selects nothing")
        for item in items { XCTAssertNotNil(item.imageComponents?.first?.contents, "it has a picture") }
        // The release of the button went to the drag, and the strip never hears of it.
        click(middle(0))
        XCTAssertEqual(strip.selectedIDs.count, 1, "the next click counts")
    }

    func testTheRingOfASelectedTile() throws {
        let model = AssetPhotoTileModel()
        model.show(AssetItem(.photo(.init()), source: "p", name: "p", fileName: "p.jpg", provider: .package), isSelected: true, detail: AssetTileDetail())
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            // Both captured alike, as a capture has the colour space of the display.
            func edge(_ content: some View) throws -> NSColor {
                let view = NSHostingView(rootView: content.frame(width: 120, height: 90))
                view.frame = NSRect(x: 0, y: 0, width: 120, height: 90)
                view.appearance = NSAppearance(named: look)
                window.contentView?.addSubview(view)
                defer { view.removeFromSuperview() }
                settle()
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds)), scale = bitmap.pixelsWide / 120
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.colorAt(x: scale, y: 45 * scale))
            }
            for (isInUse, color) in [(true, Color.accentColor), (false, .gray)] {
                let drawn = try edge(AssetPhotoTile(model: model).environment(\.appearsActive, isInUse)), wanted = try edge(color), what = "\(look.rawValue) in use: \(isInUse)"
                XCTAssertEqual(drawn.redComponent, wanted.redComponent, accuracy: 0.03, what)
                XCTAssertEqual(drawn.greenComponent, wanted.greenComponent, accuracy: 0.03, what)
                XCTAssertEqual(drawn.blueComponent, wanted.blueComponent, accuracy: 0.03, what)
            }
        }
    }
}

private extension NSView {
    static var dragged: [NSDraggingItem]?
    @objc func beganDrag(_ items: [NSDraggingItem], event: NSEvent, source: any NSDraggingSource) -> NSDraggingSession {
        Self.dragged = items
        return NSDraggingSession()
    }
}
