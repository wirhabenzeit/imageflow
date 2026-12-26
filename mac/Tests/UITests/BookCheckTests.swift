import ImageFlowUI
import XCTest

@MainActor
final class BookCheckTests: XCTestCase {
    private typealias Item = BookCheckRow.Item

    private func rows() -> [BookCheckRow] {
        [BookCheckRow(key: "error photo-resolution-low", level: .error, title: "Low resolution", detail: "Too few pixels.", fix: "Zoom out.",
                      items: [Item(key: "a", spread: "s1", copy: "A"), Item(key: "b", spread: "s2", page: "right", copy: "B")]),
         BookCheckRow(key: "warning photo-box-empty", level: .warning, title: "Empty photo box",
                      items: [Item(key: "c", cover: true, copy: "C"), Item(key: "d", copy: "D")]),
         BookCheckRow(key: "info other-mac", level: .info, title: "2 originals are on another Mac.", away: "other-mac",
                      scoped: ["s1": "1 original is on another Mac."], items: [Item(key: "e", spread: "s1", copy: "E"), Item(key: "f", spread: "s2", copy: "F")])]
    }

    private func state() -> (BookCheckState, () -> [String]) {
        let state = BookCheckState()
        final class Log { var lines: [String] = [] }
        let log = Log()
        state.onGo = { log.lines.append("go " + $0.key) }
        state.onClear = { log.lines.append("clear") }
        state.onCopy = { log.lines.append("copy " + $0) }
        state.pageNumbers = ["s1": "2–3", "s2": "4–5"]
        state.update(rows: rows(), checking: false, hasReport: true)
        return (state, { defer { log.lines = [] }; return log.lines })
    }

    func testRowsDecodeAsThePageSendsThem() throws {
        let json = #"[{"key":"warning photo-box-empty","level":"warning","title":"Empty photo box","messages":[],"items":[{"key":"k","cover":true,"box":"hero","copy":"Cover: empty","source":{"kind":"photo","id":"p","name":"Harbour"}}]}]"#
        let row = try XCTUnwrap(JSONDecoder().decode([BookCheckRow].self, from: Data(json.utf8)).first)
        XCTAssertEqual(row.level, .warning)
        XCTAssertEqual(row.items.first?.target, ".cover")
        XCTAssertEqual(row.items.first?.source?.name, "Harbour")
    }

    func testInformationalRowsAreNotCounted() {
        XCTAssertEqual(rows().countsText, "2 errors · 2 warnings")
        XCTAssertEqual([BookCheckRow]().countsText, "No issues")
        XCTAssertEqual(rows().filter { $0.level == .info }.countsText, "No issues")
        let (state, _) = state()
        XCTAssertEqual(state.heading, "2 errors · 2 warnings")
        XCTAssertNil(state.emptyText)
        state.update(rows: rows().filter { $0.level == .info }, checking: false, hasReport: true)
        XCTAssertEqual(state.emptyText, "No issues found.")
    }

    func testTheWorstFindingMarksASheet() {
        var all = rows()
        all.append(BookCheckRow(key: "w", level: .warning, title: "W", items: [Item(key: "x", spread: "s1"), Item(key: "y", spread: "s3")]))
        XCTAssertEqual(all.marks, ["s1": .error, "s2": .error, ".cover": .warning, "s3": .warning])
    }

    func testPreviousAndNextGoThroughEveryPlaceOfEveryProblem() {
        let (state, log) = state()
        XCTAssertEqual(state.stops.map(\.key), ["a", "b", "c", "d"])
        XCTAssertEqual(state.positionText, "")
        XCTAssertTrue(state.canStepForward)
        state.step(forward: true)
        state.step(forward: true)
        XCTAssertEqual(state.positionText, "2 of 4")
        XCTAssertEqual(log(), ["go a", "go b"])
        state.step(forward: true)
        state.step(forward: true)
        // One that is on no sheet is only marked.
        XCTAssertEqual(state.positionText, "4 of 4")
        XCTAssertEqual(log(), ["go c", "clear"])
        XCTAssertFalse(state.canStepForward)
        state.step(forward: false)
        XCTAssertEqual(state.positionText, "3 of 4")
    }

    func testAFixedFindingIsOutlinedNoMoreAndNextGoesOnFromItsPlace() {
        let (state, log) = state()
        state.step(forward: true)
        state.step(forward: true)
        _ = log()
        var fixed = rows()
        fixed[0].items.remove(at: 1)
        // While the book is being checked the box stays outlined.
        state.update(rows: fixed, checking: true, hasReport: true)
        XCTAssertEqual(log(), [])
        state.update(rows: fixed, checking: false, hasReport: true)
        XCTAssertEqual(log(), ["clear"])
        XCTAssertEqual(state.positionText, "")
        state.step(forward: true)
        XCTAssertEqual(log(), ["go c"])
    }

