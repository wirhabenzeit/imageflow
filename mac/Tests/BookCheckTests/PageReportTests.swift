import Foundation
@testable import ImageFlowBookCheck
import ImageFlowBookCore
import XCTest

/// The Book check of the app, from what its pages say as they say it.
final class PageReportTests: XCTestCase {
    private struct Lost: LocalizedError { let errorDescription: String? = "The page of the cover ended." }

    /// Only what a check reads of a book.
    private static var book: [String: Any] { [
        "project": ["spreads": [["id": "s1", "boxes": ["hero": ["photo": "p1"], "side": ["photo": "p2"]]]],
                    "texts": ["story": "texts/story.md", "note": ["path": "texts/tx-0123456789ab-note.md", "dialect": "obsidian"], "titled": "texts/titled.md", "plain": "texts/plain.md"],
                    "files": ["track": "files/track.gpx"]],
        "texts": ["story": "# The way north\n\nIt rained.", "note": "%% draft %%\n# A [[place|harbour]]\n", "titled": "---\ntitle: The title\n---\nIt rained.", "plain": "It rained.\n\n# Later"],
        "photos": ["p1": ["title": "Harbour"]], "sources": ["photo:p2": ["kind": "photo", "id": "p2", "name": "IMG_2.jpg"]],
    ] }
    private static let typeError = CheckFinding(code: "typescript-error", stage: "template", severity: "error", message: "Type 'number' is not assignable to type 'string'.",
                                                location: FindingPlace(path: "template/index.tsx", line: 4, column: 2))
    private static func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
    private static func ready(_ errors: [[String: Any]] = [], _ warnings: [[String: Any]] = []) throws -> String { try json(["state": "ready", "errors": errors, "warnings": warnings]) }

    /// As the app reads the answer of a page.
    private static func said(_ text: String) throws -> Value { try Value(parsing: [UInt8](text.utf8), replacingHalfCharacters: true) }

    private func make(_ status: String, cover: Result<String, any Error>? = nil, types: [CheckFinding] = [], book: [String: Any] = book, map: String? = nil) async throws -> (report: CheckReport, rows: [BookCheckRow]) {
        try await PageReport.make(Self.said(status), cover: cover.map { cover in Result { try Self.said(cover.get()) } }, types: types, book: Data(Self.json(book).utf8), sourceMap: map.map { Data($0.utf8) })
    }

    func testFindingsKeepWhatTheyAre() async throws {
        let found = try await make(Self.ready([["code": "overflow", "message": "The photo is larger than its box.", "spread": "s1", "box": "hero", "where": "Pages 2–3"]],
                                              [["message": "A map is missing.", "details": ["networkPending": "tiles.example.org"]]]))
        XCTAssertEqual(found.report.state, "ready")
        XCTAssertEqual(found.report.issues, [
            CheckFinding(code: "overflow", stage: "render", severity: "error", message: "The photo is larger than its box.", location: FindingPlace(spread: "s1", box: "hero", place: "Pages 2–3")),
            CheckFinding(code: "layout-warning", stage: "render", severity: "warning", message: "A map is missing.", needsPermission: true)])
        XCTAssertEqual(found.rows.map(\.title), ["Overflow", "A map is missing"])
    }

    /// A text goes by its first heading, as the asset strip names it, and by its file only when it has none.
    func testSourcesGoByTheNamesTheAppShows() async throws {
        let rows = try await make(Self.ready([], ["story", "note", "titled", "plain", "track", "p1", "p2"].map { ["code": "template:note", "message": "Look at source \($0).", "source": $0, "spread": "s1"] })).rows
        let names = ["The way north", "A harbour", "The title", "plain.md", "track.gpx", "Harbour", "IMG_2.jpg"]
        XCTAssertEqual(rows.map(\.title), ["Note"])
        XCTAssertEqual(rows[0].items.map(\.source?.name), names)
        XCTAssertEqual(rows[0].messages, names.map { "Look at source \($0)." })
        XCTAssertEqual(rows[0].items[0].copy, "Look at source story.", "the copied message is the finding’s own")
    }

    func testTypeErrorsComeFirstWithTheirLine() async throws {
        let found = try await make(Self.ready([], [["code": "photo-resolution-low", "message": "p1 is 170 ppi.", "spread": "s1", "source": "p1"]]), types: [Self.typeError])
        XCTAssertEqual(found.report.issues?.map(\.code), ["typescript-error", "photo-resolution-low"])
        XCTAssertEqual(found.rows.map(\.title), ["TypeScript error", "Low resolution"])
        XCTAssertEqual(found.rows[0].items.map(\.file), ["template/index.tsx:4:2"])
        XCTAssertEqual(found.rows[0].items.map(\.copy), [Self.typeError.message + " (template/index.tsx:4)"])
    }

    func testPreviewsThatStillLoadAreOneWarning() async throws {
        var book = Self.book
        book["sources"] = ["photo:p1": ["kind": "photo", "id": "p1", "pending": true], "photo:p2": ["kind": "photo", "id": "p2", "pending": true], "photo:p9": ["kind": "photo", "id": "p9", "pending": true]]
        let found = try await make(Self.ready(), book: book)
        XCTAssertEqual(found.report.issues?.map(\.code), ["photo-preview-loading"])
        XCTAssertEqual(found.rows.map(\.level), [.warning])
        XCTAssertEqual(found.rows.map(\.messages), [["The previews of 2 placed photos are still loading. They are drawn as empty frames of their size."]])
    }

