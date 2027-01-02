import ImageFlowBook
import ImageFlowBookCore
import ImageFlowEditing
import ImageFlowOpenBook
import ImageFlowUI
import XCTest

/// Several windows show one open book, each its own part of it.
@MainActor
final class SharedBookEditingTests: OpenBookTestCase {
    /// What a window does with its book, without the window.
    @MainActor
    private final class Window {
        let workspace = BookWorkspace(), editing: BookEditing
        private(set) var token: ObservationToken!, scopes: [WorkspaceRefreshScope] = [], refusals: [String] = [], steps = 0, settlings = 0, wentTo: [String] = []
        /// What its page keeps open.
        var problem: String?

        init(_ editing: BookEditing) async throws {
            self.editing = editing
            var book = BookParticipant()
            book.settlePage = { [weak self] in
                self?.settlings += 1
                return self?.problem
            }
            token = editing.observe(as: book) { [weak self] in
                guard let self else { return }
                switch $0 {
                case .changed(_, let sheets, let concernsSources): scopes.append(workspace.refreshScope(for: sheets, concernsSources: concernsSources))
                case .refused(let words): refusals.append(words)
                case .willEdit: steps += 1
                default: break
                }
            }
            try await list()
        }
        /// As a window lists the sheets of the newest book.
        func list() async throws {
            let book = try await editing.queue.book(), old = workspace.sheetIDs, new = book.book.spreads.map(\.id.text)
            let next = editing.sheetToSelect(from: old, to: new, number: await editing.session.current.number, for: token)
            workspace.show(sheetIDs: new)
            if !old.isEmpty, let next {
                wentTo.append(next)
                workspace.request(next)
            }
        }
        func close() { token.cancel() }
    }

