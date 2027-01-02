import AppKit
import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowMacViews
@testable import ImageFlowUI
import SwiftUI
import XCTest

/// The sidebar as it is in the window: what is on the screen is compared with what the model says.
@MainActor
final class SidebarTests: XCTestCase {
    private var window: NSWindow!
    private var sidebar: ThumbnailSidebar!
    private let workspace = BookWorkspace()
    private var list: SheetListModel { sidebar.model.list }

    override func setUp() async throws {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 220, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        sidebar = ThumbnailSidebar(frame: NSRect(x: 0, y: 0, width: 220, height: 600), workspace: workspace)
        window.contentView = sidebar
        // macOS draws only a window that is on the screen. Nobody sees this one.
        window.alphaValue = 0.001
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        sidebar.model.groupActions = { _ in .init() }
        // As the window does.
        sidebar.model.onSelect = { [weak self] id in self?.show(self?.state.ids.firstIndex(of: id) ?? 0); self?.sidebar.focusList() }
    }
    override func tearDown() async throws { window.close() }

    private var items: [SheetItem] = [], state = SheetList()
    private func fill(_ count: Int) {
        items = (0..<count).map { _ in SheetItem(url: URL(fileURLWithPath: "/none.png"), placeholderSize: CGSize(width: 1500, height: 1000)) }
        state = SheetList(rows: (0..<count).map { .init(id: ExactString("s\($0)"), pages: "\($0 + 1)", name: "", isMovable: true, canSwapPages: true) })
        show(0)
    }
    private func show(_ index: Int) {
        workspace.show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: state, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: []), split: []))
        workspace.request(workspace.sheet(at: index))
        sidebar.model.update(items: items, state: state)
    }
    private func setMode(_ mode: PanelMode) {
        workspace.sidebarMode = mode
        sidebar.model.modeChanged()
    }
    private func settle(_ seconds: Double = 0.08) {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
    private var scroll: NSScrollView {
        func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
        return find(sidebar)!
    }
    private func assertDrawn(_ what: String = "", line: UInt = #line) { XCTAssertEqual(scroll.contentView.bounds.minY, list.offset, accuracy: 1, what, line: line) }
    private func click(_ index: Int, _ flags: NSEvent.ModifierFlags = []) {
        let art = list.art(of: index)!, place = NSPoint(x: art.midX, y: sidebar.bounds.height - art.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: place, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        settle()
    }
    private func key(_ key: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false) {
        let characters = String(Character(key.unicodeScalar))
        window.firstResponder?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: 0)!)
    }

    /// The last step to the rail, or to the full list, looks as that does at rest: nothing jumps as it arrives.
    func testASlideEndsAsTheSidebarIsAtRest() throws {
        fill(30)
        show(2)
        settle()
        func picture() throws -> NSBitmapImageRep {
            let area = NSRect(x: 0, y: 0, width: list.isCompact ? PanelMode.compactExtent : 220, height: 600), bitmap = try XCTUnwrap(sidebar.bitmapImageRepForCachingDisplay(in: area))
            sidebar.cacheDisplay(in: area, to: bitmap)
            return bitmap
        }
        for (mode, end) in [(PanelMode.compact, CGFloat(0)), (.expanded, 1)] {
            workspace.sidebarMode = mode
            sidebar.model.slides(PanelSlide(opening: 1 - end, width: 220))
            sidebar.setFrameSize(NSSize(width: 220, height: 600))
            settle()
            // Not the end itself, where the words are gone from the rail altogether.
            sidebar.model.slides(PanelSlide(opening: abs(end - 0.00001), width: 220))
            settle()
            let last = try picture()
            sidebar.setFrameSize(NSSize(width: mode == .compact ? PanelMode.compactExtent : 220, height: 600))
            sidebar.model.slides(nil)
            settle()
            let rest = try picture()
            XCTAssertEqual(last.size, rest.size)
            var others = 0, drawn = 0
            for x in stride(from: 1, to: rest.pixelsWide, by: 5) {
                for y in 0..<rest.pixelsHigh {
                    guard let a = last.colorAt(x: x, y: y), let b = rest.colorAt(x: x, y: y) else { continue }
                    if b.alphaComponent > 0.05 { drawn += 1 }
                    if abs(a.alphaComponent - b.alphaComponent) > 0.1 || abs(a.redComponent - b.redComponent) > 0.1 && b.alphaComponent > 0.5 { others += 1 }
                }
            }
            XCTAssertGreaterThan(drawn, 1000)
            XCTAssertLessThan(Double(others), Double(drawn) * 0.01, "\(mode): \(others) of \(drawn)")
        }
    }

    func testClicksKeysAndSelectAllGoToTheList() {
        fill(30)
        settle()
        window.makeFirstResponder(nil)
        XCTAssertFalse(list.hasKeys)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 110, y: 598), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
        }
        settle()
        XCTAssertFalse(list.hasKeys, "not by a click on the title")
        click(1)
        XCTAssertEqual(list.selectedIDs, ["s1"])
        XCTAssertTrue(window.firstResponder === sidebar && list.hasKeys, "the click gives it the keys")
        click(2, .shift)
        XCTAssertEqual(list.selectedIDs, ["s1", "s2"])
        click(1, .command)
        XCTAssertEqual(list.selectedIDs, ["s2"])
        key(.downArrow)
        XCTAssertEqual(list.selectedIDs, ["s3"])
        key(.downArrow, .shift)
        XCTAssertEqual(list.selectedIDs, ["s3", "s4"])
        key(.end)
        settle()
        XCTAssertEqual(list.selectedIDs, ["s29"])
        XCTAssertEqual(list.offset, list.layout.height - list.viewport.height, accuracy: 1)
        assertDrawn("the end")
        XCTAssertEqual(window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil), true)
        XCTAssertEqual(list.selection.count, 30)
        var deleted: [String] = []
        sidebar.model.groupActions = { _ in SheetList.Actions(delete: true) }
        sidebar.model.onCommand = { command, ids in deleted = ["\(command)", "\(ids.count)"] }
        key(.delete)
        XCTAssertEqual(deleted, ["delete", "30"])
    }

    /// Asked to scroll within an update of its views, SwiftUI wrote old positions back for ever and the app hung. Neither keys that repeat nor a drag at the edge may do that, also while the main thread is busy.
    func testKeysThatRepeatAndADragAtTheEdgeScrollWithoutAHang() throws {
        fill(300)
        settle()
        sidebar.focusList()
        for _ in 0..<120 {
            key(.downArrow, repeats: true)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.004))
        }
        settle(0.2)
        XCTAssertEqual(list.current, "s120")
        assertDrawn("where the keys went")
        list.reveal(0)
        settle()
        let start = CGPoint(x: 60, y: list.layout.rows[1].art.maxY + 10)
        list.dragged(from: start, to: CGPoint(x: 60, y: list.viewport.height - 2))
        // How far it gets in a second depends on how many frames the Mac draws: a step is never longer than that of a twentieth of a second.
        let end = Date() + 15
        while list.offset <= 500, Date() < end {
            RunLoop.main.run(until: Date() + 0.01)
            usleep(20_000)
        }
        list.dropped()
        settle(0.2)
        try XCTSkipIf((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true, "Windows have no frames on a locked screen")
        XCTAssertGreaterThan(list.offset, 500)
        assertDrawn("where the drag went")
    }

    /// The tiles, the places and what the list is scrolled to follow the divider in the pass that AppKit draws.
    func testAnotherWidthKeepsWhatIsAtTheTopInTheSamePass() {
        fill(20)
        settle()
        scroll.contentView.scroll(to: NSPoint(x: 0, y: list.layout.rows[5].y + 20))
        settle()
        XCTAssertEqual(list.offset, list.layout.rows[5].y + 20, accuracy: 1)
        for width in stride(from: 230, through: 330, by: 20) as StrideThrough<CGFloat> {
            window.setContentSize(NSSize(width: width, height: 600))
            window.layoutIfNeeded()
            XCTAssertEqual(list.viewport.width, scroll.contentView.bounds.width, "\(width)")
            XCTAssertEqual(scroll.contentView.bounds.minY - list.layout.rows[5].y, 20, accuracy: 1, "\(width)")
        }
    }

    func testARailIsAllListAndKeepsTheSelectedSheetInSight() {
        fill(40)
        show(30)
        settle()
        XCTAssertGreaterThan(list.frame.minY, 60)
        setMode(.compact)
        window.setContentSize(NSSize(width: 88, height: 600))
        settle()
        XCTAssertEqual(list.frame, CGRect(x: 0, y: 0, width: 88, height: 600))
        XCTAssertFalse(list.isCurrentOutOfSight)
        assertDrawn()
        setMode(.expanded)
        window.setContentSize(NSSize(width: 220, height: 600))
        settle()
        XCTAssertFalse(list.isCurrentOutOfSight)
        assertDrawn()
    }

    /// SwiftUI draws the tile of a sheet that is gone once more: what it asks of the model must not need the sheet.
    func testSheetsThatGoWhileTheirTilesAreDrawn() {
        for count in [6, 1, 0, 6, 2, 0, 1] {
            fill(count)
            window.layoutIfNeeded()
            settle()
            XCTAssertEqual(list.sheets.count, count)
        }
    }

    private func wait(_ what: String, line: UInt = #line, until isSo: () -> Bool) {
        let limit = Date() + 5
        while !isSo(), Date() < limit { settle(0.01) }
        XCTAssertTrue(isSo(), what, line: line)
    }

    /// The list has what the header leaves: while the book is renamed, and with the Book settings open.
    func testTheListMakesRoomForAHeaderThatGrows() {
        fill(6)
        sidebar.model.header.canRename = true
        settle()
        let header = list.frame.minY
        func fills() -> Bool { abs(list.frame.maxY - sidebar.bounds.height) < 1 }
        XCTAssertGreaterThan(header, 60)
        sidebar.model.header.beginRenaming()
        wait("the field for the title is taller than the title") { list.frame.minY > header && fills() }
        sidebar.model.header.draft = nil
        wait("and gone again") { list.frame.minY == header && fills() }
        let settings = sidebar.model.settings, wasOpen = settings.isOpen
        defer { settings.isOpen = wasOpen }
        settings.isOpen.toggle()
        wait("the settings") { list.frame.minY != header && fills() }
        settings.isOpen.toggle()
        window.setContentSize(NSSize(width: 260, height: 500))
        wait("another size of the window meanwhile") { list.frame.minY == header && fills() && list.frame.width == 260 }
    }

    /// Bars that are always shown, as on a Mac with a mouse, take their width from the tiles.
    func testTheTilesAreAsWideAsTheScrollBarLeaves() {
        fill(20)
        settle(0.3)
        XCTAssertEqual(list.viewport.width, scroll.contentView.bounds.width, accuracy: 0.5)
        XCTAssertEqual(list.viewport.width < 220, NSScroller.preferredScrollerStyle == .legacy)
        window.setContentSize(NSSize(width: 300, height: 600))
        settle(0.3)
        XCTAssertEqual(list.viewport.width, scroll.contentView.bounds.width, accuracy: 0.5)
    }
}
