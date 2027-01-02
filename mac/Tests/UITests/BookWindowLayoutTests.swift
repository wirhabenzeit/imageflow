import Foundation
@testable import ImageFlowUI
import XCTest

/// Whose a choice is: the window's, the next window's, or the book's.
@MainActor
final class BookWindowLayoutTests: XCTestCase {
    func testFocusModeIsNotTheLayoutOfTheWindow() {
        let one = BookWorkspace(), two = BookWorkspace()
        one.sidebarMode = .compact
        one.canvasLayout = CanvasLayout(isGrid: true, columns: 3)
        let layout = one.layout
        XCTAssertEqual(two.layout, BookWindowLayout(), "Another window has its own")
        one.enterFocus()
        (one.sidebarMode, one.assetsMode, one.inspectorMode) = (.hidden, .hidden, .hidden)
        XCTAssertTrue(one.isFocusMode)
        XCTAssertEqual(one.layout, layout)
        one.inspectorMode = .expanded
        XCTAssertFalse(one.isFocusMode)
        XCTAssertEqual(one.layout.modes, PanelModes(sidebar: .hidden, assets: .hidden), "A panel that is brought back ends it")
        XCTAssertEqual(one.leaveFocus(), layout.modes)
        XCTAssertNil(one.modesBeforeFocus)
        one.inspectorMode = .hidden
        XCTAssertFalse(one.isFocusMode, "Hidden by hand")
    }

    func testTheNextWindowOpensAsTheLastOneAlsoWithWhatWasKeptBefore() throws {
        let name = "layout-" + UUID().uuidString, store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let preferences = PanelPreferences(store)
        XCTAssertEqual(preferences.layout, BookWindowLayout())
        store.set("compact", forKey: "panels.sidebar.mode")
        store.set(250.0, forKey: "panels.inspector.size")
        store.set(true, forKey: "canvas.grid")
        store.set(true, forKey: "canvas.columns.4")
        let layout = BookWindowLayout(modes: PanelModes(sidebar: .compact), inspectorWidth: 250, canvas: CanvasLayout(isGrid: true, columns: 4))
        XCTAssertEqual(preferences.layout, layout)
        let next = BookWindowLayout(modes: PanelModes(assets: .hidden), sidebarWidth: 300, inspectorWidth: 250, assetsHeight: 240, canvas: CanvasLayout(columns: 1))
        preferences.layout = next
        XCTAssertEqual(preferences.layout, next)
        // The usual sizes are a choice as well: nothing of the window before stays.
        preferences.layout = BookWindowLayout()
        XCTAssertEqual(preferences.layout, BookWindowLayout())
    }

    /// From nothing by the rail and the least height to as much as it is given, and back.
    func testTheEdgeOfThePanelMovesByStepsWithoutAPointer() {
        func steps(_ up: Bool, from start: CGFloat, _ count: Int) -> [CGFloat] {
            (0..<count).reduce(into: [start]) { places, _ in places.append(PanelMode.stepped(from: places.last!, up: up, by: 20, minimum: 126, compact: 72)) }
        }
        XCTAssertEqual(steps(true, from: 0, 4), [0, 72, 126, 146, 166])
        XCTAssertEqual(steps(false, from: 150, 5), [150, 130, 126, 72, 0, 0])
        XCTAssertEqual(steps(true, from: 125.5, 1).last, 145.5, "a place that the layout has rounded")
    }

