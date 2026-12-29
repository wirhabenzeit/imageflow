import Foundation
@testable import ImageFlowAgentTools
import ImageFlowBookCore
import XCTest

/// Lines of the template by the source map of its bundle.
final class SourceMapResolverTests: XCTestCase {
    private static let digits = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    /// Numbers as a source map has them.
    private static func vlq(_ numbers: [Int]) -> String {
        numbers.map { number in
            var rest = number < 0 ? -number << 1 | 1 : number << 1, text = ""
            repeat {
                let digit = rest & 31
                rest >>= 5
                text.append(digits[rest > 0 ? digit | 32 : digit])
            } while rest > 0
            return text
        }.joined()
    }
    private static func resolver(_ sources: [String?], _ mappings: String) throws -> SourceMapResolver {
        let map: [String: Any] = ["version": 3, "sources": sources.map { $0 ?? NSNull() as Any }, "names": [String](), "mappings": mappings]
        return try XCTUnwrap(SourceMapResolver(JSONSerialization.data(withJSONObject: map)))
    }
    /// The frame of a stack at a place of the bundle, whose line and column count from 1.
    private static func frame(_ line: Int, _ column: Int) -> String { "    at Hero (imageflow://book/template/template.js:\(line):\(column))" }

    // MARK: Numbers

    func testNumbersOfOneAndOfSeveralDigits() {
        for (text, numbers) in [("A", [0]), ("C", [1]), ("D", [-1]), ("e", [15]), ("f", [-15]), ("gB", [16]), ("hB", [-16]), ("2H", [123]), ("3H", [-123]), ("qxmvrH", [123_456_789]), ("rxmvrH", [-123_456_789]),
                                ("AAAA", [0, 0, 0, 0]), ("2HwcqxB", [123, 456, 789]), ("", [])] {
            XCTAssertEqual(SourceMapResolver.numbers(in: text.utf8), numbers, text)
        }
    }
    func testNumbersReadBackAsTheyWereWritten() {
        let numbers = (0..<31).flatMap { [1 << $0, -(1 << $0), (1 << $0) - 1, 1 - (1 << $0)] }
        XCTAssertEqual(SourceMapResolver.numbers(in: Self.vlq(numbers).utf8), numbers)
    }
    func testWhatIsNoNumberEndsTheList() {
        XCTAssertEqual(SourceMapResolver.numbers(in: "Ag".utf8), [0], "a number that does not end")
        XCTAssertEqual(SourceMapResolver.numbers(in: "C!C".utf8), [1], "no digit")
        XCTAssertEqual(SourceMapResolver.numbers(in: String(repeating: "g", count: 40).utf8), [], "more digits than a number has")
    }

    // MARK: Segments

    func testSegmentsGoOnFromTheOneBeforeAndColumnsStartAgainOnEachLine() {
        let lines = SourceMapResolver.lines(of: "AAAA,IACE;;EACF,CDDD")
        XCTAssertEqual(lines, [[.init(column: 0, source: 0, originalLine: 0, originalColumn: 0), .init(column: 4, source: 0, originalLine: 1, originalColumn: 2)], [],
                               [.init(column: 2, source: 0, originalLine: 2, originalColumn: 0), .init(column: 3, source: -1, originalLine: 1, originalColumn: -1)]])
    }
    func testASegmentWithoutASourceOnlyMovesTheColumnAndOneMayHaveAName() {
        XCTAssertEqual(SourceMapResolver.lines(of: "E,EACA,,EAAAC"), [[.init(column: 4, source: 0, originalLine: 1, originalColumn: 0), .init(column: 6, source: 0, originalLine: 1, originalColumn: 0)]])
        XCTAssertEqual(SourceMapResolver.lines(of: ""), [[]])
    }

    // MARK: Maps

    func testWhatIsNoSourceMap() {
        for text in ["", "{", "[]", "null", #"{"sources":["a.ts"]}"#, #"{"mappings":"AAAA"}"#, #"{"sources":"a.ts","mappings":"AAAA"}"#, #"{"sources":[],"mappings":3}"#] {
            XCTAssertNil(SourceMapResolver(Data(text.utf8)), text)
        }
    }

    // MARK: Places

