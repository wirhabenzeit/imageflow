import Foundation
@testable import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import XCTest

/// Fixtures: what a request tests, the synthetic books it fills, and what becomes of those that fail.
final class FixtureCheckTests: AgentToolsTestCase {
    private static func json(_ text: String) -> Value { Value(try! JSONParser.parse(Data(text.utf8))) }
    /// Layouts of every kind; `web` has no facing pages.
    private static let template = json(#"""
        {"formatId":"a4","formats":{"a4":"A4","square":"Square","web":"Web"},"structures":{"web":{"facingPages":false}},
         "parameters":{"tone":{"type":"enum","label":"Tone","options":["warm","cold"],"default":"warm"},"logo":{"type":"file","label":"Logo","accept":[".svg"]}},
         "spreads":{
          "hero":{"label":"Hero","span":"spread","parameters":{"title":{"type":"string","label":"Title","default":"A title","maxLength":4},"scale":{"type":"number","label":"Scale","min":1,"max":5,"default":2}},
                  "boxes":{"main":{"type":"photo","label":"Main","parameters":{"frame":{"type":"boolean","label":"Frame","default":false}}}}},
          "note":{"label":"Note","span":"page","boxes":{"body":{"type":"markdown","label":"Body"}}},
          "grid":{"label":"Grid","span":"page","sides":["right"],"boxes":{"set":{"type":"photoSet","label":"Set","min":2,"max":9},"pair":{"type":"photoSet","label":"Pair","max":2}}},
          "map":{"label":"Map","span":"spread","elements":{"track":{"label":"Track","parameters":{"file":{"type":"file","label":"File","accept":[".kml",".GPX"]},"stops":{"type":"list","label":"Stops","min":2,"item":{"name":{"type":"string","label":"Name","placeholder":"Stop"}}}}}}},
          "blank":{"label":"Blank","span":"page"}},
         "coverFormats":{"a4":{}},"coverLayouts":{"wrap":{"label":"Wrap","formats":["a4"],"boxes":{"front":{"type":"photo","label":"Front"}}},"other":{"label":"Other","formats":["square"]}}}
        """#).record!
    private func plan(_ request: String, _ template: Record = template) throws -> FixturePlan { try FixturePlan(FixtureRequest(Self.json(request).record!), of: template) }
    private func refusal(_ request: String, _ template: Record = template, _ file: StaticString = #filePath, _ line: UInt = #line) -> AgentFailure? {
        do {
            let request = FixtureRequest(Self.json(request).record!)
            _ = try request.cover.map { try FixturePlan(cover: $0, request, of: template) } ?? FixturePlan(request, of: template)
            XCTFail("not refused", file: file, line: line)
        } catch { return error as? AgentFailure }
        return nil
    }
    private static func names(_ cells: [FixtureCell]) -> [String] { cells.map { $0.layout.text + "/" + $0.fixture.rawValue } }
    /// "layout format case: reason".
    private static func skips(_ plan: FixturePlan) -> [String] {
        plan.skipped.compactMap(\.record).map { skip in (["layout", "format", "case"] as [ExactString]).compactMap { skip.string($0) }.joined(separator: " ") + ": " + (skip.string("reason") ?? "") }
    }

    // MARK: Plans

    func testEachLayoutGetsTheCasesThatSaySomethingOfIt() throws {
        let plan = try plan("{}")
        XCTAssertEqual(Self.names(plan.cells), ["hero/typical", "hero/long-text", "hero/empty", "hero/portrait-photos", "note/typical", "note/long-text", "note/empty", "grid/typical", "grid/empty", "grid/portrait-photos",
                                                "map/typical", "map/long-text", "map/empty", "map/malformed-files", "map/alternate-files", "blank/typical"])
        XCTAssertEqual(plan.formats, ["a4"])
        XCTAssertEqual(plan.cells[1].spread, "fixture-long-text-hero")
        XCTAssertEqual(plan.cells[1].label, "Hero · Long text")
        XCTAssertNil(plan.preview)
        let skips = Self.skips(plan)
        for skip in ["square: Not requested. Pass formats: \"all\" to test every format.", "grid long-text: The layout has no string parameters or Markdown boxes.", "blank empty: The layout has no boxes, string or file parameters.",
                     "note portrait-photos: The layout has no photo boxes.", "hero malformed-files: The layout has no file parameters.",
                     "hero alternate-files: The layout has no file parameters accepting a type with synthetic samples (.gpx)."] { XCTAssertTrue(skips.contains(skip), skip) }
        XCTAssertEqual(plan.cells.count + plan.skipped.count, 5 * 6 + 2)
    }
    func testNamedLayoutsAndCasesInTheirOrderAndOnce() throws {
        let plan = try plan(#"{"layouts":["note","hero","note"],"cases":["empty","typical","empty"]}"#)
        XCTAssertEqual(Self.names(plan.cells), ["note/empty", "note/typical", "hero/empty", "hero/typical"])
        XCTAssertEqual(refusal(#"{"layouts":["hero","nowhere"]}"#), AgentFailure("LAYOUT_NOT_FOUND", "The template declares no layout nowhere. Declared layouts: hero, note, grid, map, blank."))
    }
    func testFormats() throws {
        let all = try plan(#"{"formats":"all","layouts":["hero","note"],"cases":["typical"]}"#)
        XCTAssertEqual(all.formats, ["a4", "square", "web"])
        XCTAssertEqual(Self.skips(all), ["hero web: The layout does not fit this format: it is for facing pages, and the format has none."])
        let web = try plan(#"{"formats":["web","web"],"layouts":["hero","note"],"cases":["typical"]}"#)
        XCTAssertEqual(web.formats, ["web"])
        XCTAssertEqual(Self.names(web.cells), ["note/typical"])
        XCTAssertEqual(web.layouts, ["note"])
        XCTAssertTrue(Self.skips(web).contains("hero: A layout for facing pages needs a format with facing pages, and no tested format has them."))
        XCTAssertEqual(refusal(#"{"formats":["a4","a0"]}"#), AgentFailure("FORMAT_NOT_FOUND", "The template declares no format a0. Declared formats: a4, square, web."))
        // One that declares none has the one it is in.
        XCTAssertEqual(try plan(#"{"formats":"all"}"#, Self.template.without("formats", "formatId")).formats, ["default"])
    }
    func testMoreFormatsThanOneCheckTests() throws {
        let formats = (1...10).reduce(into: Record()) { $0.set(ExactString("f\($1)"), .string("F\($1)")) }
        let template = Self.template.with(["formats": .record(formats), "formatId": .text("f2")])
        let all = try plan(#"{"formats":"all","layouts":["blank"],"cases":["typical"]}"#, template)
        XCTAssertEqual(all.formats, ["f1", "f2", "f3", "f4"])
        XCTAssertEqual(Self.skips(all).count, 6)
        XCTAssertEqual(Self.skips(all).first, #"f5: "all" tests the first 4 formats per check; test the remaining formats with formats: ["f5","f6","f7","f8"], then formats: ["f9","f10"]."#)
        let one = try plan(#"{"layouts":["blank"],"cases":["typical"]}"#, template)
        XCTAssertEqual(one.formats, ["f2"])
        XCTAssertEqual(Self.skips(one).first, #"f1: Not requested. One check tests at most 4 formats; test the remaining formats with formats: ["f1","f3","f4","f5"], then formats: ["f6","f7","f8","f9"], then formats: ["f10"]."#)
    }
    func testNoMoreLayoutsAndFixturesThanACheckTakes() throws {
        let hero = Self.template.record("spreads").record("hero")
        func template(_ count: Int) -> Record { Self.template.with(["spreads": .record((1...count).reduce(into: Record()) { $0.set(ExactString("l\($1)"), .record(hero)) })]) }
        let many = try plan(#"{"cases":["typical"]}"#, template(26))
        XCTAssertEqual(many.cells.count, 24)
        XCTAssertTrue(Self.skips(many).contains("l25: Only 24 layouts are tested per check; request the remaining layouts explicitly."))
        XCTAssertEqual(many.layouts.last, "l24")
        // Four cases each say something of it.
        let full = try plan("{}", template(13))
        XCTAssertEqual(full.cells.count, 48)
        XCTAssertEqual(Self.skips(full).filter { $0.hasSuffix("Only 48 fixtures are rendered per format; request fewer layouts or cases.") }.count, 4)
    }
    func testSettingsChooseTheLayoutsThatHaveThem() throws {
        let plan = try plan(#"{"params":{"scale":3},"cases":["typical"]}"#)
        XCTAssertEqual(Self.names(plan.cells), ["hero/typical"])
        // Those of boxes and elements as well.
        XCTAssertEqual(Self.names(try self.plan(#"{"params":{"frame":true},"cases":["typical"]}"#).cells), ["hero/typical"])
        let named = try self.plan(#"{"params":{"scale":3},"layouts":["note","hero"],"cases":["typical"]}"#)
        XCTAssertEqual(Self.names(named.cells), ["hero/typical"])
        XCTAssertTrue(Self.skips(named).contains("note: It has none of the settings in params."))
        // A document setting is another look of every layout.
        XCTAssertEqual(Self.names(try self.plan(#"{"params":{"scale":3},"document":{"tone":"cold"},"layouts":["note","hero"],"cases":["typical"]}"#).cells), ["note/typical", "hero/typical"])
    }
    func testSettingsThatNoLayoutHasOrTakes() {
        for (request, code, message) in [
            (#"{"params":{"scales":3}}"#, "PARAMETER_NOT_FOUND", "No tested layout has a setting scales. Did you mean scale?"),
            (#"{"params":{"tone":"cold"}}"#, "PARAMETER_NOT_FOUND", "It is a document setting: pass it in document."),
            (#"{"params":{"title":"x"}}"#, "INVALID_PARAMETER_VALUE", "hero · title is a string: the fixture cases fill it, typical, long and empty."),
            (#"{"params":{"stops":[]}}"#, "INVALID_PARAMETER_VALUE", "map · stops is a list: the fixture cases fill it, typical, long and empty."),
            (#"{"params":{"scale":9}}"#, "INVALID_PARAMETER_VALUE", "hero · scale cannot be 9; it takes a number from 1 up to 5."),
            (#"{"params":{"frame":"yes"}}"#, "INVALID_PARAMETER_VALUE", #"hero · frame cannot be "yes"; it takes true or false."#),
            (#"{"document":{"tone":"hot"}}"#, "INVALID_PARAMETER_VALUE", #"Document · tone cannot be "hot"; it takes one of warm, cold."#),
            (#"{"document":{"logo":"f1"}}"#, "INVALID_PARAMETER_VALUE", "Document · logo is a file, which fixtures cannot set."),
            (#"{"document":{"nowhere":1}}"#, "PARAMETER_NOT_FOUND", "The template has no document setting nowhere."),
        ] {
            let failure = refusal(request)
            XCTAssertEqual(failure?.code, code, request)
            XCTAssertEqual(failure?.message.contains(message), true, failure?.message ?? request)
        }
    }
    func testAPreviewShowsTestedFixtures() throws {
        let some = try XCTUnwrap(plan(#"{"cases":["typical"],"formats":["a4","web"],"preview":{"printFormat":"web","columns":2,"cells":[{"layout":"note","case":"typical"}]}}"#).preview)
        XCTAssertEqual(some.format, "web")
        XCTAssertEqual(Self.names(some.cells), ["note/typical"])
        XCTAssertEqual(some.options, Record(["columns": .number(2)]))
        // Without any named: those that fit the format, as many as a sheet holds.
        XCTAssertEqual(try plan("{\"preview\":{}}").preview?.cells.count, 12)
        XCTAssertEqual(Self.names(try XCTUnwrap(plan(#"{"cases":["typical"],"formats":["a4","web"],"preview":{"printFormat":"web"}}"#).preview).cells), ["note/typical", "grid/typical", "blank/typical"])
        XCTAssertEqual(refusal(#"{"preview":{"printFormat":"web"}}"#)?.message, "Preview format web is not among the tested formats: a4.")
        XCTAssertEqual(refusal(#"{"cases":["typical"],"preview":{"cells":[{"layout":"hero","case":"empty"}]}}"#),
                       AgentFailure("FIXTURE_NOT_FOUND", "Fixture hero/empty is not tested by this check. Check the skipped list or request that layout and case."))
    }
    func testPlansOfACover() throws {
        let request = FixtureRequest(Self.json(#"{"cover":{"layout":"wrap","pages":48}}"#).record!), plan = try FixturePlan(cover: XCTUnwrap(request.cover), request, of: Self.template)
        XCTAssertEqual(plan.cells.map(\.spread), ["fixture-cover-typical", "fixture-cover-empty", "fixture-cover-portrait-photos"])
        XCTAssertEqual(plan.formats, ["a4"])
        XCTAssertEqual(plan.skipped.count, 3)
        XCTAssertEqual(refusal(#"{"cover":{"layout":"wrap","pages":48,"format":"web"}}"#), AgentFailure("FORMAT_NOT_FOUND", "Format web has no exterior cover."))
        for layout in ["other", "nowhere"] { XCTAssertEqual(refusal(#"{"cover":{"layout":"\#(layout)","pages":48}}"#), AgentFailure("LAYOUT_NOT_FOUND", "Cover layout \(layout) is unavailable for a4.")) }
    }

    // MARK: Synthetic books

    private func book(_ request: String, format: ExactString = "a4") throws -> FixtureBook {
        let calls = try AgentCalls(), saved = try BookSchema.load(project: [UInt8](calls.project), photos: [UInt8](calls.photos)), request = FixtureRequest(Self.json(request).record!)
        return try FixtureBook(of: (Record(saved.project), Record(saved.photos)), Self.template, format, FixturePlan(request, of: Self.template).cells, request.values)
    }
    private func spread(_ book: FixtureBook, _ id: ExactString) throws -> Record { try XCTUnwrap(book.project.list("spreads").compactMap(\.record).first { $0["id"] == .text(id) }) }

    func testPhotosAndTextsOfACase() throws {
        let book = try book(#"{"layouts":["hero","note"],"params":{"scale":3},"document":{"tone":"cold"}}"#), typical = try spread(book, "fixture-typical-hero")
        XCTAssertEqual(typical.record("params"), Record(["title": .text("A ti"), "scale": .number(3)]))
        XCTAssertEqual(typical.record("boxes").record("main").string("photo"), "fixture-photo-landscape")
        XCTAssertEqual(try spread(book, "fixture-portrait-photos-hero").record("boxes").record("main").string("photo"), "fixture-photo-portrait")
        XCTAssertEqual(try spread(book, "fixture-long-text-hero").record("params").string("title"), "An u")
        let empty = try spread(book, "fixture-empty-hero")
        XCTAssertEqual(empty.record("params").string("title"), "")
        XCTAssertNil(empty.record("boxes").record("main")["photo"])
        XCTAssertEqual(book.project.record("params").string("tone"), "cold")
        XCTAssertEqual(book.marking.string("banner"), "SYNTHETIC FIXTURES · A4 · tone cold, scale 3 · not the saved book")
        XCTAssertEqual(book.marking.record("labels").string("fixture-typical-hero"), "Hero · Typical")
        XCTAssertNotNil(book.photos["fixture-photo-landscape"])
        XCTAssertNotNil(book.photos["aurora"], "the book's own stay")
    }
    func testAPageLayoutIsDrawnOnEachSideItAllows() throws {
        let both = try book(#"{"layouts":["note","grid"],"cases":["typical"]}"#), pages = try spread(both, "fixture-typical-note").record("pages")
        XCTAssertEqual(pages.keys, ["left", "right"])
        // Each with its own text, so that none flows on.
        XCTAssertEqual((["left", "right"] as [ExactString]).map { pages.record($0).record("boxes").record("body").string("text") }, ["fixture-text-typical-note-left", "fixture-text-typical-note-right"])
        XCTAssertEqual(both.documents.keys.sorted(), ["synthetic/typical-left.md", "synthetic/typical-right.md"])
        XCTAssertEqual(try spread(both, "fixture-typical-grid").record("pages").keys, ["right"])
        // Without facing pages it is the page.
        let web = try spread(book(#"{"layouts":["note"],"cases":["typical"],"formats":["web"]}"#, format: "web"), "fixture-typical-note")
        XCTAssertNil(web["pages"])
        XCTAssertEqual(web.record("boxes").record("body").string("text"), "fixture-text-typical-note")
    }
    func testPhotoSetsHoldAsManyAsTheyTake() throws {
        let book = try book(#"{"layouts":["grid"],"cases":["typical","empty"]}"#), filled = try spread(book, "fixture-typical-grid").record("pages").record("right")
        XCTAssertEqual(filled.record("sets").list("set").count, 3)
        XCTAssertEqual(filled.record("sets").list("pair"), [.text("pair-fixture1"), .text("pair-fixture2")])
        XCTAssertEqual(filled.record("boxes").record("pair-fixture2").string("photo"), "fixture-photo-landscape")
        XCTAssertTrue(try spread(book, "fixture-empty-grid").record("pages").record("right").record("sets").isEmpty)
    }
    func testFilesAndLists() throws {
        let book = try book(#"{"layouts":["map"]}"#)
        func track(_ fixture: String) throws -> Record { try spread(book, ExactString("fixture-\(fixture)-map")).record("elements").record("track").record("params") }
        XCTAssertEqual(try track("typical").string("file"), "fixture-file-typical-gpx")
        XCTAssertEqual(try track("alternate-files").string("file"), "fixture-file-alternate-gpx")
        // A broken one of the first type it takes, which needs no sample.
        XCTAssertEqual(try track("malformed-files").string("file"), "fixture-file-kml")
        XCTAssertNil(try track("empty")["file"])
        XCTAssertEqual(try track("typical").list("stops").compactMap(\.record).map { $0.string("name") }, ["Stop", "Stop"])
        XCTAssertEqual(try track("empty").list("stops").compactMap(\.record).map { $0.string("name") }, ["", ""])
        XCTAssertEqual(book.documents.keys.sorted(), ["synthetic/malformed.kml", "synthetic/synthetic-alternate.gpx", "synthetic/synthetic.gpx"])
        let typical = try XMLDocument(data: XCTUnwrap(book.documents["synthetic/synthetic.gpx"])), alternate = try XMLDocument(data: XCTUnwrap(book.documents["synthetic/synthetic-alternate.gpx"]))
        func count(_ document: XMLDocument, _ name: String) throws -> Int { try document.nodes(forXPath: "//*[local-name()='\(name)']").count }
        XCTAssertEqual(try ["trkseg", "trkpt", "ele", "time"].map { try count(typical, $0) }, [1, 181, 181, 181])
        XCTAssertEqual(try ["trkseg", "trkpt", "ele", "time"].map { try count(alternate, $0) }, [3, 156, 0, 0])
        XCTAssertThrowsError(try XMLDocument(data: XCTUnwrap(book.documents["synthetic/malformed.kml"])))
    }
    func testLongTexts() {
        // 240 characters, of which the last is a space.
        XCTAssertEqual(FixtureText.line(nil, isMultiline: false).count, 239)
        XCTAssertLessThanOrEqual(FixtureText.line(5000, isMultiline: false).count, 400)
        XCTAssertEqual(FixtureText.line(0, isMultiline: false), "")
        XCTAssertEqual(FixtureText.line(3, isMultiline: false), "An", "no space at the end")
        XCTAssertFalse(FixtureText.line(400, isMultiline: false).contains("\n"))
        XCTAssertTrue(FixtureText.line(400, isMultiline: true).contains("\n\n"))
        XCTAssertGreaterThan(FixtureText.long.count, 5 * FixtureText.typical.count)
    }

    // MARK: Findings

    func testAFindingInSeveralFormatsIsOne() {
        func finding(_ format: String, _ message: String, _ ppi: Double = 1) -> Value {
            Self.json(#"{"code":"x","message":"\#(message)","details":{"ppi":\#(ppi)},"fixture":{"layout":"hero","case":"typical","format":"\#(format)"}}"#)
        }
        func formats(_ found: [Value]) -> [[Value]?] { found.map { $0.record?.record("fixture")["formats"]?.list } }
        // What was measured differs from format to format.
        let one = FixtureFindings.joiningFormats([finding("a4", "It is 1.5 mm off.", 1), finding("web", "It is 27 mm off.", 2), finding("square", "It is 3 mm off.", 1)])
        XCTAssertEqual(formats(one), [[.text("a4"), .text("web"), .text("square")]])
        XCTAssertEqual(one.first?.record?.string("message"), "It is 1.5 mm off.")
        XCTAssertEqual(FixtureFindings.joiningFormats([finding("a4", "One."), finding("a4", "Two.")]).count, 2)
        // Alike in one format they are two, unless they are the same.
        XCTAssertEqual(formats(FixtureFindings.joiningFormats([finding("a4", "1 mm"), finding("a4", "2 mm"), finding("web", "3 mm"), finding("web", "4 mm")])), [[.text("a4"), .text("web")], [.text("a4"), .text("web")]])
        XCTAssertEqual(formats(FixtureFindings.joiningFormats([finding("a4", "1 mm"), finding("a4", "1 mm")])), [nil])
    }
    func testFindingsOfTheArrangementAreNotOfTheLayout() throws {
        let cells = try plan(#"{"layouts":["hero"],"cases":["typical"]}"#).cells
        func finding(_ code: String, _ spread: String = "fixture-typical-hero") -> Value {
            Self.json(#"{"code":"\#(code)","severity":"error","message":"m","details":{"path":"synthetic/typical.md","overflowCharacters":3},"location":{"spread":"\#(spread)","where":"Pages 2–3","box":"main"}}"#)
        }
        let own = FixtureFindings.own([finding("page-sequence"), finding("photo-resolution-low"), finding("text-overflow"), finding("odd", "elsewhere"), finding("odd")], cells, "a4").compactMap(\.record)
        XCTAssertEqual(own.map { $0.string("code") }, ["text-overflow", "odd"])
        XCTAssertEqual(own[0].record("location"), Record(["box": .text("main"), "where": .text("Fixture · Hero · Typical")]))
        XCTAssertEqual(own[0].record("details"), Record(["overflowCharacters": .number(3)]), "a synthetic path says nothing")
        XCTAssertEqual(own[1]["fixture"], Self.json(#"{"layout":"hero","case":"typical","format":"a4"}"#))
        let report = FixtureFindings.report(cells[0], "a4", own.map(Value.record))
        XCTAssertEqual([report["state"], report["errors"], report["warnings"]], [.text("errors"), .number(2), .number(0)])
        XCTAssertEqual(FixtureFindings.report(cells[0], "web", own.map(Value.record)).string("state"), "passed", "those of another format")
    }

    // MARK: Checks

    /// Spreads of the synthetic books that were drawn, one list for each drawing.
    private static func drawings(_ page: TestPage) -> [[String]] {
        page.drawn.filter { $0.fixture != nil }.map { drawn in (drawn.project.array("spreads")?.items ?? []).compactMap { $0.object?.string("id").map { String($0.dropFirst("fixture-typical-".count)) } } }
    }
    /// What a check of `request` answers when `fail` gives the status of a book of these spreads; nil draws it.
    private func check(_ request: String, budget: Duration = .seconds(60), layouts: Int? = nil, _ fail: @escaping @Sendable ([String]) -> String? = { _ in nil }) async throws -> (fixtures: Record, reply: Record, page: TestPage) {
        var template = Self.template
        if let layouts { template.set("spreads", .record((1...layouts).reduce(into: Record()) { $0.set(ExactString("l\($1)"), Self.template.record("spreads")["hero"]!) })) }
        let written = String(decoding: Value.record(template).data, as: UTF8.self)
        let page = TestPage { drawn in
            let spreads = (drawn.project.array("spreads")?.items ?? []).compactMap { $0.object?.string("id") }
            if drawn.fixture != nil, let failure = fail(spreads) { return CheckDrawing(status: Data(failure.utf8)) }
            let preview = drawn.page.request.map { _ in Data(#"{"state":"ready","metadata":{"width":10,"height":10}}"#.utf8) }
            return CheckDrawing(status: Data(#"{"state":"ready","template":\#(written),"units":[],"errors":[],"warnings":[],"flow":{},"anchors":[]}"#.utf8), preview: preview, image: preview == nil ? nil : Data("picture".utf8))
        }
        let open = try await open()
        open.window.page = page
        let reply = try await BookCheck(window: open.window, book: open.book, fixtureBudget: budget).run(.init(fixtures: Self.json(request).record!)).reply
        return (reply.record("fixtures"), reply, page)
    }
    private static func states(_ fixtures: Record) -> [String?] { fixtures.list("cells").map { $0.record?.string("state") } }
    private static func coverage(_ fixtures: Record) -> [Double?] { (["planned", "rendered", "failed", "notIsolated"] as [ExactString]).map { fixtures.record("coverage")[$0]?.number } }
    private static let broken = #"{"state":"error","message":"It broke."}"#

    func testAFormatIsOneDrawing() async throws {
        let made = try await check(#"{"layouts":["hero","note"],"cases":["typical"],"formats":["a4","web"]}"#)
        XCTAssertEqual(Self.drawings(made.page), [["hero", "note"], ["note"]])
        XCTAssertEqual(Self.states(made.fixtures), ["passed", "passed", "passed"])
        XCTAssertEqual(Self.coverage(made.fixtures), [3, 3, 0, 0])
        XCTAssertEqual(made.reply.record("checks").string("fixtures"), "completed")
    }
    func testALayoutThatFailsIsLeftOutAndTheOthersAreDrawn() async throws {
        let made = try await check(#"{"layouts":["hero","note","map"],"cases":["typical"]}"#) { spreads in
            spreads.contains("fixture-typical-note") ? #"{"state":"error","message":"m","layoutFailures":[{"spread":"fixture-typical-note","message":"No text."}]}"# : nil
        }
        XCTAssertEqual(Self.drawings(made.page), [["hero", "note", "map"], ["hero", "map"]])
        XCTAssertEqual(Self.states(made.fixtures), ["passed", "failed", "passed"])
        XCTAssertEqual(made.fixtures.list("cells")[1].record?.string("message"), "No text.")
        XCTAssertEqual(made.fixtures.list("diagnostics").map { $0.record?.string("code") }, ["layout-render-failed"])
        XCTAssertEqual(Self.coverage(made.fixtures), [3, 2, 1, 0])
    }
    func testABookThatFailsWithoutNamingALayoutIsHalved() async throws {
        let made = try await check(#"{"cases":["typical"]}"#) { $0.contains("fixture-typical-grid") ? Self.broken : nil }
        XCTAssertEqual(Self.drawings(made.page), [["hero", "note", "grid", "map", "blank"], ["hero", "note", "grid"], ["hero", "note"], ["grid"], ["map", "blank"]])
        XCTAssertEqual(Self.states(made.fixtures), ["passed", "passed", "failed", "passed", "passed"])
        XCTAssertEqual(made.fixtures.list("cells")[2].record?.list("codes"), [.text("fixture-render-failed")])
        XCTAssertEqual(made.fixtures.list("diagnostics").first?.record?.string("message"), "It broke.")
    }
    func testOnlySoManyPartsAreDrawnOnTheirOwn() async throws {
        let made = try await check(#"{"cases":["typical"]}"#, layouts: 24) { _ in Self.broken }
        // The whole book, and twelve parts of it.
        XCTAssertEqual(Self.drawings(made.page).count, 13)
        let coverage = Self.coverage(made.fixtures).map { $0 ?? -1 }
        XCTAssertEqual(coverage[0], 24)
        XCTAssertEqual(coverage[1], 0)
        XCTAssertGreaterThan(coverage[3], 0)
        XCTAssertEqual(coverage[2] + coverage[3], 24)
        XCTAssertEqual(made.reply.record("checks").string("fixtures"), "failed")
        let left = made.fixtures.list("cells").compactMap(\.record).first { $0.string("state") == "not-isolated" }
        XCTAssertEqual(left?.string("message"), "A fixture book containing this fixture failed and the isolation budget ran out: It broke.")
    }
    func testWithoutTimeNothingIsDrawnAndThatIsSaid() async throws {
        let made = try await check(#"{"layouts":["hero"],"cases":["typical"],"formats":["a4","square"]}"#, budget: .zero)
        XCTAssertEqual(Self.drawings(made.page), [])
        XCTAssertEqual(made.fixtures.record("coverage").list("skipped").compactMap(\.record).suffix(2).map { [$0.string("format"), $0.string("reason")] },
                       ["a4", "square"].map { [$0, "The fixture time budget ran out before this format; check it separately."] })
        XCTAssertEqual(made.reply.record("checks").string("fixtures"), "not-run")
    }
    func testWithoutTimeACoverIsNotDrawnEither() async throws {
        let cover = try await check(#"{"cover":{"layout":"wrap","pages":48},"cases":["typical","empty"]}"#, budget: .zero)
        XCTAssertEqual(cover.page.drawn.filter { $0.fixture != nil }.count, 0)
        XCTAssertEqual(Self.states(cover.fixtures), ["not-isolated", "not-isolated"])
        XCTAssertEqual(cover.fixtures.list("cells").first?.record?.string("message"), "The fixture time budget ran out.")
        XCTAssertEqual(cover.reply.record("checks").string("fixtures"), "failed")
    }
    func testACoverIsDrawnForEachCase() async throws {
        let made = try await check(#"{"cover":{"layout":"wrap","pages":48},"cases":["typical","long-text","empty"]}"#), covers = made.page.drawn.filter { $0.fixture != nil }
        XCTAssertEqual(covers.map(\.page.view), ["cover-check", "cover-check"])
        XCTAssertEqual(covers.map { $0.project.object("cover")?.string("definition") }, ["wrap", "wrap"])
        XCTAssertEqual(made.fixtures.record("cover"), Record(["interiorPages": .number(48)]))
        XCTAssertEqual(Self.coverage(made.fixtures), [2, 2, 0, 0])
    }
    func testAContactSheetLeavesOutWhatFails() async throws {
        let made = try await check(#"{"layouts":["hero","note"],"cases":["typical"],"preview":{"columns":2,"maxEdge":800}}"#) { spreads in
            spreads.contains("fixture-typical-note") ? Self.broken : nil
        }
        let sheets = made.page.drawn.filter { $0.page.view == "artwork" }
        XCTAssertEqual(sheets.last.flatMap(\.page.request).map { Self.json($0).record?.record("target") }, Record(["spreads": .list([.text("fixture-typical-hero")]), "columns": .number(2)]))
        XCTAssertEqual(made.reply.record("image")["fixture"], .bool(true))
    }
}