    /// Two apps, or tests, in one process: neither hears of what the other chose, and one without defaults leaves the user's alone.
    func testPreferencesAreApart() throws {
        let name = "apart-" + UUID().uuidString, store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let kept = PanelPreferences(store), one = PanelPreferences(), two = PanelPreferences()
        one.layout = BookWindowLayout(modes: PanelModes(sidebar: .hidden))
        one.windowSize = CGSize(width: 900, height: 700)
        kept.windowSize = CGSize(width: 1000, height: 800)
        XCTAssertEqual(one.layout.modes.sidebar, .hidden)
        XCTAssertEqual(two.layout, BookWindowLayout())
        XCTAssertEqual(kept.layout, BookWindowLayout())
        XCTAssertEqual([one, two, kept, PanelPreferences(store)].map { $0.windowSize?.width }, [900, nil, 1000, 1000])
        // The panels of a window of each.
        InspectorSections(preferences: one).aside.fold.isOpen = false
        XCTAssertFalse(InspectorSections(preferences: one).aside.fold.isOpen)
        XCTAssertTrue(InspectorSections(preferences: two).aside.fold.isOpen)
        let strip = AssetStripModel(one), other = AssetStripModel(two)
        let again = AssetStripModel(one), book = AssetState(photos: [], texts: [], book: "Aare")
        strip.apply(book)
        strip.updateView { $0.grouping = .day }
        for strip in [other, again] { strip.apply(book) }
        XCTAssertEqual([again, other].map(\.viewOptions.grouping), [.day, AssetViewOptions.standard.grouping])
        XCTAssertEqual([one, two, kept].map { $0.frameName("Settings") }, [nil, nil, "Settings"])
        one.forget()
        XCTAssertEqual(one.layout, BookWindowLayout())
        XCTAssertNil(one.windowSize)
    }

    func testALayoutIsReadAsItWasWrittenAndWithinItsLimits() throws {
        let layout = BookWindowLayout(modes: PanelModes(assets: .compact), sidebarWidth: 301, assetsHeight: 222, canvas: CanvasLayout(isGrid: true, columns: 4))
        XCTAssertEqual(try JSONDecoder().decode(BookWindowLayout.self, from: JSONEncoder().encode(layout)), layout)
        // As macOS has it of a window from before the height of the assets was in it.
        let before = try JSONDecoder().decode(BookWindowLayout.self, from: Data(#"{"modes":{"sidebar":"compact","assets":"expanded","inspector":"hidden"},"inspectorWidth":300,"canvas":{"isGrid":false,"columns":2}}"#.utf8))
        XCTAssertEqual(before, BookWindowLayout(modes: PanelModes(sidebar: .compact, inspector: .hidden), inspectorWidth: 300))
        XCTAssertEqual(try JSONDecoder().decode(CanvasLayout.self, from: Data(#"{"isGrid":true,"columns":0}"#.utf8)).columns, 1)
    }

    func testAChoiceAboutABookGoesByItsID() {
        let preferences = PanelPreferences(), name = "test", id = UUID().uuidString
        func flag(_ id: String?, _ folder: String) -> BookFlag { BookFlag(name, book: id, folder: folder, in: preferences) }
        // As it was kept by the folder.
        flag(nil, "/One").set(true)
        XCTAssertTrue(flag(id, "/One").value)
        XCTAssertFalse(flag(id, "/Two").value)
        flag(id, "/One").adopt()
        XCTAssertTrue(flag(id.uppercased(), "/Two").value, "Renamed")
        XCTAssertFalse(flag(nil, "/One").value, "Another book at that place")
        flag(id, "/Two").set(false)
        XCTAssertFalse(flag(id, "/One").value)
        flag(id, "/Three").adopt()
        XCTAssertFalse(flag(id, "/Three").value)
    }

    func testACommandIsForWhatIsSelected() {
        let workspace = BookWorkspace()
        XCTAssertEqual(workspace.sheets(for: .delete), [])
        workspace.show(sheetIDs: [".cover", "a", "b", "c"])
        workspace.request("c")
        XCTAssertEqual(workspace.sheets(for: .delete), ["c"])
        workspace.select(["c", "a"])
        XCTAssertEqual(workspace.sheets(for: .moveUp), ["a", "c"])
        XCTAssertEqual(workspace.sheets(for: .newSpread), ["c"])
        workspace.show(sheetIDs: [".cover", "c", "b", "a"])
        XCTAssertEqual(workspace.sheets(for: .moveUp), ["c", "a"])
        workspace.show(sheetIDs: [".cover", "b", "a"])
        XCTAssertEqual(workspace.sheets(for: .delete), ["b"], "the one in the place of the requested one")
    }
}
