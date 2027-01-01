import Foundation
import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowUI
import XCTest

/// What the app does in place of the page where a sheet is right-clicked: the menus, and the caption of a photo.
@MainActor
final class SheetMenusTests: XCTestCase {
    private func titles(_ menu: [MenuEntry]) -> [String] {
        menu.map { switch $0 { case .item(let title, let isEnabled, let isChecked, _): (isEnabled ? "" : "-") + title + (isChecked ? " ✓" : ""); case .submenu(let title, let of): "\(title)(\(titles(of).joined(separator: ", ")))"; case .separator: "|" } }
    }
    private func titles(_ menu: BoxMenu) -> [[String]] { menu.groups.map { $0.map { ($0.isEnabled ? "" : "-") + $0.title } } }

    // MARK: A box

    func testTheMenuOfABoxGoesByWhatIsInIt() {
        let edits = AssetCommandContext(acceptsEdits: true, canPlace: true), photo = AssetSubject(kind: .photo, id: "shore", state: .available, hasFile: true)
        XCTAssertEqual(titles(BoxMenu(isPhoto: true, content: nil, canCrop: true, context: edits)),
                       [["Choose Photo File…", "-Adjust Crop", "-Reset Crop"], ["-Rotate Left", "-Rotate Right", "-Flip Horizontally", "-Flip Vertically"]])
        let full = titles(BoxMenu(isPhoto: true, content: photo, canCrop: false, context: edits))
        XCTAssertEqual(full[0], ["Choose Photo File…", "-Adjust Crop", "Reset Crop", "Edit Caption…"], "The page cannot open this one")
        XCTAssertEqual(full.last, ["Remove Photo"])
        XCTAssertEqual(titles(BoxMenu(isPhoto: false, content: nil, context: edits)), [["Choose Markdown File…"]])
    }
    func testTheMenuOfABoxInABookForReadingOnlyChangesNothing() {
        let context = AssetCommandContext(acceptsEdits: false, canPlace: true), photo = AssetSubject(kind: .photo, id: "shore", state: .available, hasFile: true)
        let allowed = BoxMenu(isPhoto: true, content: photo, canCrop: true, context: context).groups.joined().filter(\.isEnabled).map(\.title)
        XCTAssertEqual(allowed, ["Quick Look", "Show in Assets"])
    }

    // MARK: A sheet

    private func layout(_ id: String, _ label: String) -> LayoutChoice { LayoutChoice(id: id, label: label, allowed: true, span: .spread, consequence: "", aspectRatio: 1) }
    private func sidebar() -> SidebarModel {
        let all = SheetList.Actions(add: true, duplicate: true, delete: true, up: true, down: true, start: true, end: true), workspace = BookWorkspace(), model = SidebarModel(workspace: workspace)
        let list = SheetList(rows: ["a", "b"].map { CommandRulesTests.row($0, isMovable: true, all) })
        workspace.show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: list, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: []), split: []))
        workspace.request("a")
        model.update(items: list.ids.map { SheetItem(url: URL(fileURLWithPath: "/tmp/\($0).png")) }, state: list)
        return model
    }
    /// A page of a sheet with a layout for each gets its own layouts, which go to who asked and not to the sheet.
    func testTheMenuOfAPageHasTheLayoutsOfThatPage() throws {
        let model = sidebar()
        var chosen: [String] = [], ran = 0
        model.onCommand = { _, _ in ran += 1 }
        let menu = try XCTUnwrap(model.menu(for: 0, layouts: .init(choices: [layout("one", "One"), layout("two", "Two")], current: "two") { chosen.append($0) }))
        XCTAssertTrue(titles(menu).contains("Change Layout(One, Two ✓)"), "\(titles(menu))")
        for case .submenu(_, let choices) in menu { if case .item(_, _, _, let choose) = choices[0] { choose() } }
        XCTAssertEqual(chosen, ["one"])
        XCTAssertEqual(ran, 0)
        let single = try XCTUnwrap(model.menu(for: 0, layouts: .init(choices: [layout("one", "One")], current: "one") { _ in }))
        XCTAssertFalse(titles(single).contains { $0.hasPrefix("Change Layout") }, "There is nothing to choose")
    }
    func testWhileSomethingIsOpenTheSheetsStayAsTheyAre() throws {
        let model = sidebar(), menu = try XCTUnwrap(model.menu(for: 0, isEditing: true))
        for case .item(let title, let isEnabled, _, _) in menu { XCTAssertFalse(isEnabled, title) }
        XCTAssertTrue(try XCTUnwrap(model.menu(for: 0)).contains { if case .item(_, true, _, _) = $0 { true } else { false } })
    }

    // MARK: A caption

    private func editor(_ text: String = "Old", save: @escaping (String) async -> String? = { _ in nil }) -> CaptionEditor { CaptionEditor(photo: "shore", text: text, isPrinted: true, elsewhere: nil, save: save) }

    func testACaptionThatIsRefusedStays() async {
        var answers: [String?] = ["The book is busy.", nil], saved: [String] = [], ended = 0
        let editor = editor { saved.append($0); return answers.removeFirst() }
        editor.onEnd = { ended += 1 }
        editor.text = "New"
        let first = await editor.finish()
        XCTAssertEqual([first, editor.problem, editor.text], ["The book is busy.", "The book is busy.", "New"])
        XCTAssertEqual(ended, 0)
        let second = await editor.finish()
        XCTAssertNil(second)
        XCTAssertEqual(saved, ["New", "New"])
        XCTAssertEqual(ended, 1)
        XCTAssertFalse(editor.isChanged, "A close does not save it again")
    }
    func testACaptionThatIsAskedForTwiceIsSavedOnce() async {
        var saves = 0
        let editor = editor { _ in saves += 1; try? await Task.sleep(for: .milliseconds(30)); return nil }
        editor.text = "New"
        async let one = editor.finish(), other = editor.finish()
        _ = await (one, other)
        XCTAssertEqual(saves, 1)
    }
    func testAnUnchangedCaptionIsNoEdit() async {
        let editor = editor { _ in XCTFail("saved"); return nil }
        var hasEnded = false
        editor.onEnd = { hasEnded = true }
        await editor.finish()
        XCTAssertTrue(hasEnded)
    }
    func testAnEarlierCaptionIsOfferedUntilItIsTakenOrDismissed() {
        for (isTaken, text) in [(true, "Lost"), (false, "Old")] {
            let editor = editor()
            var typed: [String] = [], forgotten = 0
            editor.onType = { typed.append($0) }
            editor.offer(RecoveredText(session: "s", text: "Lost", typedAt: .now, isOutdated: false)) {
                XCTAssertEqual(typed, isTaken ? ["Lost"] : [], "It has a backup of its own before the old one goes")
                forgotten += 1
            }
            editor.answer(isTaken: isTaken)
            XCTAssertEqual(editor.text, text)
            XCTAssertNil(editor.recovered)
            XCTAssertEqual(forgotten, 1)
        }
    }
}
