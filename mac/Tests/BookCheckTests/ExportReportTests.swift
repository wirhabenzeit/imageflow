import Foundation
@testable import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowPageChannel
import XCTest

/// What is said of an export, from the findings of its pages.
final class ExportReportTests: XCTestCase {
    private static let notRunning = "Lightroom Classic is not running."
    /// Findings as a page says them, each with a message.
    private static func list(_ issues: [String: Any]...) -> [PrintPlan.Finding] { list(issues) }
    private static func list(_ issues: [[String: Any]]) -> [PrintPlan.Finding] {
        try! JSONDecoder().decode([PrintPlan.Finding].self, from: JSONSerialization.data(withJSONObject: issues.map { ["message": "m"].merging($0) { $1 } }))
    }
    private static func finished(_ errors: [[String: Any]], _ warnings: [[String: Any]] = []) -> PrintedBook.Finished { .init(warnings: list(warnings), errors: list(errors)) }
    private static func missing(_ more: [String: Any]) -> [String: Any] { ["code": "source-unavailable", "problem": notRunning].merging(more) { $1 } }
    private static var overflow: [String: Any] { ["code": "text-overflow", "message": "Text overflows.", "where": "Pages 2–3"] }

    // MARK: The question before

    func testNoErrorsAreNoList() throws { XCTAssertEqual(ExportReport.exportErrors(Self.list()), "") }