    // MARK: The cover

    func testWhatIsFoundOnTheCoverIsAdded() async throws {
        let unplaced: (String) -> [String: Any] = { ["code": "project-input", "message": "Missing.", "source": $0, "sourceKind": "photo", "state": "missing"] }
        let cover = try Self.ready([["code": "photo-missing", "message": "Gone.", "cover": true, "source": "p1", "sourceKind": "photo"]], [["code": "text-overlap", "message": "Overlap.", "cover": true]])
        let found = try await make(Self.ready([], [unplaced("p1"), unplaced("p2")]), cover: .success(cover))
        // What the cover says of a photo is not said again of the asset.
        XCTAssertEqual(found.report.issues?.map(\.code), ["photo-missing", "project-input", "text-overlap"])
        XCTAssertEqual(found.rows.flatMap(\.items).map(\.target), [".cover", nil, ".cover"])
    }
    func testACoverThatCouldNotBeDrawnIsAnErrorOnIt() async throws {
        for (cover, message) in [(.success(try Self.json(["state": "error", "message": "No."])), "No."), (.failure(Lost()), "The page of the cover ended.")] as [(Result<String, any Error>, String)] {
            let found = try await make(Self.ready([], [["code": "text-overlap", "message": "Overlap."]]), cover: cover)
            XCTAssertEqual(found.report.state, "ready", "the spreads are drawn")
            XCTAssertEqual(found.report.issues?.first, CheckFinding(code: "render-failed", stage: "render", severity: "error", message: message, location: FindingPlace(cover: true, place: "Cover")))
            XCTAssertEqual(found.rows.first?.items.map(\.copy), ["Cover · " + message])
            XCTAssertEqual(found.report.issues?.count, 2)
        }
    }

    // MARK: A book that could not be drawn

    /// The first character of the bundle comes from line 12, column 7 of template/index.tsx.
    private static let map = #"{"version":3,"sources":["index.tsx"],"names":[],"mappings":"AAWM"}"#
    private static let inTemplate = "Error: No.\n    at Hero (imageflow://book/template/template.js:1:1)"

    func testLayoutsThatFailedNameTheirSheetAndLine() async throws {
        let failed: [String: Any] = ["state": "error", "message": "2 layouts failed.", "layoutFailures": [["spread": "s1", "page": "left", "message": "No.", "stack": Self.inTemplate], ["spread": "s2", "message": "Nor this."]]]
        let found = try await make(Self.json(failed), cover: .success(try Self.ready()), types: [Self.typeError], map: Self.map)
        XCTAssertEqual(found.report.state, "error")
        XCTAssertEqual(found.report.issues?.map(\.code), ["typescript-error", "layout-render-failed", "layout-render-failed"])
        XCTAssertEqual(found.report.issues?[1].location, FindingPlace(spread: "s1", page: "left", path: "template/index.tsx", line: 12, column: 7))
        XCTAssertEqual(found.rows.map(\.title), ["TypeScript error", "Layout failed"])
        XCTAssertEqual(found.rows[1].items.map(\.target), ["s1", "s2"])
        XCTAssertEqual(found.rows[1].items.map(\.file), ["template/index.tsx:12:7", nil])
        XCTAssertEqual(found.rows[1].items.map(\.copy), ["left page · No. (template/index.tsx:12)", "Nor this."])
    }
    func testWrongDeclarationsSayWhere() async throws {
        let found = try await make(Self.json(["state": "error", "message": "x", "declarationIssues": [["path": "id", "message": "Another ID."], ["path": "spreads.a", "message": "No component."], ["path": "", "message": "No template."]]]))
        XCTAssertEqual(found.report.issues?.map(\.code), ["template-id-mismatch", "template-declaration-invalid", "template-declaration-invalid"])
        XCTAssertEqual(found.report.issues?.map(\.message), ["id: Another ID.", "spreads.a: No component.", "No template."])
        XCTAssertEqual(found.rows.map(\.items.count), [1, 2])
        XCTAssertNil(found.rows[0].items[0].file, "a declaration has no line")
    }
    func testAnyOtherFailureSaysWhoseItIs() async throws {
        func row(_ stack: String) async throws -> BookCheckRow.Item? { try await make(Self.json(["state": "error", "message": "No.", "stack": stack]), map: Self.map).rows.first?.items.first }
        let own = try await row("TypeError: No.\n    at Xe (https://render/assets/render-uJ.js:12:345)\n    at https://render/assets/render-uJ.js:1:2"), template = try await row(Self.inTemplate)
        XCTAssertEqual(own?.copy, "No. (in ImageFlow itself, at render-uJ.js:12:345)")
        XCTAssertEqual(template?.copy, "No. (template/index.tsx:12)")
    }

    func testAnAnswerThatIsNoStatus() async throws {
        for answer in ["", "[]", "null"] {
            do {
                _ = try await make(answer)
                XCTFail(answer)
            } catch {}
        }
    }
}
