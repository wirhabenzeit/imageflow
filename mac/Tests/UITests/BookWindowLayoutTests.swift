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
        XCTAssertEqual(PanelPreferences.layout(in: store), BookWindowLayout())
        store.set("compact", forKey: "panels.sidebar.mode")
        store.set(250.0, forKey: "panels.inspector.size")
        store.set(true, forKey: "canvas.grid")
        store.set(true, forKey: "canvas.columns.4")
        let layout = BookWindowLayout(modes: PanelModes(sidebar: .compact), inspectorWidth: 250, canvas: CanvasLayout(isGrid: true, columns: 4))
        XCTAssertEqual(PanelPreferences.layout(in: store), layout)
        let next = BookWindowLayout(modes: PanelModes(assets: .hidden), sidebarWidth: 300, inspectorWidth: 250, canvas: CanvasLayout(columns: 1))
        PanelPreferences.save(next, in: store)
        XCTAssertEqual(PanelPreferences.layout(in: store), next)
        // The usual widths are a choice as well: nothing of the window before stays.
        PanelPreferences.save(BookWindowLayout(), in: store)
        XCTAssertEqual(PanelPreferences.layout(in: store), BookWindowLayout())
    }

    func testALayoutIsReadAsItWasWrittenAndWithinItsLimits() throws {
        let layout = BookWindowLayout(modes: PanelModes(assets: .compact), sidebarWidth: 301, canvas: CanvasLayout(isGrid: true, columns: 4))
        XCTAssertEqual(try JSONDecoder().decode(BookWindowLayout.self, from: JSONEncoder().encode(layout)), layout)
        XCTAssertEqual(try JSONDecoder().decode(CanvasLayout.self, from: Data(#"{"isGrid":true,"columns":0}"#.utf8)).columns, 1)
    }

    func testAChoiceAboutABookGoesByItsID() {
        let name = "test." + UUID().uuidString, id = UUID().uuidString
        func flag(_ id: String?, _ folder: String) -> BookFlag { BookFlag(name, book: id, folder: folder) }
        defer { for key in [id.lowercased(), "/One", "/Two"] { UserDefaults.standard.removeObject(forKey: name + "." + key) } }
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
