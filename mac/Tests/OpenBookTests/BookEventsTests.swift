import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowPageChannel
import XCTest
@testable import ImageFlowOpenBook

/// What those who show an open book are told of it (`BookEditing.observe`), and what they can read at any time (`BookStatus`).
@MainActor
final class BookEventsTests: OpenBookTestCase {
    private func retitle(_ title: String) -> [EditOperation] { [.setTitle(ExactString(title))] }
    private func revision(_ editing: BookEditing) async -> BookRevision { await editing.session.current.snapshot.revision }
    private func wait(for what: String, _ line: UInt = #line, _ isSo: () -> Bool) async throws {
        for _ in 0..<500 where !isSo() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isSo(), what, line: line)
    }
    /// The kinds of what was told, with the number of the book.
    private func word(_ event: BookEditing.Event) -> String {
        switch event {
        case .willEdit(let operations): operations == nil ? "step" : "will edit"
        case .changed(let number, _, _): "changed \(number)"
        case .drawn: "drawn"
        case .refused: "refused"
        case .notice: "notice"
        case .templateChanged: "template"
        }
    }

    func testEachChangeIsToldOnceAndInOrderAfterTheStatusHasIt() async throws {
        let editing = try await open()
        try await wait(for: "the first book") { editing.status.number > 0 }
        let first = editing.status.number
        var heard: [String] = [], known: [Int] = []
        let token = editing.observe { [weak editing] in
            heard.append(self.word($0))
            if case .changed = $0, let editing { known.append(editing.status.number) }
        }
        XCTAssertEqual(heard, [], "What was before is no event")
        for title in ["One", "Two"] {
            let isMade = await editing.edit(retitle(title), basedOn: await revision(editing), ifStale: .refuse)
            XCTAssertTrue(isMade)
        }
        try await wait(for: "both") { heard.count >= 4 }
        XCTAssertEqual(heard.filter { $0 != "drawn" }.sorted(), ["changed \(first + 1)", "changed \(first + 2)", "will edit", "will edit"])
        XCTAssertEqual(known, [first + 1, first + 2], "Whoever hears of a book finds it in the status")
        XCTAssertLessThan(heard.firstIndex(of: "will edit")!, heard.firstIndex(of: "changed \(first + 1)")!)
        XCTAssertLessThan(heard.firstIndex(of: "changed \(first + 1)")!, heard.firstIndex(of: "changed \(first + 2)")!)
        token.cancel()
    }

    func testOneThatComesLateReadsWhatIsSoAndOneThatIsGoneHearsNothing() async throws {
        let editing = try await open()
        var early = 0, forgotten = 0
        let first = editing.observe { _ in early += 1 }
        var second: ObservationToken? = editing.observe { _ in forgotten += 1 }
        XCTAssertNotNil(second)
        second = nil
        _ = await editing.edit(retitle("Before"), label: "Title", basedOn: await revision(editing), ifStale: .refuse)
        try await wait(for: "its history") { editing.status.history.canUndo }
        editing.status.take(PageNames(revision: "r", names: [:]))
        XCTAssertEqual(forgotten, 0, "It was let go")
        XCTAssertGreaterThan(early, 0)

        var late: [String] = []
        let third = editing.observe { late.append(self.word($0)) }
        XCTAssertEqual(late, [])
        XCTAssertEqual(editing.status.history.undo, "Title")
        XCTAssertEqual(editing.status.sheetNames?.revision, "r")
        first.cancel()
        let before = early
        _ = await editing.edit(retitle("After"), basedOn: await revision(editing), ifStale: .refuse)
        try await wait(for: "the other one") { late.contains { $0.hasPrefix("changed") } }
        XCTAssertEqual(early, before, "Cancelled")
        third.cancel()
    }

    /// The first one that hears takes the second one away.
    func testNothingIsToldAnyMoreToOneThatIsTakenAwayMeanwhile() async throws {
        let editing = try await open()
        var other: ObservationToken?, heard = 0
        let first = editing.observe { _ in other?.cancel() }
        other = editing.observe { _ in heard += 1 }
        editing.refuse("No.")
        XCTAssertEqual(heard, 0)
        XCTAssertTrue(first.isActive)
    }

    func testARefusalIsForTheWindowThatAsked() async throws {
        let editing = try await open()
        var words: [[String]] = [[], []]
        let windows = (0..<2).map { index in editing.observe { if case .refused(let message) = $0 { words[index].append(message) } } }
        editing.refuse("First", for: windows[0])
        editing.refuse("Second", for: windows[1])
        editing.refuse("Nobody's")
        XCTAssertEqual(words, [["First", "Nobody's"], ["Second", "Nobody's"]])
        windows[0].cancel()
        // Its window is gone: the others are told rather than nobody.
        editing.refuse("Late", for: windows[0])
        XCTAssertEqual(words, [["First", "Nobody's"], ["Second", "Nobody's", "Late"]])
    }

    /// State can be followed: the newest counts, and it is shown once for all that changes together.
    func testTheHistoryIsFollowed() async throws {
        let editing = try await open()
        var shown: [String?] = []
        let follower = Follower(of: { editing.status.history.undo }) { shown.append($0) }
        XCTAssertEqual(shown, [nil])
        editing.update(BookHistoryState(undo: "One", redo: nil))
        editing.update(BookHistoryState(undo: "Two", redo: nil))
        try await wait(for: "the newest") { shown.count > 1 }
        XCTAssertEqual(shown, [nil, "Two"])
        follower.end()
        editing.update(BookHistoryState(undo: "Three", redo: nil))
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(shown, [nil, "Two"], "It has ended")
    }
}
