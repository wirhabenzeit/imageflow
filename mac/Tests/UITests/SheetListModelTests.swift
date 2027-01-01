import CoreGraphics
import Foundation
import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowUI
import XCTest

@MainActor
final class SheetListModelTests: XCTestCase {
    private var sidebar: SidebarModel!, workspace: BookWorkspace!
    private var list: SheetListModel { sidebar.list }
    private var chosen: [Int] = [], moved: [String] = [], swapped: [String] = [], grouped: [String] = []
    private let all = SheetList.Actions(add: true, duplicate: true, delete: true, up: true, down: true, start: true, end: true)

    override func setUp() async throws {
        workspace = BookWorkspace()
        sidebar = SidebarModel(workspace: workspace)
        (chosen, moved, swapped, grouped) = ([], [], [], [])
        // As the window does.
        sidebar.onSelect = { [weak self] in
            self?.workspace.request($0)
            self?.chosen.append(self?.list.index(of: $0) ?? -1)
        }
        sidebar.onCommand = { [weak self] command, ids in
            switch command {
            case .move(let other): self?.moved.append(ids.joined() + " after " + (other ?? "none"))
            case .swapPages: self?.swapped += ids
            default: self?.grouped.append("\(command) " + ids.joined())
            }
        }
        sidebar.groupActions = { [all] _ in all }
        list.reducesMotion = true
        list.resized(to: CGSize(width: 220, height: 500), tiles: 220)
    }