    func testTheSegmentAtOrBeforeAColumn() throws {
        let map = try Self.resolver(["index.tsx"], Self.vlq([4, 0, 9, 2]) + "," + Self.vlq([6, 0, 1, 5]) + ";;" + Self.vlq([0, 0, 0, 0]))
        // Columns of the bundle count from 0, those of a stack from 1.
        XCTAssertNil(map.place(in: Self.frame(1, 4)), "before the first")
        XCTAssertEqual(map.place(in: Self.frame(1, 5)), .init(path: "template/index.tsx", line: 10, column: 3))
        XCTAssertEqual(map.place(in: Self.frame(1, 10)), .init(path: "template/index.tsx", line: 10, column: 3))
        XCTAssertEqual(map.place(in: Self.frame(1, 11)), .init(path: "template/index.tsx", line: 11, column: 8))
        XCTAssertEqual(map.place(in: Self.frame(1, 90_000)), .init(path: "template/index.tsx", line: 11, column: 8))
        XCTAssertNil(map.place(in: Self.frame(2, 1)), "a line without segments")
        XCTAssertEqual(map.place(in: Self.frame(3, 1)), .init(path: "template/index.tsx", line: 11, column: 8))
        XCTAssertEqual(map.place(in: Self.frame(1, 5))?.location, Record(["path": .text("template/index.tsx"), "line": .number(10), "column": .number(3)]))
    }
    func testPlacesOutsideOfTheBundle() throws {
        let map = try Self.resolver(["index.tsx"], "AAAA")
        for (line, column) in [(0, 1), (2, 1), (99, 1), (1, 0)] { XCTAssertNil(map.place(in: Self.frame(line, column)), "\(line):\(column)") }
        XCTAssertNil(map.place(in: "at /template/template.js:99999999999999999999999:1"))
        for stack in [nil, "", "Error: It broke.", "at imageflow://app/render.js:1:1", "at /template/other.js:1:1", "at /template/template.js"] { XCTAssertNil(map.place(in: stack), stack ?? "nil") }
    }
    func testTheFirstFrameOfAFileOfTheTemplate() throws {
        // A module of the app, no source at all, one there is none of, and then the template's.
        let map = try Self.resolver(["../src/sdk.ts", nil, "parts/map.tsx"], [[0, 0, 0, 0], [0, 1, 0, 0], [0, 7, 0, 0], [0, -6, 3, 0]].map(Self.vlq).joined(separator: ";"))
        let stack = (["Error: It broke.", "    at imageflow://app/render.js:4:1"] + (1...4).map { Self.frame($0, 1) }).joined(separator: "\n")
        XCTAssertEqual(map.place(in: stack), .init(path: "template/parts/map.tsx", line: 4, column: 1))
    }
    func testHowASourceIsNamed() throws {
        for (source, path) in [("index.tsx", "template/index.tsx"), ("./parts/./map.tsx", "template/parts/map.tsx"), ("parts/../index.tsx", "template/index.tsx"), ("../template/index.tsx", "template/index.tsx"),
                               ("file://parts/map.tsx", "template/parts/map.tsx"), ("", nil), ("../src/sdk.ts", nil), ("../../template/index.tsx", "template/index.tsx"), ("/template/index.tsx", nil),
                               ("file:///template/index.tsx", nil), ("node:fs", nil), ("https://example.org/a.ts", nil), ("..", nil), (".", nil)] as [(String, String?)] {
            XCTAssertEqual(try Self.resolver([source], "AAAA").place(in: Self.frame(1, 1))?.path, path, source)
        }
    }

    func testAFailedLayoutSaysWhereItThrew() throws {
        let map = try Self.resolver(["index.tsx"], Self.vlq([0, 0, 11, 6]))
        let failure = Record(["spread": .text("coast"), "page": .text("left"), "message": .text("It broke."), "stack": .string(Self.frame(1, 1))])
        let placed = try XCTUnwrap(RenderFindings.layoutFailures([failure], map).first?.record), unplaced = try XCTUnwrap(RenderFindings.layoutFailures([failure], nil).first?.record)
        XCTAssertEqual(placed["code"], .text("layout-render-failed"))
        XCTAssertEqual(placed["location"], .record(Record(["spread": .text("coast"), "page": .text("left"), "path": .text("template/index.tsx"), "line": .number(12), "column": .number(7)])))
        XCTAssertEqual(placed.string("suggestion")?.hasPrefix("Fix the layout code at template/index.tsx:12 so it renders one <Spread>"), true)
        XCTAssertEqual(unplaced["location"], .record(Record(["spread": .text("coast"), "page": .text("left")])))
        XCTAssertEqual(unplaced.string("suggestion")?.hasPrefix("Fix the layout code so it renders one <Spread>"), true)
    }
}