    private let plain = ParameterAddress(sheet: nil, key: "plain"), count = ParameterAddress(sheet: nil, key: "count")
    private func value(_ setting: ParameterAddress, _ editing: BookEditing) async throws -> Value? {
        try await book(editing).parameters[setting.key]
    }
    private func revision(_ editing: BookEditing) async -> BookRevision { await editing.session.current.snapshot.revision }
    /// The observers are told by the session, which is not when the edit is answered.
    private func wait(for what: String, _ line: UInt = #line, _ isSo: () -> Bool) async throws {
        for _ in 0..<500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isSo(), what, line: line)
    }

    // MARK: Windows

    func testBothWindowsHearOfAnEditAndKeepWhatTheyShow() async throws {
        let editing = try await open(), one = try await Window(editing), two = try await Window(editing)
        one.workspace.request("empty")
        two.workspace.request("full")
        two.workspace.select(["full", "pages"])
        two.workspace.select(asset: AssetKey(.photo, "light"))
        XCTAssertEqual([one, two].map(\.workspace.requestedSheetID), ["empty", "full"])
        XCTAssertEqual([one, two].map(\.workspace.selectedSheetIDs), [["empty"], ["full", "pages"]])
        XCTAssertEqual([one, two].map(\.workspace.inspectorSubject), [.sheet("empty"), .asset(AssetKey(.photo, "light"))])

        let isPlaced = await editing.edit([.placePhoto("light", in: "hero", of: "empty", page: nil)], basedOn: revision(editing))
        XCTAssertTrue(isPlaced, editing.refusals.words)
        try await wait(for: "both hear of it") { one.scopes.count == 1 && two.scopes.count == 1 }
        XCTAssertEqual([one, two].map(\.scopes.first?.inspector), [true, false], "Only the window that shows the sheet reads its Inspector again")
        XCTAssertEqual([one, two].map(\.scopes.first?.layouts), [true, false])
        XCTAssertEqual([one, two].map(\.scopes.first?.bookSettings), [false, false])
        XCTAssertEqual([one.steps, two.steps, one.settlings, two.settlings], [1, 1, 1, 1])

        let isSet = await editing.edit([.setParameter(count, to: .number(3))], basedOn: revision(editing))
        XCTAssertTrue(isSet, editing.refusals.words)
        try await wait(for: "both hear of it") { one.scopes.count == 2 && two.scopes.count == 2 }
        XCTAssertEqual([one, two].map(\.scopes.last?.bookSettings), [true, true], "A setting of the book is shown in both")
        XCTAssertEqual([one, two].map(\.workspace.requestedSheetID), ["empty", "full"])
        XCTAssertEqual(two.workspace.selectedSheetIDs, ["full", "pages"])
        XCTAssertEqual(two.workspace.inspectorSubject, .asset(AssetKey(.photo, "light")))

        two.close()
        two.close()
        let isSetAgain = await editing.edit([.setParameter(count, to: .number(4))], basedOn: revision(editing))
        XCTAssertTrue(isSetAgain, editing.refusals.words)
        try await wait(for: "the other one still hears") { one.scopes.count == 3 }
        XCTAssertEqual([two.scopes.count, two.steps, two.settlings], [2, 2, 2])
    }

    func testAWindowThatIsGoneIsNotTold() async throws {
        let editing = try await open(), one = try await Window(editing)
        weak var gone: Window?
        do {
            let two = try await Window(editing)
            two.problem = "It would keep every edit."
            gone = two
        }
        XCTAssertNil(gone)
        let isSet = await editing.edit([.setParameter(count, to: .number(3))], basedOn: revision(editing))
        XCTAssertTrue(isSet, editing.refusals.words)
        XCTAssertEqual(one.settlings, 1)
    }

    func testAnEditWaitsForThePagesOfAllWindowsUntilOneKeepsSomething() async throws {
        let editing = try await open(), windows = [try await Window(editing), try await Window(editing), try await Window(editing)]
        windows[1].problem = "The text is too long."
        let before = await revision(editing), isKept = await editing.edit([.setParameter(count, to: .number(3))], basedOn: before)
        XCTAssertFalse(isKept)
        XCTAssertEqual(windows.map(\.settlings), [1, 1, 0])
        XCTAssertEqual(windows.map(\.steps), [1, 1, 1])
        XCTAssertEqual(editing.refusals.words, "The text is too long.")
        let after = await revision(editing)
        XCTAssertEqual(before, after)
        windows[1].problem = nil
        let isMade = await editing.edit([.setParameter(count, to: .number(3))], basedOn: before)
        XCTAssertTrue(isMade)
        XCTAssertEqual(windows.map(\.settlings), [2, 2, 1])
    }

    func testWhatAWindowAskedForIsAnsweredThere() async throws {
        let editing = try await open(), one = try await Window(editing), two = try await Window(editing)
        one.workspace.request("empty")
        two.workspace.request("pages")

        // A refusal.
        editing.begin(for: two.token) { await editing.edit([.placePhoto("nobody", in: "hero", of: "empty", page: nil)], basedOn: self.revision(editing)) }
        await editing.whenDone()
        XCTAssertEqual([one.refusals.count, two.refusals.count], [0, 1])
        // Nobody's is for all.
        editing.refuse("Not taken.")
        XCTAssertEqual([one.refusals.count, two.refusals.count], [1, 2])

        // The sheet that a new one is.
        editing.begin(for: two.token) { await editing.editSheets([.duplicateSpread("full")], label: "Duplicated", basedOn: self.revision(editing), ifStale: .apply) }
        await editing.whenDone()
        try await one.list()
        try await two.list()
        XCTAssertEqual(one.workspace.requestedSheetID, "empty")
        XCTAssertEqual(two.wentTo.count, 1)
        XCTAssertEqual(two.workspace.requestedIndex, two.workspace.index(of: "full").map { $0 + 1 })

        // Undo goes to its sheet in the window where it was chosen.
        editing.undo(for: one.token)
        await editing.whenDone()
        try await one.list()
        try await two.list()
        XCTAssertEqual(two.wentTo.count, 1)
        XCTAssertFalse(two.workspace.sheetIDs.contains(two.wentTo[0]))
    }

    // MARK: Settings of the book

    func testASettingIsRefusedOnlyIfSomebodyElseChangedIt() async throws {
        let editing = try await open(), one = BookSettingEdits(editing), two = BookSettingEdits(editing), shown = await revision(editing)
        // An edit of a sheet, and one of another setting, are no reason.
        let isPlaced = await editing.edit([.placePhoto("light", in: "hero", of: "empty", page: nil)], basedOn: shown), isOther = await two.set(plain, to: .text("two"), label: "Plain", shown: shown)
        XCTAssertTrue(isPlaced && isOther, editing.refusals.words)
        let first = await one.set(count, to: .number(3), label: "Count", shown: shown)
        XCTAssertTrue(first, editing.refusals.words)
        // Its own second step comes before the control shows the first.
        let second = await one.set(count, to: .number(4), label: "Count", shown: shown)
        XCTAssertTrue(second, editing.refusals.words)
        let own = try await value(count, editing)
        XCTAssertEqual(own, .number(4))

        // The other window still shows the first value.
        let isStale = await two.set(count, to: .number(9), label: "Count", shown: shown)
        XCTAssertFalse(isStale)
        XCTAssertEqual(editing.refusals.count, 1)
        let kept = try await value(count, editing)
        XCTAssertEqual(kept, .number(4))
        let isMade = await two.set(count, to: .number(9), label: "Count", shown: revision(editing))
        XCTAssertTrue(isMade, editing.refusals.words)
        // Now the first one is behind, its own steps notwithstanding.
        let isBehind = await one.set(count, to: .number(5), label: "Count", shown: shown)
        XCTAssertFalse(isBehind)
        let last = try await value(count, editing)
        XCTAssertEqual(last, .number(9))
    }

    func testStepsOfOneControlThatAreNotAwaitedAreAllMade() async throws {
        let editing = try await open(), edits = BookSettingEdits(editing), shown = await revision(editing)
        for number in 3...6 { editing.begin { _ = await edits.set(self.count, to: .number(Double(number)), label: "Count", shown: shown) } }
        await editing.whenDone()
        XCTAssertEqual(editing.refusals.count, 0, editing.refusals.words)
        let last = try await value(count, editing)
        XCTAssertEqual(last, .number(6))
    }

    func testAFormatIsRefusedAfterAnotherFormatAndNotAfterASheet() async throws {
        let editing = try await open(), one = BookSettingEdits(editing), two = BookSettingEdits(editing), shown = await revision(editing)
        let isPlaced = await editing.edit([.placePhoto("light", in: "hero", of: "empty", page: nil)], basedOn: shown)
        XCTAssertTrue(isPlaced, editing.refusals.words)
        let isSelected = await one.select(format: "square", label: "Square", shown: shown)
        XCTAssertTrue(isSelected, editing.refusals.words)
        let isStale = await two.select(format: "landscape", label: "Landscape", shown: shown)
        XCTAssertFalse(isStale)
        let format = try await book(editing).bookSettings().formats?.current
        XCTAssertEqual(format, "square")
    }
}

private extension BookWorkspace {
    /// A book of which only the sheets are said.
    func show(sheetIDs: [String]) {
        let list = SheetList(rows: sheetIDs.map { .init(id: ExactString($0), pages: "", name: "", isMovable: true, canSwapPages: false) })
        show(ShownSheets(number: 0, revision: BookRevision(id: ""), state: list, info: BookInfo(title: "", hasCover: false), pages: PageSteps(halves: []), split: []))
    }
}
