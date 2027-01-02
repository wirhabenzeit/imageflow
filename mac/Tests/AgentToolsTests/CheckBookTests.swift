import Foundation
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookPages
import ImageFlowConcurrency
import ImageFlowTemplateBundles
import ImageFlowPageChannel
import XCTest

/// `check_book` and what the other tools say of the drawn book, with pages that a test answers for.
final class CheckBookTests: AgentToolsTestCase {
    /// The book of the contract's calls, on pages of `page`.
    private func open(_ page: TestPage) async throws -> Open {
        let open = try await open(reference: Self.reference)
        open.window.page = page
        return open
    }
    private static let empty = #"{"message":"Photo box is empty.","code":"photo-box-empty","spread":"coast","box":"hero","where":"Pages 4–5"}"#
    /// Pages of a book that is fine but for `warnings`.
    private static func page(warnings: @escaping @Sendable () -> String = { empty }) -> TestPage {
        TestPage { drawn in
            guard let calls = try? AgentCalls("calls") else { throw CheckDrawingFailure("No fixture") }
            let spreads = drawn.project["spreads"]?.list?.compactMap { $0.record?.string("id") } ?? []
            let units = spreads.enumerated().map { #"{"side":"spread","spread":"\#($1)","where":"Pages \#($0 * 2)–\#($0 * 2 + 1)"}"# }.joined(separator: ",")
            let inspection = drawn.page.inspect.map { _ in
                #""inspection":{"coordinateSpace":"sheet-bleed-mm","spread":"coast","total":1,"nextOffset":null,"items":[{"kind":"photo","id":"hero","spread":"coast","source":"aurora","boundsMm":{"x":0,"y":0,"width":200,"height":100},"editPaths":["boxes.hero"]}]},"#
            } ?? ""
            let status = #"{"state":"ready","template":\#(calls.template),"pages":\#(spreads.count * 2),"units":[\#(units)],"errors":[],"warnings":[\#(warnings())],\#(inspection)"flow":{},"anchors":[]}"#
            let preview = drawn.page.request.map { _ in #"{"state":"ready","metadata":{"width":1000,"height":500,"spread":"coast","side":"spread","page":{"left":4,"right":5},"widthMm":580,"heightMm":290,"bounds":"trim"}}"# }
            return CheckDrawing(status: try! Value(parsing: status), preview: preview.map { try! Value(parsing: $0) }, image: preview == nil ? nil : Data("picture".utf8))
        }
    }
    private func check(_ book: Open, _ arguments: String = "{}") async throws -> Result<CheckBookResult, Error> {
        var all = try XCTUnwrap(Value(parsing: Data(arguments.utf8)).record)
        all.set("project", .string(book.handle))
        // As it arrives: the contract looks at it first.
        guard case .checkBook(let asked) = try AgentContract().call("check_book", .record(all)) else { return .failure(CocoaError(.featureUnsupported)) }
        return try await book.call { try await $0.check(asked, by: Self.caller) }
    }

    func testACheckSaysWhatThePagesFoundAndEachFindingOnce() async throws {
        let page = Self.page(), book = try await open(page)
        let first = try await check(book).get()
        XCTAssertEqual(first.state, .ready)
        XCTAssertEqual([first.checks.bundle.rawValue, first.checks.declarations.rawValue, first.checks.layout.rawValue], ["passed", "passed", "completed"])
        XCTAssertEqual(first.checks.typescript.rawValue, "not-run")
        XCTAssertEqual(first.diagnostics.map(\.code), ["photo-box-empty"])
        XCTAssertEqual(first.diagnostics[0].location?.spread, "coast")
        let revision = await book.revision
        XCTAssertEqual(first.revision, revision)
        XCTAssertEqual(page.drawn.map(\.page.view), ["check"])
        // The agent has been told.
        let second = try await check(book).get()
        XCTAssertEqual(second.diagnostics, [])
        XCTAssertEqual(second.more["diagnosticsUnchanged"]?.record?["warnings"], .number(1))
        let listed = try await check(book, #"{"include":["occurrences"]}"#).get()
        XCTAssertEqual(listed.diagnostics.count, 1)
    }

    // MARK: Giving up

    private func checks(_ book: Open, wait count: Int) async throws {
        for _ in 0..<1000 where await book.agent.checks.count() != count { try await Task.sleep(for: .milliseconds(10)) }
        let waiting = await book.agent.checks.count()
        XCTAssertEqual(waiting, count)
    }

    private func asked(_ book: Open, _ work: @escaping @Sendable (AgentBook) async throws -> Void) -> Task<Void, Error> { Task { [agent = book.agent] in try await work(agent) } }

    func testACheckThatIsGivenUpInTheLineLeavesAtOnceAndTheOthersKeepTheirPlaces() async throws {
        let page = Self.page(), book = try await open(page), begun = FirstAnswer<Void>(), goOn = FirstAnswer<Void>()
        page.meanwhile = {
            begun.end(.success(()))
            try? await goOn.answer()
        }
        let check = CheckBookArguments(project: book.handle), first = asked(book) { _ = try await $0.check(check, by: Self.caller) }
        _ = try await soon("the first check") { try? await begun.answer() }
        // All that draws a book waits in this line.
        let second = asked(book) { _ = try await $0.check(check, by: Self.caller) }
        try await checks(book, wait: 1)
        let third = asked(book) { _ = try await $0.elements(InspectBookArguments(project: book.handle, view: .elements, offset: 0)) }
        try await checks(book, wait: 2)
        let last = asked(book) { _ = try await $0.check(check, by: Self.caller) }
        try await checks(book, wait: 3)
        for call in [second, third] {
            call.cancel()
            let result = try await soon("a call that was given up") { await call.result }
            XCTAssertTrue(result.isCancelled, "\(result)")
        }
        try await checks(book, wait: 1)
        XCTAssertEqual(page.drawn.count, 0, "the first check is still held")
        goOn.end(.success(()))
        for call in [first, last] { _ = try await soon("a check") { await call.result }.get() }
        XCTAssertEqual(page.drawn.count, 2)
    }

    func testGivingUpAsTheTurnComesLosesNoTurn() async throws {
        let page = Self.page(), book = try await open(page), check = CheckBookArguments(project: book.handle)
        for round in 0..<30 {
            let begun = FirstAnswer<Void>(), goOn = FirstAnswer<Void>()
            page.meanwhile = {
                begun.end(.success(()))
                try? await goOn.answer()
            }
            let first = asked(book) { _ = try await $0.check(check, by: Self.caller) }
            _ = try await soon("the first check") { try? await begun.answer() }
            let second = asked(book) { _ = try await $0.check(check, by: Self.caller) }
            try await checks(book, wait: 1)
            // The turn is handed on and refused at about the same time.
            async let handed: Bool = goOn.end(.success(()))
            for _ in 0..<round * 4 { await Task.yield() }
            second.cancel()
            _ = await handed
            _ = try await soon("the first check") { await first.result }.get()
            let result = try await soon("the second check") { await second.result }
            if case .failure(let error) = result { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        page.meanwhile = nil
        let last = asked(book) { _ = try await $0.check(check, by: Self.caller) }
        _ = try await soon("a check after them") { await last.result }.get()
    }

    func testAPreviewHasItsImageOnceAndAPageNumberNeedsTheRevisionItIsOf() async throws {
        let page = Self.page(), book = try await open(page)
        let result = try await check(book, #"{"preview":{"target":{"spread":"coast"}}}"#).get()
        XCTAssertEqual(page.drawn.map(\.page.view), ["artwork"])
        XCTAssertEqual(page.drawn[0].page.maxEdge, 1000)
        let image = try XCTUnwrap(Value(encoding: result).record?["image"]?.record)
        XCTAssertEqual(image["data"], .string(Data("picture".utf8).base64EncodedString()))
        XCTAssertEqual(image["mimeType"], .text("image/png"))
        XCTAssertNil(image["picture"])
        let refusal = try await check(book, #"{"preview":{"target":{"spread":"nowhere"}}}"#).refusal
        XCTAssertEqual(refusal?.code, "SPREAD_NOT_FOUND")
        XCTAssertEqual(page.drawn.count, 1, "a wrong spread costs no drawing")
        let old = try await check(book, #"{"expectedRevision":"\#(String(repeating: "0", count: 64))","preview":{"target":{"page":3}}}"#).refusal
        XCTAssertEqual(old?.code, "REVISION_CONFLICT")
    }

    func testADraftIsDrawnAndNotSavedAndFollowsTheBook() async throws {
        let page = Self.page(), book = try await open(page), before = try book.file("project.json")
        let draft = #""draft":{"operations":[{"op":"duplicate_spread","spread":"coast","ref":"copy"}]},"preview":{"target":{"spread":"$copy"}}"#
        let old = await book.revision, result = try await check(book, #"{"expectedRevision":"\#(old)",\#(draft)}"#).get(), copy = try XCTUnwrap(result.draft?.references?["copy"])
        XCTAssertEqual(result.draft?.applied, true)
        XCTAssertEqual(page.drawn[0].page.request?.contains(copy), true)
        XCTAssertEqual(page.drawn[0].project["spreads"]?.list?.contains { $0.record?.string("id") == copy }, true)
        XCTAssertEqual(try Value(encoding: result).record?["image"]?.record?["draft"], .bool(true))
        XCTAssertEqual(try book.file("project.json"), before)
        // Its findings are of another book: what the agent was told of this one is as it was.
        let own = try await check(book).get()
        XCTAssertEqual(own.diagnostics.count, 1)
        // Of an older revision it is planned on the book as it is, which the answer says.
        _ = try await book.apply(book.request("title", #"[{"op":"set_title","title":"New"}]"#)).get()
        let moved = try await check(book, #"{"expectedRevision":"\#(old)",\#(draft)}"#).get(), now = await book.revision
        XCTAssertEqual(moved.revisionMoved, AgentRevisionMoved(expectedRevision: old, revision: now))
        XCTAssertEqual(page.drawn.last?.project.string("title"), "New")
        let wrong = try await check(book, #"{"expectedRevision":"\#(now)","draft":{"operations":[{"op":"remove_spread","spread":"nowhere"}]}}"#).refusal
        XCTAssertNotNil(wrong)
    }

    // MARK: A draft of the template

    private func put(_ files: [String: String], in book: Open) throws {
        for (path, text) in files {
            let file = book.folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
    /// The declarations of the book with one more layout, `poster`, which is like `panorama`.
    private static func withPoster() throws -> DefaultFormatDeclarations {
        let template = try XCTUnwrap(Value(parsing: AgentCalls().template).record), panorama = try XCTUnwrap(template.record("spreads")["panorama"])
        return try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(template.setting(["spreads", "poster"], panorama)))), defaultFormatID: XCTUnwrap(template.string("formatId")))
    }

    func testADraftOfTheTemplateIsDrawnAndJudgesTheOperations() async throws {
        let page = Self.page(), book = try await open(page), before = try (book.file("project.json"), book.file("template/index.tsx")), declared = try Self.withPoster()
        try put(["inbox/draft/index.tsx": "new", "inbox/draft/maps/poster.tsx": "poster", "inbox/draft/.DS_Store": "x"], in: book)
        book.window.drafted = { _ in .declared(declared) }
        let revision = await book.revision, insert = #""operations":[{"op":"insert_spread","definition":"poster","ref":"new"}]"#
        let without = try await check(book, #"{"expectedRevision":"\#(revision)","draft":{\#(insert)}}"#).refusal
        XCTAssertEqual(without?.code, "LAYOUT_NOT_FOUND")
        let result = try await check(book, #"{"expectedRevision":"\#(revision)","typescript":true,"draft":{"template":"inbox/draft",\#(insert)},"preview":{"target":{"spread":"$new"}}}"#).get()
        XCTAssertEqual(result.draft?.applied, true)
        XCTAssertEqual(result.draft?.template?.replaced, ["index.tsx"])
        XCTAssertEqual(result.draft?.template?.added, ["maps/poster.tsx"])
        XCTAssertEqual(page.drawn.last?.project.list("spreads").contains { $0.record?.string("definition") == "poster" }, true)
        XCTAssertEqual(book.window.templates, [TestWindow.draftedBundle])
        let files = ["index.tsx": Data("new".utf8), "maps/poster.tsx": Data("poster".utf8)]
        XCTAssertEqual(book.window.draftedFiles, [files])
        XCTAssertEqual(book.window.typed, [files])
        // By itself, and nothing of it stays.
        let alone = try await check(book, #"{"expectedRevision":"\#(revision)","draft":{"template":"inbox/draft"},"preview":{"target":{"spread":"coast"}}}"#).get()
        XCTAssertEqual(alone.draft?.applied, true)
        XCTAssertNil(alone.draft?.changes)
        XCTAssertEqual(try Value(encoding: alone).record?["image"]?.record?["draft"], .bool(true))
        _ = try await check(book).get()
        XCTAssertEqual(book.window.templates.last, .some(nil))
        let now = await book.revision
        XCTAssertEqual(now, revision)
        XCTAssertEqual(try book.file("project.json"), before.0)
        XCTAssertEqual(try book.file("template/index.tsx"), before.1)
    }

    func testFixturesAreDrawnWithADraftOfTheTemplate() async throws {
        let page = Self.page(), book = try await open(page), declared = try Self.withPoster()
        try put(["inbox/draft/index.tsx": "new"], in: book)
        book.window.drafted = { _ in .declared(declared) }
        // What the book's own template gave is no answer for this one.
        _ = try await check(book).get()
        let revision = await book.revision
        let result = try await check(book, #"{"expectedRevision":"\#(revision)","draft":{"template":"inbox/draft"},"fixtures":{"layouts":["panorama"],"cases":["empty"]}}"#).get()
        XCTAssertEqual(result.checks.fixtures.rawValue, "completed")
        XCTAssertGreaterThan(book.window.templates.count, 2)
        XCTAssertTrue(book.window.templates.dropFirst().allSatisfy { $0 == TestWindow.draftedBundle })
    }

    func testWhatIsWrongWithADraftOfTheTemplateIsFoundInItsFilesAndItMayMendTheBook() async throws {
        let page = Self.page(), book = try await open(page), declared = try Self.withPoster()
        try put(["inbox/draft/map.tsx": "}"], in: book)
        let fault = { @Sendable (path: String) in AgentTemplate.fault(TemplateFault(isCompileError: true, [AgentDiagnostic(code: "template-compile-error", stage: .template, severity: .error, message: "Unexpected", location: .init(path: path))])) }
        let revision = await book.revision, arguments = #"{"expectedRevision":"\#(revision)","draft":{"template":"inbox/draft"}}"#
        for (path, place) in [("template/map.tsx", "inbox/draft/map.tsx"), ("template/index.tsx", "template/index.tsx")] {
            book.window.drafted = { _ in fault(path) }
            let result = try await check(book, arguments).get()
            XCTAssertEqual(result.state, .error)
            XCTAssertEqual(result.checks.bundle, .failed)
            XCTAssertEqual(result.draft?.applied, false)
            XCTAssertEqual(result.diagnostics.map(\.location?.path), [place])
        }
        XCTAssertEqual(page.drawn.count, 0)
        // The book's own template does not compile, and that of the draft does.
        book.window.fault = TemplateFault(isCompileError: true, [AgentDiagnostic(code: "template-compile-error", stage: .template, severity: .error, message: "Broken")])
        book.window.drafted = { _ in .declared(declared) }
        let mended = try await check(book, arguments).get()
        XCTAssertEqual(mended.state, .ready)
        XCTAssertEqual(page.drawn.count, 1)
    }

    func testAFolderThatIsNoDraftOfATemplateIsRefused() async throws {
        let page = Self.page(), book = try await open(page), revision = await book.revision, files = FileManager.default
        try put(["inbox/nested/template/index.tsx": "x", "inbox/file": "x", "inbox/empty/.DS_Store": "x", "inbox/linked/index.tsx": "x"], in: book)
        try files.createSymbolicLink(at: book.folder.appendingPathComponent("inbox/linked/map.tsx"), withDestinationURL: book.folder.appendingPathComponent("project.json"))
        try files.createSymbolicLink(at: book.folder.appendingPathComponent("inbox/out"), withDestinationURL: book.folder.appendingPathComponent("template"))
        try put(Dictionary(uniqueKeysWithValues: (0..<513).map { ("inbox/many/\($0).ts", "") }), in: book)
        try put(["inbox/case/Index.tsx": "x", "inbox/kind/index.tsx/a.ts": "x", "inbox/packages/vendor/manifest.json": "{}",
                 "inbox/packages2/Vendor/x.js": "", "inbox/hidden/big.ts": String(repeating: "x", count: 9 << 20)], in: book)
        XCTAssertEqual(chflags(book.folder.appendingPathComponent("inbox/hidden/big.ts").path, UInt32(UF_HIDDEN)), 0)
        for (folder, words) in [("case", "only in upper and lower case"), ("kind", "is a folder"), ("packages", "rebuild_dependencies"), ("packages2", "rebuild_dependencies"), ("hidden", "8 MiB")] {
            let refusal = try await check(book, #"{"expectedRevision":"\#(revision)","draft":{"template":"inbox/\#(folder)"}}"#).refusal
            XCTAssertEqual(refusal?.code, "INVALID_TEMPLATE_DRAFT", folder)
            XCTAssertEqual(refusal?.message.contains(words), true, refusal?.message ?? folder)
        }
        for (folder, code, words) in [("nowhere", "INVALID_TEMPLATE_DRAFT", "no folder"), ("file", "INVALID_TEMPLATE_DRAFT", "no folder"), ("empty", "INVALID_TEMPLATE_DRAFT", "no template files"),
                                      ("nested", "INVALID_TEMPLATE_DRAFT", "inbox/nested/index.tsx instead of inbox/nested/template/index.tsx"), ("linked", "INVALID_TEMPLATE_DRAFT", "symbolic link"),
                                      ("many", "INVALID_TEMPLATE_DRAFT", "more than 512"), ("out", "PATH_NOT_ALLOWED", "outside")] {
            let refusal = try await check(book, #"{"expectedRevision":"\#(revision)","draft":{"template":"inbox/\#(folder)"}}"#).refusal
            XCTAssertEqual(refusal?.code, code, folder)
            XCTAssertEqual(refusal?.message.contains(words), true, refusal?.message ?? folder)
        }
        XCTAssertEqual(page.drawn.count, 0)
    }

    func testAFindingOfFixturesThatWasLeftOutForTheLimitIsListedTheNextTime() throws {
        var reported = ReportedFindings()
        let asked = CheckBookArguments.Fixtures(layouts: ["panorama"])
        func check(_ numbers: Range<Int>) throws -> (listed: [Value], isTruncated: Value?) {
            let report = AgentMap([("diagnostics", Value.list(numbers.map { .record(Record(["severity": .text("warning"), "message": .string("\($0)")])) }))])
            let record = try XCTUnwrap(Value(encoding: reported.fixtures(report, of: asked, for: "one", listsAll: false)).record)
            return (record.list("diagnostics"), record["diagnosticsTruncated"])
        }
        let first = try check(0..<101)
        XCTAssertEqual([first.listed.count, first.isTruncated == .bool(true) ? 1 : 0], [100, 1])
        let second = try check(0..<101)
        XCTAssertEqual(second.listed.compactMap { $0.record?.string("message") }, ["100"])
        XCTAssertEqual(try check(0..<101).listed.count, 0)
    }

    func testADraftListsOnlyWhatIsNotAsTheAgentKnowsIt() async throws {
        let added = #"{"message":"Too long.","code":"text-overflow","spread":"coast","box":"body","where":"Pages 6–7"}"#
        let page = TestPage { drawn in
            // The pages of a spread behind a new one are others, which makes no new finding of an old one.
            let isDraft = drawn.project.list("spreads").count > 17, moved = Self.empty.replacingOccurrences(of: "4–5", with: "6–7")
            return try Self.page(warnings: { isDraft ? moved + "," + added : Self.empty }).answer(to: drawn)
        }
        let book = try await open(page), count = SpreadIDs(of: await book.book).all.count, revision = await book.revision
        XCTAssertEqual(count, 17)
        let draft = #"{"expectedRevision":"\#(revision)","draft":{"operations":[{"op":"duplicate_spread","spread":"coast"}]}"#
        let first = try await check(book, draft + "}").get()
        XCTAssertEqual(Set(first.diagnostics.map(\.code)), ["photo-box-empty", "text-overflow"], "it was told of nothing yet")
        _ = try await check(book).get()
        for _ in 0..<2 {
            let next = try await check(book, draft + "}").get()
            XCTAssertEqual(next.diagnostics.map(\.code), ["text-overflow"])
            XCTAssertEqual(next.more["diagnosticsUnchanged"]?.record?["warnings"], .number(1))
        }
        let all = try await check(book, draft + #","include":["occurrences"]}"#).get()
        XCTAssertEqual(all.diagnostics.count, 2)
    }

    /// The pages read a linked source by `path` and `linked: true`. In a book of format 8 it has only a name, and one without a path keeps the whole book from being drawn.
    func testEveryCheckTellsThePagesOfLinkedSourcesAsTheyReadThem() async throws {
        let calls = try AgentCalls(), folder = try makeBook(calls), file = folder.appendingPathComponent("project.json")
        var project = try XCTUnwrap(Value(parsing: Data(contentsOf: file)).record)
        for (section, id, name) in [("texts", "notebook", "Day 1.md"), ("files", "kvaenan", "Track.gpx")] as [(ExactString, ExactString, String)] {
            project = project.setting([section, id], .record([("linked", .record([("name", .string(name))]))]))
        }
        try Data(JSONText.file(project)).write(to: file)
        let page = Self.page(), book = try await open(folder, Declared(calls.declarations))
        book.window.page = page
        let before = try book.file("project.json"), revision = await book.revision
        let asked = [
            "saved": "{}", "preview": #"{"preview":{"target":{"spread":"notebook"}}}"#, "inspect": #"{"inspect":{"spread":"notebook"}}"#, "cover": #"{"cover":true}"#,
            "draft": #"{"expectedRevision":"\#(revision)","draft":{"operations":[{"op":"duplicate_spread","spread":"notebook","ref":"copy"}]},"preview":{"target":{"spread":"$copy"}}}"#,
            "fixtures": #"{"fixtures":{"layouts":["textPage"],"cases":["typical"]}}"#,
        ]
        for (what, arguments) in asked {
            let drawn = page.drawn.count, result = try await check(book, arguments).get()
            XCTAssertEqual(result.state, .ready, what)
            XCTAssertGreaterThan(page.drawn.count, drawn, what)
            for one in page.drawn.dropFirst(drawn) {
                for (section, id, name) in [("texts", "notebook", "Day 1.md"), ("files", "kvaenan", "Track.gpx")] as [(ExactString, ExactString, String)] {
                    let entry = one.project[section]?.record?[id]?.record
                    XCTAssertEqual(entry?.string("path"), name, "\(what), \(one.page.view)")
                    XCTAssertEqual(entry?["linked"]?.bool, true, "\(what), \(one.page.view)")
                }
            }
        }
        XCTAssertEqual(try book.file("project.json"), before)
        XCTAssertEqual(page.drawn.contains { $0.fixture != nil }, true)
    }

    func testAChangeWhileItIsDrawnIsToldAndTypesAreCheckedWhenAsked() async throws {
        let page = Self.page(), book = try await open(page)
        book.window.whileReading = { [queue = book.queue, session = book.session] in
            _ = try? await session.apply(BookEdit(.operations([.setTitle(ExactString(UUID().uuidString))])), basedOn: session.current.snapshot.revision)
            _ = queue
        }
        let result = try await check(book, #"{"typescript":true}"#).get(), now = await book.revision
        XCTAssertEqual(result.checks.typescript.rawValue, "passed")
        XCTAssertNotNil(result.typecheck)
        XCTAssertTrue(result.revision == now || result.superseded == AgentSuperseded(revision: now))
    }

    func testOtherToolsAreAnsweredFromTheLastCheckWhileNothingChanged() async throws {
        let page = Self.page(), book = try await open(page), context = GetAuthoringContextArguments(project: book.handle)
        let first = try await book.call { try await $0.context(context, by: Self.caller) }.get()
        XCTAssertEqual(first.checks?.layout.rawValue, "completed")
        XCTAssertEqual(first.diagnostics?.map(\.code), ["photo-box-empty"])
        XCTAssertEqual(page.drawn.count, 1)
        _ = try await book.call { try await $0.context(context, by: Self.caller) }.get()
        let spreads = try await book.call { try await $0.inspect(InspectBookArguments(project: book.handle, view: .spreads, offset: 0), by: Self.caller) }.get()
        XCTAssertEqual(spreads.checks.layout.rawValue, "completed")
        XCTAssertEqual(page.drawn.count, 1)
        // A picture of the book has another look, and an edit makes another book.
        page.looks = 2
        _ = try await book.call { try await $0.context(context, by: Self.caller) }.get()
        XCTAssertEqual(page.drawn.count, 2)
        _ = try await book.apply(book.request("title", #"[{"op":"set_title","title":"New"}]"#)).get()
        _ = try await book.call { try await $0.context(context, by: Self.caller) }.get()
        XCTAssertEqual(page.drawn.count, 3)
    }

    func testTheElementsOfASpread() async throws {
        let page = Self.page(), book = try await open(page)
        let result = try await book.call { try await $0.inspect(InspectBookArguments(project: book.handle, view: .elements, offset: 0, spread: "coast"), by: Self.caller) }.get()
        let answer = try XCTUnwrap(Value(encoding: result).record)
        XCTAssertEqual(answer["items"]?.list?.first?.record?["id"], .text("hero"))
        XCTAssertEqual(answer["coordinateSpace"], .text("sheet-bleed-mm"))
        XCTAssertEqual(answer["total"], .number(1))
        XCTAssertEqual(page.drawn.map(\.page.view), ["check"])
        XCTAssertEqual(page.drawn[0].page.inspect?.contains(#""spread":"coast""#), true)
        let cover = try await book.call { try await $0.inspect(InspectBookArguments(project: book.handle, view: .elements, offset: 0, cover: true), by: Self.caller) }.get()
        XCTAssertEqual(cover.more["state"], .text("ready"))
        XCTAssertEqual(page.drawn.last?.page.view, "cover-check")
    }

    func testABookThatCannotBeDrawn() async throws {
        let page = TestPage { _ in throw CheckDrawingFailure(isTimeout: true, "The book took too long.") }, book = try await open(page)
        let result = try await check(book).get()
        XCTAssertEqual(result.state, .error)
        XCTAssertEqual(result.checks.layout.rawValue, "failed")
        XCTAssertEqual(result.diagnostics.map(\.code), ["render-timeout"])
        XCTAssertEqual(result.diagnostics.map(\.message), ["The book took too long."])
    }

    func testATemplateThatDoesNotLoadIsNotDrawn() async throws {
        let page = Self.page(), book = try await open(page)
        book.window.fault = TemplateFault(isCompileError: true, [AgentDiagnostic(code: "template-compile-error", stage: .template, severity: .error, message: "Unexpected \"}\"")])
        let fault = try await check(book).get()
        XCTAssertEqual(fault.state, .error)
        XCTAssertEqual(fault.diagnostics.map(\.code), ["template-compile-error"])
        XCTAssertEqual(page.drawn.count, 0)
    }

    func testFixturesAreSyntheticBooksAndLeaveTheBookAlone() async throws {
        // Each synthetic spread has a finding.
        let page = TestPage { drawn in
            let ids = drawn.fixture == nil ? ["coast"] : drawn.project.list("spreads").compactMap { $0.record?.string("id") }
            return try Self.page(warnings: { ids.map { Self.empty.replacingOccurrences(of: "coast", with: $0).replacingOccurrences(of: "photo-box-empty", with: "text-overflow") }.joined(separator: ",") }).answer(to: drawn)
        }
        let book = try await open(page), before = try book.file("project.json")
        let result = try await check(book, #"{"fixtures":{"layouts":["panorama"],"cases":["empty","typical"]}}"#).get()
        let fixtures = try XCTUnwrap(Value(encoding: result).record?["fixtures"]?.record)
        XCTAssertEqual(fixtures["committed"], .bool(false))
        XCTAssertEqual(fixtures["revision"], result.revision.map { .string($0) })
        XCTAssertEqual(result.checks.fixtures.rawValue, "completed")
        // The book itself first, then one of the cases.
        XCTAssertNil(page.drawn[0].fixture)
        XCTAssertTrue(page.drawn.dropFirst().allSatisfy { $0.fixture != nil })
        XCTAssertGreaterThan(page.drawn.count, 1)
        XCTAssertEqual(try book.file("project.json"), before)
        // The same fixtures again, such as after an edit of the template.
        func findings(_ arguments: String) async throws -> (listed: Int, known: Value?) {
            let report = try await check(book, arguments).get().fixtures
            return (report?["diagnostics"]?.list?.count ?? -1, report?["diagnosticsUnchanged"]?.record?["warnings"])
        }
        let count = fixtures["diagnostics"]?.list?.count ?? 0
        XCTAssertGreaterThan(count, 0)
        XCTAssertNil(fixtures["diagnosticsUnchanged"])
        var again = try await findings(#"{"fixtures":{"layouts":["panorama"],"cases":["empty","typical"],"preview":{}}}"#)
        XCTAssertEqual(again.listed, 0)
        XCTAssertEqual(again.known, .number(Double(count)))
        again = try await findings(#"{"include":["occurrences"],"fixtures":{"layouts":["panorama"],"cases":["empty","typical"]}}"#)
        XCTAssertEqual(again.listed, count)
        again = try await findings(#"{"fixtures":{"layouts":["panorama"],"cases":["empty"]}}"#)
        XCTAssertNil(again.known, "others than before")
        let wrong = try await check(book, #"{"fixtures":{"layouts":["nowhere"]}}"#).refusal
        XCTAssertEqual(wrong?.code, "LAYOUT_NOT_FOUND")
    }

    // MARK: Packages

    func testARebuildOfThePackagesAndTheDeclarationsForEditors() async throws {
        let book = try await open(), asked = RebuildDependenciesArguments(project: book.handle)
        book.window.packages = { PackageBuild(vendor: ["manifest.json": Data()], lockfile: Data("{}".utf8), packages: ["b": "2", "a": "1"], imports: ["a", "b"], untyped: ["b"]) }
        let done = try await book.call { try await $0.rebuildPackages(asked) }.get()
        XCTAssertEqual(done.state, .ready)
        XCTAssertEqual(done.packages, ["a": "1", "b": "2"])
        XCTAssertEqual([done.reused, done.lockfileUpdated, done.leftoverNodeModules], [true, true, false])
        XCTAssertEqual(done.notice, "Saved the bundle in template/vendor/ and refreshed generated authoring types and agent references; the book renders it now. Run check_book.")
        book.window.packages = {
            var build = PackageBuild()
            build.unwritten = ["The skill was left."]
            return build
        }
        let partly = try await book.call { try await $0.rebuildPackages(asked) }.get()
        XCTAssertEqual(partly.state, .ready)
        XCTAssertEqual(partly.notice, "Saved the bundle in template/vendor/; the book renders it now. Run check_book. The skill was left.")
        for (failure, code) in [(TemplatePackagesFailure.unavailable("No esbuild"), "AUTHORING_FAILED"), (.failed("No such file"), "PACKAGES_FAILED"), (.invalid("No package.json"), "PACKAGE_INVALID")] {
            book.window.packages = { throw failure }
            let refusal = try await book.call { try await $0.rebuildPackages(asked) }.refusal
            XCTAssertEqual(refusal, AgentFailure(code, failure.localizedDescription))
        }
        // The agent runs the command itself.
        book.window.packages = { throw TemplatePackagesFailure.notInstalled(PackageInstallation(folder: URL(fileURLWithPath: "/there"), command: "cd '/there' && npm install")) }
        let missing = try await book.call { try await $0.rebuildPackages(asked) }.refusal
        XCTAssertEqual(missing?.code, "PACKAGES_NOT_INSTALLED")
        XCTAssertEqual(missing?.message.hasSuffix("call rebuild_dependencies again:\ncd '/there' && npm install"), true)
        book.window.packages = { throw BookError.readOnly }
        let unwritable = try await book.call { try await $0.rebuildPackages(asked) }.refusal
        XCTAssertEqual(unwritable?.code, "READ_ONLY")
        // Bundling goes on, and the next call asks for the same.
        book.window.packages = {
            try await Task.sleep(for: .seconds(60))
            return PackageBuild()
        }
        let waiting = try await book.call { try await $0.rebuildPackages(asked, limit: .milliseconds(50)) }.get()
        XCTAssertEqual(waiting.state, .installing)
        XCTAssertNotNil(waiting.notice)

        book.window.sdkState = .stale
        let context = try await book.call { try await $0.context(GetAuthoringContextArguments(project: book.handle), by: Self.caller) }.get(), sdk = context.more["sdk"]?.record
        XCTAssertEqual(sdk?["snapshot"], .text("stale"))
        XCTAssertNotNil(sdk?["notice"])
        let sources = try await book.call { try await $0.context(GetAuthoringContextArguments(project: book.handle, includeSource: ["template/index.tsx"]), by: Self.caller) }.get()
        XCTAssertNil(sources.more["sdk"])
    }

    /// The words of an export are Electron's too (src/export-errors.ts).
    func testAnExportSumsUpTheOriginalsThatAreNotHereByTheirCause() async throws {
        func missing(_ source: String, _ spread: String, _ problem: String, _ more: String = "") -> String {
            #"{"message":"m","code":"source-unavailable","source":"\#(source)","spread":"\#(spread)","problem":"\#(problem)","where":"Pages 2–3"\#(more)}"#
        }
        func findings(_ all: String...) throws -> [RenderFinding] { try JSONDecoder().decode([RenderFinding].self, from: Data(("[" + all.joined(separator: ",") + "]").utf8)) }
        let errors = try findings(missing("a", "one", "Lightroom Classic is not running."), missing("a", "two", "Lightroom Classic is not running."), missing("b", "two", "Lightroom Classic is not running."),
                                   missing("c", "two", "The file is gone."), #"{"message":"Text overflows.","code":"text-overflow","where":"Pages 2–3"}"#)
        let list = ExportReport.exportErrors(errors)
        XCTAssertEqual(list.split(separator: "\n").map(String.init), ["Lightroom Classic is not running: 2 photos on 2 spreads will print from cached previews.",
                                                                      "The file is gone: 1 photo on 1 spread will print from cached previews.", "Pages 2–3 · Text overflows."])
        let away = try findings(missing("a", "one", "Lightroom Classic is not running.", #","away":"catalog""#)), boxes = try findings(Self.empty, Self.empty)
        let printed = ExportReport.exportFound(.init(warnings: boxes, errors: away), isProof: false), proof = ExportReport.exportFound(.init(warnings: [], errors: away), isProof: true)
        XCTAssertEqual(printed, " 2 warnings in Book check. 1 photo prints from a preview, on a marked page.")
        XCTAssertEqual(proof, " 1 photo prints from a preview, on a marked page.")
        // The empty boxes are one finding with its places, and the original that is elsewhere is no error.
        let book = Data(#"{"project":{"spreads":[],"files":{},"texts":{}},"photos":{}}"#.utf8)
        let made = try await ExportReport.exportCheck(.init(warnings: boxes, errors: away), book: book)
        // The same findings as the rows of the app's panel.
        XCTAssertEqual(made.rows.map(\.items.count).reduce(0, +), 3)
        XCTAssertFalse(made.findings.contains { $0.severity == "error" })
        XCTAssertEqual(made.findings.first { $0.code == "photo-box-empty" }?.occurrences?.count, 2)
        XCTAssertEqual(made.findings.count, 2)
    }
}