    /// The cover and sheets of one letter each. A capital one has to stay where it is.
    private func show(_ letters: String, selected: Int = 0) {
        let ids = [".cover"] + letters.map(String.init)
        let state = SheetList(rows: ids.enumerated().map { at, id in
            .init(id: ExactString(id), pages: at == 0 ? "Cover" : "\(at)", name: "", isMovable: at > 0 && id == id.lowercased(), canSwapPages: at > 0, actions: all)
        })
        workspace.show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: state, info: BookInfo(title: "", hasCover: true), pages: PageSteps(halves: []), split: []))
        workspace.request(ids[selected])
        sidebar.update(items: ids.map { _ in SheetItem(url: URL(fileURLWithPath: "/none.png"), placeholderSize: CGSize(width: 3, height: 2)) }, state: state)
    }
    private var selected: String { list.selectedIDs.joined() }
    /// On the words of a sheet, as the list is scrolled.
    private func words(_ index: Int) -> CGPoint { CGPoint(x: 40, y: list.layout.rows[index].art.maxY + 10 - list.offset) }
    private func page(_ index: Int, _ half: PageHalf) -> CGPoint { let art = list.layout.rows[index].art; return CGPoint(x: half == .left ? art.minX + 9 : art.maxX - 9, y: art.midY - list.offset) }
    private func below(_ index: Int) -> CGPoint { CGPoint(x: 40, y: list.layout.rows[index].bottom - 2 - list.offset) }

    func testPlaces() {
        let layout = SheetListLayout(aspects: [1.5, 0.5, .nan], width: 220)
        XCTAssertEqual(layout.rows.map(\.y), [10, 169, 391])
        XCTAssertEqual(layout.rows.map(\.height), [159, 222, 175])
        XCTAssertEqual(layout.rows[1].art, CGRect(x: 63, y: 175, width: 94, height: 188))
        XCTAssertEqual(layout.height, 576)
        XCTAssertEqual(SheetListLayout(aspects: [1.5], width: 88, isCompact: true).rows[0].art, CGRect(x: 16, y: 16, width: 56, height: 37))
        XCTAssertEqual([0, 10, 168, 169, 565, 566].map(layout.row), [nil, 0, 0, 1, 2, nil])
        XCTAssertEqual([0, 88, 90, 281, 600].map(layout.gap), [0, 0, 1, 2, 3])
        XCTAssertEqual(layout.rows(from: 169, to: 170), 1..<2)
        XCTAssertEqual(SheetListLayout().rows(from: 0, to: 100, margin: 3), 0..<0)
    }

    func testClicksAndKeysSelectSeveralButNeverTheCover() {
        show("abcdefgh", selected: 2)
        XCTAssertEqual(chosen, [], "what the window says is not told back")
        list.click(3, .extends)
        XCTAssertEqual([selected, list.current], ["bc", "c"])
        list.click(5, .toggles)
        XCTAssertEqual([selected, list.current], ["bce", "e"])
        list.click(5, .toggles)
        XCTAssertEqual([selected, list.current], ["bc", "c"], "the nearest is on show")
        list.move(.by(1), extending: true)
        XCTAssertEqual(selected, "bcd")
        list.move(.by(-1), extending: true)
        XCTAssertEqual(selected, "bc")
        list.click(0, .toggles)
        XCTAssertEqual(selected, "bc", "the cover does not join")
        list.move(.first, extending: true)
        XCTAssertEqual([selected, list.current], ["ab", "a"])
        chosen = []
        list.selectAll()
        XCTAssertEqual([selected, list.current], ["abcdefgh", "a"], "the one on show stays")
        list.click(4)
        list.click(4)
        list.click(4, .toggles)
        XCTAssertEqual(selected, "d", "one always is")
        XCTAssertEqual(chosen, [1, 4, 4], "a click on what is selected is told, too")
        list.move(.last)
        XCTAssertEqual(list.current, "h")
        list.move(.by(1))
        XCTAssertEqual(chosen, [1, 4, 4, 8])
    }

    func testSheetsSelectedTogetherStaySoWhileOneOfThemIsShown() {
        show("abcde", selected: 1)
        list.click(2, .extends)
        show("cdabe", selected: 4)
        XCTAssertEqual(selected, "ab")
        sidebar.run(.delete)
        XCTAssertFalse(list.canMove(from: 1, to: 0))
        XCTAssertTrue(sidebar.run(.moveDown))
        XCTAssertEqual(grouped, ["delete ab", "moveDown ab"])
        // The copies come before the window shows one of them.
        sidebar.selectsNewSheets = true
        show("cdabxye", selected: 4)
        XCTAssertEqual(selected, "ab")
        show("cdabxye", selected: 6)
        XCTAssertEqual(selected, "xy")
        show("cdabxye", selected: 1)
        XCTAssertEqual(selected, "c")
        show("cdabxye", selected: 5)
        XCTAssertEqual(selected, "x", "only once")
        list.click(6, .extends)
        list.selectCurrentOnly()
        XCTAssertEqual(selected, "y")
    }

    func testADragMovesASheetPastThoseThatMayMove() {
        show("abcDe")
        func drag(_ from: Int, _ to: CGPoint) { list.dragged(from: words(from), to: to); list.dropped(); list.letGo() }
        drag(1, below(2))
        XCTAssertEqual(moved, ["a after b"])
        drag(2, words(2))
        drag(1, CGPoint(x: 40, y: 2))
        drag(0, below(2))
        XCTAssertEqual(moved, ["a after b"], "to its own place, before the cover, the cover itself")
        drag(1, CGPoint(x: 260, y: below(2).y))
        XCTAssertEqual(moved, ["a after b"], "beside the list")
        list.click(4)
        list.reveal(5)
        drag(5, CGPoint(x: 40, y: list.layout.rows[3].y + 2 - list.offset))
        XCTAssertEqual(moved, ["a after b"], "past one that has to stay")
        list.click(1)
        list.click(2, .extends)
        drag(1, below(3))
        XCTAssertEqual(moved, ["a after b"], "several together")
    }

    func testADragOfAPageSwapsItOnlyWithTheOneBesideIt() {
        show("abc")
        list.dragged(from: page(1, .left), to: page(1, .right))
        XCTAssertEqual(list.target, .swap(.right))
        XCTAssertEqual(list.dragged?.half, .left)
        list.dropped()
        list.dragged(from: page(1, .right), to: CGPoint(x: page(1, .right).x - 12, y: page(1, .right).y))
        XCTAssertNil(list.target, "on itself")
        list.dragged(from: page(1, .right), to: below(2))
        XCTAssertEqual(list.target, .move(to: 2, gap: 3))
        XCTAssertNil(list.dragged?.half, "elsewhere it is the sheet")
        list.dropped()
        XCTAssertEqual(swapped, ["a"])
        XCTAssertEqual(moved, ["a after b"])
    }

    func testThePictureThatIsDraggedStaysWhole() throws {
        show("abc")
        for x in [-300, 40, 900] as [CGFloat] {
            for y in [-300, 200, 900] as [CGFloat] {
                list.dragged(from: words(1), to: CGPoint(x: x, y: y))
                let dragged = try XCTUnwrap(list.dragged)
                XCTAssertTrue(CGRect(x: 0, y: 0, width: 220, height: 500).contains(dragged.frame), "\(x), \(y): \(dragged.frame)")
                XCTAssertEqual(dragged.isInside, x == 40 && y == 200)
            }
        }
    }

    func testEscapeAndOtherSheetsEndADragButNewPicturesDoNot() {
        var told: [Bool] = []
        list.onDragging = { told.append($0) }
        show("abc")
        list.dragged(from: words(1), to: below(2))
        show("abc")
        XCTAssertEqual(list.target, .move(to: 2, gap: 3), "with other pictures")
        XCTAssertTrue(list.cancelDrag())
        XCTAssertFalse(list.cancelDrag())
        list.dragged(from: words(1), to: below(2))
        list.dropped()
        XCTAssertEqual(moved, [], "the rest of the drag does nothing")
        list.letGo()
        list.dragged(from: words(1), to: below(2))
        show("acb")
        list.dragged(from: words(1), to: below(2))
        list.dropped()
        XCTAssertEqual(moved, [])
        XCTAssertEqual(told, [true, false, true, false])
        list.dragged(from: words(1), to: below(2))
        list.dropped()
        XCTAssertEqual(moved, ["a after c"], "and the next one does")
    }

    func testRestingAtAnEdgeScrollsButNotOverTheSheetItself() {
        show(String(repeating: "abcdefghijklmnopqrstuvwxyz", count: 1))
        list.dragged(from: words(1), to: CGPoint(x: 40, y: 498))
        XCTAssertTrue(list.isAtEdge)
        var now = Date()
        func rest(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { now += 1 / 60; list.tick(now) } }
        rest(0.3)
        XCTAssertEqual(list.offset, 0, "not at once")
        rest(3)
        XCTAssertGreaterThan(list.offset, 1000)
        rest(20)
        XCTAssertEqual(list.offset, list.layout.height - 500)
        list.dropped()
        XCTAssertEqual(moved, ["a after z"], "the tile it began on is long gone")
        list.reveal(1)
        list.dragged(from: page(1, .left), to: CGPoint(x: 150, y: 10))
        XCTAssertFalse(list.isAtEdge)
    }

    func testAnotherWidthKeepsWhatIsAtTheTopAndAScrollBarDoesNotComeAndGo() {
        show("abcdefgh")
        list.scrolled(to: list.layout.rows[4].y + 30)
        list.widthChanges(to: 310)
        XCTAssertEqual(list.offset - list.layout.rows[4].y, 30, accuracy: 0.5)
        // Two sheets fit only beside the bar.
        show("a")
        list.resized(to: CGSize(width: 310, height: 450), tiles: 310)
        XCTAssertGreaterThan(list.height, 450)
        list.resized(to: CGSize(width: 310, height: 450), tiles: 295)
        XCTAssertLessThan(list.layout.height, 450)
        XCTAssertGreaterThan(list.height, 450, "so the bar stays")
        list.resized(to: CGSize(width: 310, height: 600), tiles: 295)
        XCTAssertLessThan(list.height, 600)
    }

    func testOnlyTilesNearbyAreMade() {
        show(String((0..<200).map { Character(UnicodeScalar(0x4E00 + $0)!) }), selected: 100)
        XCTAssertLessThan(list.made.count, 12)
        XCTAssertTrue(list.made.contains { $0.index == 100 }, "the selected one is in sight as the list opens")
        XCTAssertFalse(list.isNear(0))
        list.makesAll = true
        XCTAssertEqual(list.made.count, 201)
        XCTAssertLessThan(list.made.filter(\.isNear).count, 12)
    }

    func testTheMenuSelectsTheSheetFirst() {
        show("abc", selected: 1)
        func titles(_ entries: [SidebarModel.MenuEntry]?) -> [String] { (entries ?? []).compactMap { if case .item(let title, _, _, _) = $0 { title } else { nil } } }
        XCTAssertNil(sidebar.menu(for: 0), "the cover has none")
        XCTAssertEqual(titles(sidebar.menu(for: 2)), ["New Spread", "Duplicate Spread", "Move Up", "Move Down", "Move to Start", "Move to End", "Swap Pages", "Delete Spread"])
        XCTAssertEqual([selected, "\(chosen)"], ["b", "[2]"])
        list.click(3, .extends)
        XCTAssertEqual(titles(sidebar.menu(for: 2)), ["New Spread", "Duplicate 2 Spreads", "Move Up", "Move Down", "Move to Start", "Move to End", "Delete 2 Spreads"])
        XCTAssertEqual([selected, list.current], ["bc", "b"], "within the selection it stays")
    }
}
