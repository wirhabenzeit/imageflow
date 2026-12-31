@testable import ImageFlowOpenBook
import ImageFlowPageChannel
import XCTest

/// What the Book check makes of what a page found, and of what the app found itself.
final class BookReportTests: XCTestCase {
    private func finding(_ code: String, _ severity: String, message: String, at places: [(String, Int?)] = []) -> CheckFinding {
        CheckFinding(code: code, stage: "render", severity: severity, message: message, suggestion: nil,
                     location: places.first.map { FindingPlace(path: $0.0, line: $0.1) },
                     occurrences: places.map { FindingPlace(path: $0.0, line: $0.1) })
    }

    func testFindingsFromThePageKeepWhatTheyAre() throws {
        let answer = """
            { "state": "ready", "panel": [], "diagnostics": [ { "code": "overflow", "severity": "error", "message": "The photo is larger than its box." },
              { "severity": "warning", "message": "A text was cut.", "details": { "networkPending": "tiles.openstreetmap.org" } } ] }
            """
        let found = try XCTUnwrap(JSONDecoder().decode(SwiftPages.Drawn.self, from: Data(answer.utf8)).report.issues)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].code, "overflow")
        XCTAssertEqual(found[0].needsPermission, nil)
        XCTAssertEqual(found[1].needsPermission, true, "a finding that waits for the user's permission says so")
    }

    func testAReportWithoutAPageHasItsRows() {
        let report = BookReport(CheckReport(state: "ready", issues: [
            finding("empty-box", "error", message: "A box holds nothing.", at: [("Pages 4–5", 12)]),
            finding("empty-box", "error", message: "A box holds nothing.", at: [("Pages 16–17", 40)]),
            finding("unknown-severity", "strange", message: "Whatever this is."),
        ]))
        XCTAssertEqual(report.report.state, "ready")
        XCTAssertEqual(report.rows.count, 2, "findings of the same code are one row, whatever their message")
        XCTAssertEqual(report.rows.flatMap(\.items).count, 3, "every place of a finding is an item of its row")

        // One per place is what the badge counts.
        XCTAssertEqual(finding("empty-box", "error", message: "", at: [("a", nil), ("b", nil)]).count, 2)
        XCTAssertEqual(finding("empty-box", "error", message: "").count, 1)
        XCTAssertEqual(finding("typescript-error", "error", message: "", at: [("template/index.tsx", 12)]).fileText, "template/index.tsx:12")
        XCTAssertNil(finding("overflow", "error", message: "").fileText, "only a type error has one")
    }
}
