import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPanels
import ImageFlowUI
import XCTest

/// What a window shows in its panels follows its selection and the book, without anybody asking for it (`PanelReader`).
@MainActor
final class PanelReaderTests: OpenBookTestCase {
    /// A window without one: what its panels were given.
    @MainActor
    private final class Window {
        let workspace = BookWorkspace(), editing: BookEditing, source: SwiftPanels
        private(set) var reader: PanelReader!, token: ObservationToken!
        private(set) var sheets: [ShownSheets] = [], layouts: [String] = [], inspector: [String] = [], kept: [String] = [], settings: [String] = [], withoutSheet = 0
        var needsTiles = false

        init(_ editing: BookEditing) async throws {
            self.editing = editing
            source = SwiftPanels(editing.queue, editing.pictures, editing.declarations, editing.sites, editing.drawings, editing.status)
            workspace.show(try await source.sheets())
            reader = PanelReader(workspace, source, .init(
                sheets: { [weak self] in
                    self?.workspace.show($0)
                    self?.sheets.append($0)
                },
                layouts: { [weak self] in self?.layouts.append($0.state.spreadId) },
                inspector: { [weak self] in self?.inspector.append($0.state.spreadId) },
                kept: { [weak self] in self?.kept.append($1) },
                bookSettings: { [weak self] in self?.settings.append($0.revision.id) },
                noSheet: { [weak self] in self?.withoutSheet += 1 },
                needsTiles: { [weak self] in self?.needsTiles == true }))
            token = editing.observe { [weak self] in
                guard let self, case .changed(_, let sheets, let concernsSources) = $0 else { return }
                workspace.outdate(workspace.refreshScope(for: sheets, concernsSources: concernsSources).panels)
            }
        }
        var isSettled: Bool { WorkspacePanel.allCases.allSatisfy(workspace.isSettled) }
        func readings() -> [Int] { WorkspacePanel.allCases.map(workspace.readings) }
        func close() {
            token.cancel()
            reader.end()
        }
    }
    private func wait(for what: String, _ line: UInt = #line, _ isSo: () -> Bool) async throws {
        for _ in 0..<1000 where !isSo() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isSo(), what, line: line)
    }
    private func opened(_ count: Int = 1) async throws -> (BookEditing, [Window]) {
        let editing = try await open()
        try await editing.drawings.open()
        var windows: [Window] = []
        for _ in 0..<count { windows.append(try await Window(editing)) }
        return (editing, windows)
    }
    private func revision(_ editing: BookEditing) async -> BookRevision { await editing.session.current.snapshot.revision }

    func testASelectionIsReadOnceWhateverItPassedOnTheWay() async throws {
        let (_, windows) = try await opened(), window = windows[0]
        XCTAssertEqual(window.readings(), [0, 0, 0, 0, 0], "Nobody has asked for anything")
        for sheet in ["empty", "pages", "half", "full"] { window.workspace.request(sheet) }
        XCTAssertFalse(window.workspace.isSettled(.inspector), "What is on show is of another sheet from now on, also before it is read again")
        try await wait(for: "the panels") { window.isSettled }
        XCTAssertEqual([window.layouts, window.inspector, window.kept], [["full"], ["full"], ["full"]])
        XCTAssertEqual([window.workspace.readings(of: .sheets), window.workspace.readings(of: .bookSettings)], [0, 0], "They are about no sheet")

        // Gone and back: the book may be another one since.
        window.workspace.request("empty")
        window.workspace.request("full")
        try await wait(for: "the panels again") { window.isSettled }
        XCTAssertEqual(window.inspector, ["full", "full"])
        // The same sheet again is no news.
        window.workspace.request("full")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(window.inspector.count, 2)
    }

    func testAPageAPhotoAndAnAsset() async throws {
        let (_, windows) = try await opened(), window = windows[0], workspace = window.workspace
        workspace.request("pages")
        try await wait(for: "the sheet") { window.isSettled }
        workspace.request(side: .right)
        try await wait(for: "its right page") { window.isSettled }
        XCTAssertEqual([window.layouts.count, window.inspector.count], [2, 2])

        workspace.select(photo: .init(spread: "pages", page: .right, box: "hero"))
        try await wait(for: "the photo's settings") { window.isSettled }
        XCTAssertEqual([window.layouts.count, window.inspector.count], [2, 3], "The layouts are not about it")
        // Neither takes anything away from what the Inspector has of the sheet.
        workspace.select(photo: nil)
        workspace.select(asset: AssetKey(.photo, "shore"))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual([window.layouts.count, window.inspector.count], [2, 3])
        XCTAssertTrue(window.isSettled)

        // An answer that was on its way is not taken any more, so it is asked for again.
        workspace.outdate([.inspector])
        try await wait(for: "the question") { workspace.readings(of: .inspector) == 4 }
        workspace.select(asset: nil)
        try await wait(for: "the answer") { window.isSettled }
        XCTAssertEqual(window.inspector.count, 4)
    }

    func testAnEditIsReadByTheWindowsThatShowIt() async throws {
        let (editing, windows) = try await opened(2), (one, two) = (windows[0], windows[1])
        one.workspace.request("empty")
        two.workspace.request("full")
        try await wait(for: "both") { one.isSettled && two.isSettled }
        let (before, other) = (one.readings(), two.readings())
        let isPlaced = await editing.edit([.placePhoto("light", in: "hero", of: "empty", page: nil)], basedOn: await revision(editing))
        XCTAssertTrue(isPlaced, editing.refusals.words)
        try await wait(for: "the list of sheets in both") { one.sheets.count == 1 && two.sheets.count == 1 && one.isSettled && two.isSettled }
        // In the order of the panels: sheets, settings of the book, layouts, Inspector, what was set aside.
        XCTAssertEqual(zip(one.readings(), before).map(-), [1, 0, 1, 1, 1])
        XCTAssertEqual(zip(two.readings(), other).map(-), [1, 0, 0, 0, 0])
        XCTAssertEqual([one, two].map(\.workspace.requestedSheetID), ["empty", "full"])

        one.close()
        let isPlacedAgain = await editing.edit([.placePhoto("shore", in: "hero", of: "empty", page: nil)], basedOn: await revision(editing))
        XCTAssertTrue(isPlacedAgain, editing.refusals.words)
        try await wait(for: "the one that is left") { two.sheets.count == 2 }
        XCTAssertEqual(one.sheets.count, 1)
    }

    func testNewsOfThePageAndTheTemplateAreReadWhereTheyCount() async throws {
        let (editing, windows) = try await opened(2), (one, two) = (windows[0], windows[1])
        for window in windows { window.workspace.request("full") }
        try await wait(for: "both") { one.isSettled && two.isSettled }
        // What the sheets are called is the same for all windows, whichever has the page.
        let revision = await revision(editing)
        editing.status.take(PageNames(revision: revision.id, names: ["full": "The long beach"]))
        try await wait(for: "the name in both") { windows.allSatisfy { $0.workspace.sheets?.rows.first { $0.id.text == "full" }?.name == "The long beach" } }
        XCTAssertEqual(windows.map { $0.workspace.readings(of: .inspector) }, [1, 1])
        // And for one that comes later.
        let late = try await Window(editing)
        try await wait(for: "the name in a new one") { late.workspace.sheets?.rows.first { $0.id.text == "full" }?.name == "The long beach" }

        let before = one.readings(), other = two.readings()
        one.source.templateChanged()
        try await wait(for: "all of it") { one.readings() == before.map { $0 + 1 } && one.isSettled }
        XCTAssertEqual(two.readings(), other, "Each window hears of the template itself")
    }

    func testABookWithoutSheetsAndAWindowThatGoes() async throws {
        let (editing, windows) = try await opened(), window = windows[0]
        window.workspace.request("full")
        try await wait(for: "the sheet") { window.isSettled }
        window.workspace.show(ShownSheets(number: 99, revision: await revision(editing), state: SheetList(), info: try XCTUnwrap(window.workspace.shownSheets).info, pages: PageSteps(halves: []), split: []))
        try await wait(for: "nothing") { window.withoutSheet == 1 }
        XCTAssertTrue(window.workspace.isSettled(.inspector))
        XCTAssertEqual(window.inspector, ["full"])

        // What was asked for just before is not shown any more, and nothing is asked for.
        let other = try await Window(editing)
        other.workspace.request("full")
        // No pause in between: the answer would be there.
        while other.workspace.readings(of: .inspector) == 0 { await Task.yield() }
        other.close()
        other.workspace.request("empty")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(other.inspector, [])
        XCTAssertEqual(other.workspace.readings(of: .inspector), 1)
    }
}