    func testTheCurrentFindingStaysAcrossChecks() {
        let (state, log) = state()
        state.step(forward: true)
        var more = rows()
        more.insert(BookCheckRow(key: "error new", level: .error, title: "New", items: [Item(key: "n", spread: "s1")]), at: 0)
        _ = log()
        state.update(rows: more, checking: false, hasReport: true)
        XCTAssertEqual(state.positionText, "2 of 5")
        XCTAssertEqual(log(), [])
    }

    func testOneSheetsFindings() {
        let (state, _) = state()
        state.open(scope: "s1")
        XCTAssertEqual(state.heading, "This spread")
        XCTAssertEqual(state.visibleRows.map { $0.items.map(\.key) }, [["a"], ["e"]])
        XCTAssertEqual(state.visibleRows.last?.title, "1 original is on another Mac.")
        XCTAssertEqual(state.stops.map(\.key), ["a"])
        state.open(scope: ".cover")
        XCTAssertEqual(state.heading, "This cover")
        XCTAssertEqual(state.stops.map(\.key), ["c"])
        state.showAll()
        XCTAssertEqual(state.stops.count, 4)
    }

    func testPagesAndNamesOfPlaces() {
        let (state, _) = state()
        let all = rows().flatMap(\.items)
        XCTAssertEqual(all.map { state.pageText(of: $0) }, ["Pages 2–3", "Page 5", "Cover", nil, "Pages 2–3", "Pages 4–5"])
        XCTAssertEqual(state.name(of: all[3]), "Whole book")
        let template = Item(key: "t", path: "template/index.tsx", line: 12, column: 5)
        XCTAssertEqual(state.name(of: template), "template/index.tsx:12:5")
        XCTAssertNil(state.note(of: template))
        XCTAssertEqual(state.note(of: Item(key: "u", spread: "s1", text: "Broke", path: "template/index.tsx", line: 3)), "Broke · template/index.tsx:3")
    }

    func testAClosedRowShowsThePlacesAroundTheCurrentOne() {
        let (state, _) = state()
        let many = BookCheckRow(key: "w", level: .warning, title: "Many", items: (0..<20).map { Item(key: "\($0)", spread: "s1") } + [Item(key: "nowhere")])
        state.update(rows: [many], checking: false, hasReport: true)
        XCTAssertEqual(state.strip(of: many).shown.map(\.key), ["0", "1", "2", "3", "4", "5"])
        XCTAssertEqual(state.strip(of: many).rest, 15)
        state.visit(many.items[10])
        XCTAssertEqual(state.strip(of: many).shown.map(\.key), ["6", "7", "8", "9", "10", "11"])
    }

    func testCopyMessageTakesEveryPlace() {
        let (state, log) = state()
        state.copy(rows()[0].items)
        XCTAssertEqual(log(), ["copy A\nB"])
    }

    func testFindingsOfABookNoPageDrewAreGroupedByProblem() {
        let at = Item(key: "", path: "template/index.tsx", line: 2, column: 7)
        let rows = BookCheckRow.grouped([
            .init(level: .warning, code: "photo-box-empty", message: "2 photo boxes are empty.", places: [Item(key: "", spread: "s1"), Item(key: "", spread: "s2")]),
            .init(level: .error, code: "template-compile-error", message: "Expected \";\"", fix: "Fix the code.", places: [at]),
            .init(level: .error, code: "template-compile-error", message: "Unexpected }"),
            .init(level: .error, code: nil, message: "It failed."),
        ])
        XCTAssertEqual(rows.map(\.title), ["Template compile error", "It failed", "Photo box empty"])
        XCTAssertEqual(rows[0].items.map(\.text), ["Expected \";\"", "Unexpected }"])
        XCTAssertEqual(rows[0].items.first?.copy, "Expected \";\" (template/index.tsx:2:7)")
        XCTAssertEqual(rows[2].items.map(\.text), [nil, nil])
        XCTAssertEqual(rows[2].sentence, "2 photo boxes are empty.")
        XCTAssertEqual(Set(rows.flatMap { $0.items.map(\.key) }).count, 5)
    }

    /// An export draws the content only: what an earlier check said of the cover and of the template's types stays.
    func testAnExportKeepsWhatItSaysNothingOf() {
        let earlier = [
            BookCheckRow(key: "types", level: .error, title: "TypeScript error", items: [.init(key: "t", path: "template/index.tsx", line: 3)]),
            BookCheckRow(key: "ppi", level: .warning, title: "Photo resolution too low", items: [.init(key: "c", cover: true), .init(key: "old", spread: "a")]),
        ]
        let exported = [BookCheckRow(key: "ppi", level: .warning, title: "Photo resolution too low", items: [.init(key: "new", spread: "b")]),
                        BookCheckRow(key: "away", level: .error, title: "Original missing", items: [.init(key: "m", spread: "b")])]
        let rows = exported.keeping(earlier)
        XCTAssertEqual(rows.map(\.key), ["away", "types", "ppi"])
        XCTAssertEqual(rows.last?.items.map(\.key), ["new", "c"])
    }
}
