import XCTest
@testable import ImageFlowBookCore

/// The history of an open book, and what an edit leaves alone.
final class HistoryTests: XCTestCase {
    private func open(_ name: String = "edits-everything", id: String? = nil) throws -> LiveSession {
        let golden = try Golden.named(name)
        return LiveSession(book: try LiveBook(project: Array(golden.text("project").utf8), photos: Array(golden.text("photos").utf8), template: golden.template(), id: id))
    }
    private func title(_ value: String) throws -> JSON { try parameter("plain", value) }
    private func parameter(_ key: String, _ value: String) throws -> JSON { .list([.record([("op", .string("set_parameter")), ("scope", .string("document")), ("key", .string(key)), ("value", .string(value))])]) }
    private struct Files: Equatable { let project: [UInt8], photos: [UInt8]; init(_ book: LiveBook) { project = book.projectFile(); photos = book.photosFile() } }

    /// All batches of all cases in one session: a long history, taken back and repeated to the same bytes at every step.
    func testUndoAndRedoGiveTheSameBytes() throws {
        for name in ["edits-everything", "edits-quirks", "edits-single-pages"] {
            var session = try open(name, id: "11111111-2222-4333-8444-555555555555")
            // The first Undo of a book writes where its photos are the way the app does (`PhotoTable.restored`), once.
            try session.apply(parameter("theme", name.ends(with: "quirks") ? "light" : "dark"))
            try session.undo()
            var states = [Files(session.book)]
            for item in try Golden.named(name).cases {
                for step in item.array("steps")?.items.compactMap(\.object) ?? [] {
                    guard step.string("do") == nil, let operations = step["do"], states.count < 100, let edit = try? session.apply(operations, random: countedBytes(from: states.count * 40)), !edit.change.isEmpty else { continue }
                    states.append(Files(session.book))
                }
            }
            XCTAssertEqual(states.count, 100, name)
            for round in 1...2 {
                for expected in states.dropLast().reversed() {
                    let before = session.book, change = try XCTUnwrap(session.undo())
                    XCTAssertTrue(Files(session.book) == expected, "\(name), round \(round): undo gives other bytes")
                    XCTAssertNil(ChangeCheck.problem(change, before, session.book), name)
                }
                XCTAssertNil(try session.undo())
                XCTAssertFalse(session.canUndo)
                for expected in states.dropFirst() {
                    let before = session.book, change = try XCTUnwrap(session.redo())
                    XCTAssertTrue(Files(session.book) == expected, "\(name), round \(round): redo gives other bytes")
                    XCTAssertNil(ChangeCheck.problem(change, before, session.book), name)
                }
                XCTAssertNil(try session.redo())
                XCTAssertFalse(session.canRedo)
            }
        }
    }

    func testLabelsAndLimit() throws {
        var session = LiveSession(book: try open().book, historyLimit: 3)
        for n in 1...5 { try session.apply(title("\(n)"), label: "Edit \(n)") }
        XCTAssertEqual(session.undoLabel, "Edit 5")
        for _ in 1...3 { XCTAssertNotNil(try session.undo()) }
        XCTAssertNil(try session.undo(), "only three steps are kept")
        XCTAssertEqual(session.book.parameters["plain"]?.text, "2")
        XCTAssertEqual(session.redoLabel, "Edit 3")
        // A new edit takes the place of what was undone; one that changes nothing, or is refused, does not.
        try session.apply(title("2"), label: "Nothing")
        XCTAssertThrowsError(try session.apply(.list([])))
        XCTAssertEqual(session.redoLabel, "Edit 3")
        try session.apply(title("other"), label: "Another")
        XCTAssertFalse(session.canRedo)
        XCTAssertEqual(session.undoLabel, "Another")
    }

    func testABookGetsItsIDWithTheFirstChangeAndKeepsItWhenThatIsUndone() throws {
        var session = try open("edits-starter")
        XCTAssertNil(session.book.id)
        try session.apply(parameter("theme", "dark"), makeID: { "made-id" })
        XCTAssertEqual(session.book.id, "made-id")
        try session.undo()
        XCTAssertEqual(session.book.id, "made-id")
        try session.apply(parameter("theme", "dark"), makeID: { "another" })
        XCTAssertEqual(session.book.id, "made-id")
    }

    func testAnEditSharesWhatItDoesNotTouch() throws {
        var session = try open()
        let before = session.book, bytes = Files(before)
        let edit = try session.apply(.list([.record([("op", .string("set_parameter")), ("scope", .string("spread")), ("spread", .string("every")), ("key", .string("count")), ("value", .number(7))])]))
        XCTAssertEqual(edit.change.spreads.map(\.id), ["every"])
        XCTAssertEqual(zip(before.spreads, session.book.spreads).filter { $0 !== $1 }.count, 1)
        XCTAssertTrue(before.photos === session.book.photos)
        XCTAssertTrue(Files(before) == bytes, "the earlier state changed")
        try session.undo()
        XCTAssertTrue(before.spreads.elementsEqual(session.book.spreads, by: ===), "Undo gives the sheets there were")
    }

    /// What a page gets for one step of a slider.
    func testTheRecordOfAChange() throws {
        var session = try open()
        let edit = try session.apply(.list([.record([("op", .string("set_parameter")), ("scope", .string("box")), ("spread", .string("every")), ("owner", .string("hero")), ("key", .string("ratio")), ("value", .number(0.5))])]))
        XCTAssertEqual(shown(.object(edit.change.record().object)), #"{"spreads":[{"index":6,"id":"every"}],"parameters":[{"sheet":"every","box":"hero","key":"ratio","value":0.5}],"files":["project.json"]}"#)
        let full = edit.change.record(with: session.book)
        XCTAssertEqual(full["spreads"]?.list?.first?.record?["state"]?.record, session.book.sheet("every")?.record)
        let back = try XCTUnwrap(session.undo())
        XCTAssertEqual(back.parameters.first?.value, .number(1), "the value it had")
        let moved = try session.apply(.list([.record([("op", .string("move_spread")), ("spread", .string("every")), ("after", .string("pages"))])])).change
        XCTAssertEqual(moved.order, .moved(id: "every", from: 6, to: 7))
        XCTAssertTrue(moved.spreads.isEmpty)
    }

    /// All of a batch or nothing of it, and an error that says which operation it was.
    func testARefusedBatchChangesNothing() throws {
        var session = try open()
        let before = Files(session.book)
        let operations = JSON.list([.record([("op", .string("set_parameter")), ("scope", .string("document")), ("key", .string("plain")), ("value", .string("new"))]),
                                    .record([("op", .string("move_spread")), ("spread", .string("nowhere")), ("after", .null)])])
        XCTAssertThrowsError(try session.apply(operations)) { error in
            XCTAssertEqual(error as? CommandError, CommandError("SPREAD_NOT_FOUND", "Spread nowhere does not exist.", operationIndex: 1))
        }
        XCTAssertTrue(Files(session.book) == before)
        XCTAssertFalse(session.canUndo)
        // An operation of the TypeScript rules that has no command here yet says so, and does not pass for a mistake.
        XCTAssertThrowsError(try session.apply(.list([.record([("op", .string("set_title")), ("title", .string("x"))])]))) { XCTAssertEqual(($0 as? CommandError)?.code, "UNSUPPORTED_OPERATION") }
    }
    func testEveryCommandHasItsOwnName() {
        XCTAssertEqual(Set(bookCommands.map { ExactString($0.name) }).count, bookCommands.count)
    }
}