    func testOriginalsAreSummedUpByTheirCause() throws {
        let errors = Self.list(Self.missing(["source": "a", "spread": "one"]), Self.overflow, Self.missing(["source": "a", "spread": "two"]), Self.missing(["source": "b", "spread": "two", "problem": "Lightroom Classic is not running"]),
                               Self.missing(["source": "c", "spread": "two", "problem": "The file is gone..."]))
        // The full stop makes no other cause.
        XCTAssertEqual(ExportReport.exportErrors(errors), """
            Lightroom Classic is not running: 2 photos on 2 spreads will print from cached previews.
            The file is gone: 1 photo on 1 spread will print from cached previews.
            Pages 2–3 · Text overflows.
            """)
    }
    func testACauseOnTheCoverAndOneWithoutWords() throws {
        XCTAssertEqual(ExportReport.exportErrors(Self.list(Self.missing(["source": "a", "cover": true]))), "Lightroom Classic is not running: 1 photo on the cover will print from cached previews.")
        XCTAssertEqual(ExportReport.exportErrors(Self.list(Self.missing(["source": "a", "cover": true]), Self.missing(["source": "a", "spread": "one"]))),
                       "Lightroom Classic is not running: 1 photo on 1 spread and the cover will print from cached previews.")
        // The message stands in for the problem.
        XCTAssertEqual(ExportReport.exportErrors(Self.list(["code": "source-unavailable", "message": "No original.", "source": "a", "spread": "one"])), "No original: 1 photo on 1 spread will print from cached previews.")
    }
    func testABoxStandsForAPhotoWithoutAName() throws {
        let errors = Self.list(["hero", "hero", "second"].map { Self.missing(["spread": "one", "box": $0]) })
        XCTAssertEqual(ExportReport.exportErrors(errors), "Lightroom Classic is not running: 2 photos on 1 spread will print from cached previews.")
    }
    func testOnlyTheFirstEightAreListed() throws {
        func other(_ count: Int) -> [[String: Any]] { (0..<count).map { ["message": "Error \($0)."] } }
        func lines(_ issues: [[String: Any]]) throws -> [String] { ExportReport.exportErrors(Self.list(issues)).components(separatedBy: "\n") }
        XCTAssertEqual(try lines(other(8)), (0..<8).map { "Error \($0)." })
        XCTAssertEqual(try lines(other(9)), (0..<8).map { "Error \($0)." } + ["…and 1 more error in Book check."])
        // Each cause takes a line of them, and all causes are listed.
        XCTAssertEqual(try lines([Self.missing(["source": "a", "spread": "one"])] + other(9)).suffix(2), ["Error 6.", "…and 2 more errors in Book check."])
        let causes = (0..<9).map { Self.missing(["source": "a", "spread": "one", "problem": "Cause \($0)"]) }
        XCTAssertEqual(try lines(causes + other(1)).count, 10)
        XCTAssertEqual(try lines(causes + other(1)).last, "…and 1 more error in Book check.")
    }
    func testWhereAnErrorIs() throws {
        let errors = Self.list(["message": "Too long.", "where": "Pages 2–3", "page": "left"], ["message": "Too wide.", "where": ""], ["message": "", "where": "Cover"])
        XCTAssertEqual(ExportReport.exportErrors(errors), "Pages 2–3 · left page · Too long.\nToo wide.\nCover")
    }
    /// The words of the export are made from the findings, so nothing of one may be lost on the way.
    func testAFindingKeepsAllThatThePageSays() throws {
        let given = Data(#"{"message":"M","code":"source-unavailable","spread":"a","where":"Page 1","cover":true,"box":"b","element":"e","source":"p","parameter":"q","page":"left","details":{"count":2,"size":"x"},"suggestion":"s","sourceKind":"photo","state":"offline","problem":"P","away":"catalog"}"#.utf8)
        func canonical(_ record: Record) throws -> [UInt8] { try CanonicalJSON.bytes(.object(record.object)) }
        XCTAssertEqual(try canonical(Issue(JSONDecoder().decode(PrintPlan.Finding.self, from: given)).fields), try canonical(XCTUnwrap(Value(JSONParser.parse(given)).record)))
    }

    // MARK: The notice after

    private func found(_ errors: [[String: Any]], _ warnings: [[String: Any]] = [], isProof: Bool = false) -> String {
        ExportReport.exportFound(Self.finished(errors, warnings), isProof: isProof)
    }
    func testCountsOfWhatWasFound() throws {
        XCTAssertEqual(found([]), "")
        XCTAssertEqual(found([], isProof: true), "")
        XCTAssertEqual(found([Self.overflow]), " 1 error in Book check.")
        XCTAssertEqual(found([Self.overflow, Self.overflow], [Self.overflow]), " 2 errors, 1 warning in Book check.")
        XCTAssertEqual(found([], [Self.overflow, Self.overflow], isProof: true), " 2 warnings in Book check; problem spreads are marked in the proof.")
    }
    func testAProofWithoutItsCoverSaysSoAndCountsNoWarning() throws {
        let omitted = ["code": "proof-cover-unavailable", "message": "The cover was left out"]
        XCTAssertEqual(found([], [omitted], isProof: true), " The cover was left out.")
        XCTAssertEqual(found([Self.overflow], [omitted, Self.overflow], isProof: true), " 1 error, 1 warning in Book check; problem spreads are marked in the proof. The cover was left out.")
    }
    func testPhotosThatPrintFromPreviewsAreCountedOnce() throws {
        func away(_ source: String, _ reason: String, _ spread: String? = "one") -> [String: Any] {
            Self.missing(["source": source, "away": reason]).merging(spread.map { ["spread": $0] } ?? [:]) { $1 }
        }
        XCTAssertEqual(found([away("a", "catalog"), away("a", "catalog", "two")]), " 1 photo prints from a preview, on a marked page.")
        XCTAssertEqual(found([away("a", "catalog"), Self.overflow], [away("b", "other-mac")]), " 1 error in Book check. 2 photos print from previews, on marked pages.")
        // Whole copies of texts, and originals that no page shows, print from no preview.
        XCTAssertEqual(found([], [away("t", "mirror"), away("c", "photos", nil)]), "")
        // A reason of a later version is said nowhere, and is no problem of the book either.
        XCTAssertEqual(found([away("a", "on-the-moon")]), "")
    }

    // MARK: The Book check it leaves

    private static let book = Data(#"""
        {"project":{"spreads":[],"texts":{"t1":"texts/tx-0123456789ab-arrival.md","t2":{"path":"texts/note.md"}},"files":{"f1":"files/fl-0123456789ab-track.gpx"}},
         "photos":{"ph1":{"path":"photos/ph-0123456789ab-coast.jpg","title":"The coast"},"photo":{"title":"Untitled"}},
         "sources":{"photo:ph1":{"name":"IMG_1.jpg","locator":{"path":"/Volumes/Photos/IMG_1.jpg"}},"photo:ph2":{"name":"IMG_2.jpg"}}}
        """#.utf8)
    private func check(_ errors: [[String: Any]], _ warnings: [[String: Any]] = []) async throws -> (diagnostics: [Record], rows: [BookCheckRow]) {
        let found = Self.finished(errors, warnings), made = try await ExportReport.exportCheck(found, book: Self.book)
        // The app's findings are those that an agent is told, which have more of each.
        let told = RenderFindings.all(found.errors.map(Issue.init), found.warnings.map(Issue.init)).compactMap(\.record)
        XCTAssertEqual(made.findings.map(\.message), told.map { $0.string("message") })
        return (told, made.rows)
    }

    func testNothingFound() async throws {
        let made = try await check([])
        XCTAssertTrue(made.diagnostics.isEmpty && made.rows.isEmpty)
    }
    func testABookIsARecord() async throws {
        do {
            _ = try await ExportReport.exportCheck(Self.finished([]), book: Data("[]".utf8))
            XCTFail("a book is a record")
        } catch { XCTAssertEqual(error.localizedDescription, "What the export found could not be read.") }
    }
    func testAFindingOfTheAppSaysWhereItIs() async throws {
        let empty: [String: Any] = ["code": "photo-box-empty", "spread": "one", "page": "left", "box": "hero", "where": "Pages 2–3"]
        let made = try await ExportReport.exportCheck(Self.finished([Self.overflow.merging(["cover": true, "details": ["networkPending": "tiles.example"], "suggestion": "Shorten it."]) { $1 }], [empty, empty]), book: Self.book)
        let place = FindingPlace(spread: "one", page: "left", box: "hero", place: "Pages 2–3")
        XCTAssertEqual(made.findings.first, CheckFinding(code: "text-overflow", stage: "render", severity: "error", message: "Text overflows.", suggestion: "Shorten it.",
                                                         location: FindingPlace(cover: true, place: "Pages 2–3"), needsPermission: true))
        XCTAssertEqual(made.findings.last?.occurrences, [place, place])
    }
    func testARowForEachProblemInOrder() async throws {
        let rows = try await check([Self.missing(["state": "offline", "spread": "one", "source": "ph1", "sourceKind": "photo"]), Self.overflow, Self.missing(["state": "missing", "spread": "one", "source": "ph2"])],
                                   [["code": "photo-box-empty", "spread": "one"], Self.overflow, ["code": "photo-box-empty", "spread": "two"], Self.missing(["away": "catalog", "source": "ph1", "spread": "one"])]).rows
        // Errors of the book, then of print alone, then warnings, then notes.
        XCTAssertEqual(rows.map(\.key), ["error text-overflow", "error source-unavailable:offline", "error source-unavailable:missing", "warning photo-box-empty", "warning text-overflow", "info catalog"])
        XCTAssertEqual(rows.map(\.level), [.error, .error, .error, .warning, .warning, .info])
        XCTAssertEqual(rows.map(\.title).prefix(4), ["Text doesn’t fit", "Original can’t be reached", "Original missing", "Empty photo box"])
        XCTAssertEqual(rows.map(\.items.count), [1, 1, 1, 2, 1, 1])
        XCTAssertEqual(rows[0].detail, "Part of the text has no room in its boxes.")
        XCTAssertEqual(rows[0].fix, "Add a spread that continues it, or shorten it.")
    }
    func testTitlesOfProblemsWithoutWordsOfTheirOwn() async throws {
        let rows = try await check([["message": "The render failed."], ["message": "The render failed."], ["message": "Something else."]],
                                   [["code": "template:missing-caption", "suggestion": "Write one.", "message": "No caption."], ["code": "odd-code", "suggestion": "Not said."],
                                    ["code": "project-input", "state": "missing", "source": "ph1"], ["code": "project-input"]]).rows
        XCTAssertEqual(rows.map(\.title), ["The render failed", "Something else", "Missing caption", "Odd code", "Original missing (not placed)", "Project input"])
        XCTAssertEqual(rows.map(\.fix), [nil, nil, "Write one.", nil, "Locate the original, or reconnect the drive it is on.", nil])
        XCTAssertEqual(rows.map(\.items.count), [2, 1, 1, 1, 1, 1])
        // A message that says no more than the title is not said twice.
        XCTAssertEqual(rows.map(\.messages).prefix(3), [[], [], ["No caption."]])
    }
    func testWhatTellsThePlacesOfAProblemApart() async throws {
        func texts(_ code: String, _ details: [[String: Any]]) async throws -> [String?] {
            try await check([], details.map { ["code": code, "details": $0] }).rows.first?.items.map(\.text) ?? []
        }
        let resolution = try await texts("photo-resolution-low", [["ppi": 170, "minimumPpi": 180], ["ppi": 95.5, "minimumPpi": 180], [:]])
        XCTAssertEqual(resolution, ["170 ppi, needs 180", "95.5 ppi, needs 180", nil])
        let below = try await texts("photo-set-below-min", [["count": 1, "min": 3]]), over = try await texts("photo-set-over-max", [["count": 9, "max": 6]])
        XCTAssertEqual(below + over, ["1 of 3 photos", "9 photos, shows 6"])
        let overflow = try await texts("text-overflow", [["overflowCharacters": 1240], ["overflowCharacters": 0]])
        XCTAssertEqual(overflow, ["1240 characters left over", nil])
        let small = try await texts("text-too-small", [["sizePt": 5.5, "minimumPt": 6]]), outside = try await texts("text-outside-safe-area", [["overshootMm": 2]])
        XCTAssertEqual(small + outside, ["5.5 pt, needs 6", "2 mm outside"])
        // The row says what all have in common; where they differ, each says its own.
        let same = try await check([], [["code": "odd", "message": "One."], ["code": "odd", "message": "One."]]).rows, other = try await check([], [["code": "odd", "message": "One."], ["code": "odd", "message": "Two."]]).rows
        XCTAssertEqual(same.first?.items.map(\.text), [nil, nil])
        XCTAssertEqual(other.first?.items.map(\.text), ["One.", "Two."])
        XCTAssertEqual(other.first?.messages, ["One.", "Two."])
    }
    func testKeysAreOfPlacesAndNotOfWhatWasMeasured() async throws {
        func keys(_ ppi: Int) async throws -> [String] {
            let low: [String: Any] = ["code": "photo-resolution-low", "spread": "one", "box": "hero", "source": "ph1", "details": ["ppi": ppi, "minimumPpi": 180]]
            return try await check([], [low, low, low.merging(["box": "second"]) { $1 }]).rows.first?.items.map(\.key) ?? []
        }
        let first = try await keys(100), second = try await keys(120)
        XCTAssertEqual(first, [#"["photo-resolution-low","one",null,null,"hero",null,"ph1"]0"#, #"["photo-resolution-low","one",null,null,"hero",null,"ph1"]1"#, #"["photo-resolution-low","one",null,null,"second",null,"ph1"]0"#])
        XCTAssertEqual(first, second)
    }
    func testSourcesGoByTheirNames() async throws {
        func item(_ more: [String: Any]) async throws -> BookCheckRow.Item {
            let rows = try await check([], [["code": "odd"].merging(more) { $1 }]).rows
            return try XCTUnwrap(rows.first?.items.first)
        }
        func source(_ id: String, _ kind: String?) async throws -> [String?] {
            let found = try await item(["source": id].merging(kind.map { ["sourceKind": $0] } ?? [:]) { $1 }).source
            return [found?.kind, found?.id, found?.name]
        }
        for (id, kind, expected) in [("ph1", nil, ["photo", "ph1", "The coast"]), ("ph2", "photo", ["photo", "ph2", "IMG_2.jpg"]), ("t1", "markdown", ["text", "t1", "arrival.md"]), ("t2", nil, ["text", "t2", "note.md"]),
                                     ("f1", "file", ["file", "f1", "track.gpx"]), ("nope", nil, [nil, nil, nil]), ("ph1", "markdown", [nil, nil, nil])] as [(String, String?, [String?])] {
            let named = try await source(id, kind)
            XCTAssertEqual(named, expected, id)
        }
        let copied = try await item(["message": "It broke.", "where": "Pages 2–3"])
        XCTAssertEqual(copied.copy, "Pages 2–3 · It broke.")
    }
    func testAMessageNamesASourceInPlaceOfItsPathAndID() {
        func named(_ message: String, _ id: String, _ path: String? = nil, _ name: String = "The coast") -> String { SourceNames.named(message, id: id, path: path, name: name) }
        XCTAssertEqual(named("photos/ph-1.jpg is gone, and ph-1 too.", "ph-1", "photos/ph-1.jpg"), "The coast is gone, and The coast too.")
        // Part of a longer name is another one.
        XCTAssertEqual(named("ph-1b, ph-1.jpg, a/ph-1 and xph-1 stay; (ph-1) does not.", "ph-1"), "ph-1b, ph-1.jpg, a/ph-1 and xph-1 stay; (The coast) does not.")
        // An ID of letters may be a word.
        XCTAssertEqual(named("The text of text a is a mess, as text of photo text.", "a"), "The text of text The coast is a mess, as text of photo text.")
        XCTAssertEqual(named("The text of photo text.", "text"), "The text of photo The coast.")
        // As it is written, and once: a name may hold the ID.
        XCTAssertEqual(named("PH-1 and ph-1", "ph-1"), "PH-1 and The coast")
        XCTAssertEqual(named("ph-1", "ph-1", nil, "ph-1 $1 \\0"), "ph-1 $1 \\0")
        XCTAssertEqual(named("a+b.md and aab.md", "x-1", "a+b.md", "Arrival"), "Arrival and aab.md")
        XCTAssertEqual(named("Nothing named.", "ph-1", ""), "Nothing named.")
        XCTAssertEqual(named("Cover photo is missing photo cover.", "cover", nil, "Harbour"), "Cover photo is missing photo Harbour.")
        XCTAssertEqual(named("files/map-route.gpx cannot be read (map).", "map", "files/map-route.gpx", "route.gpx"), "route.gpx cannot be read (map).")
        XCTAssertEqual(named("Original missing: /a/alps.jpg", "alps", "/a/alps.jpg", "alps.jpg"), "Original missing: alps.jpg")
    }
    func testFileNamesWithoutTheIDTheyAreStoredUnder() {
        for (path, name) in [("photos/ph-0123456789ab-coast.jpg", "coast.jpg"), ("tx-0123-4567-ab-a.md", "a.md"), ("a/fl-0123456789ab-", ""), ("a/ph-0123-coast.jpg", "ph-0123-coast.jpg"), ("a/xx-0123456789ab-b", "xx-0123456789ab-b"),
                             ("plain.md", "plain.md"), ("folder/", "")] { XCTAssertEqual(SourceNames.fileName(path), name, path) }
    }

    // MARK: Originals that are elsewhere

    func testOriginalsElsewhereAreANoteForEachReason() async throws {
        let found = try await check([Self.missing(["away": "other-mac", "source": "ph1", "spread": "one"]), Self.missing(["away": "other-mac", "source": "ph2", "spread": "one"]), Self.missing(["away": "other-mac", "source": "ph1", "cover": true])],
                                    [["code": "project-input", "away": "uploading", "source": "ph3"]])
        XCTAssertEqual(found.rows.map(\.title), ["2 originals are on another Mac. Needed for printing.", "1 original is still uploading from another Mac. Needed for printing."])
        XCTAssertEqual(found.rows.map(\.away), ["other-mac", "uploading"])
        XCTAssertEqual(found.rows[0].scoped, ["one": "2 originals are on another Mac. Needed for printing.", ".cover": "1 original is on another Mac. Needed for printing."])
        XCTAssertEqual(found.rows[0].items.count, 3)
        // One that no page shows has no place.
        XCTAssertEqual(found.rows[1].items.count, 0)
        XCTAssertEqual(found.diagnostics.map { $0.string("code") }, ["source-unavailable", "project-input"])
        XCTAssertEqual(found.diagnostics.map { $0.string("severity") }, ["warning", "warning"])
        XCTAssertEqual(found.diagnostics[0].string("message"), "2 originals are on another Mac. Needed for printing. Pages with 2 of these photos are drawn from previews and can only be exported as marked proofs.")
        XCTAssertEqual(found.diagnostics[0].record("details"), Record(["reason": .text("other-mac"), "originals": .number(2), "placed": .number(2)]))
        XCTAssertEqual(found.diagnostics[0].list("occurrences").count, 3)
        XCTAssertEqual(found.diagnostics[1].string("message")?.hasSuffix(" None of them is in a photo box of the checked pages."), true)
        XCTAssertNil(found.diagnostics[1]["occurrences"])
    }
    func testCopiesOfTextsAndFiles() async throws {
        func copy(_ source: String, _ kind: String, _ read: String?) -> [String: Any] {
            ["code": "source-mirrored", "away": "mirror", "source": source, "sourceKind": kind, "spread": "one", "details": read.map { ["mirrored": $0] } ?? [:]]
        }
        let one = try await check([], [copy("t1", "markdown", nil)]).rows
        XCTAssertEqual(one.first?.title, "1 text is shown and printed from its copy in this book. Its original can’t be read on this Mac now.")
        let several = try await check([], [copy("t1", "markdown", "2026-12-05T12:00:00.000Z"), copy("t1", "markdown", "2026-12-05T12:00:00.000Z"), copy("t2", "markdown", "2026-12-02T12:00:00.000Z"), copy("f1", "file", nil)])
        XCTAssertEqual(several.rows.first?.title, "2 texts and 1 file are shown and printed from their copies in this book, the oldest read on 2 December 2026. Their originals can’t be read on this Mac now.")
        XCTAssertEqual(several.diagnostics.first?.record("details"), Record(["reason": .text("mirror"), "texts": .number(2), "files": .number(1), "oldest": .text("2026-12-02T12:00:00.000Z")]))
    }
    func testTheDayACopyWasRead() throws {
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin")), honolulu = try XCTUnwrap(TimeZone(identifier: "Pacific/Honolulu"))
        XCTAssertEqual(CopyDay.text(of: "2026-12-01T23:30:00Z", in: berlin), "2 December 2026")
        XCTAssertEqual(CopyDay.text(of: "2026-12-01T09:30:00.123Z", in: honolulu), "30 November 2026")
        XCTAssertEqual(CopyDay.text(of: "2026-12-01T23:30:00+01:00", in: berlin), "1 December 2026")
        XCTAssertEqual(CopyDay.text(of: "2024-02-29", in: berlin), "29 February 2024")
        for text in ["", "garbage", "2026-02-29", "2026-13-01", "2026-12-01T25:00:00Z", "2026-12-01T10:61:00Z"] { XCTAssertNil(CopyDay.text(of: text, in: berlin), text) }
    }
    func testEmptyBoxesAreOneFindingWhereTheFirstWas() async throws {
        let empty: (String) -> [String: Any] = { ["code": "photo-box-empty", "spread": $0, "box": "hero", "where": "Pages 2–3", "source": "x"] }
        let found = try await check([], [["code": "odd", "message": "One."], empty("one"), Self.overflow, empty("two")]).diagnostics
        XCTAssertEqual(found.map { $0.string("code") }, ["odd", "photo-box-empty", "text-overflow"])
        XCTAssertEqual(found[1].string("message"), "2 photo boxes are empty, so they print nothing.")
        XCTAssertEqual(found[1].list("occurrences"), ["one", "two"].map { .record(Record(["spread": .string($0), "box": .text("hero"), "where": .text("Pages 2–3")])) })
        let single = try await check([], [empty("one")]).diagnostics
        XCTAssertNil(single[0]["occurrences"])
        XCTAssertEqual(single[0].string("message"), "m")
    }
}
