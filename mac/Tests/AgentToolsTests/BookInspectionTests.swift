import XCTest
import Foundation
import ImageIO
@testable import ImageFlowAgentTools
import ImageFlowAgents
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowBookRules
import ImageFlowEditing

/// The questions that Generator/inspect.ts asked the Electron app's service about books, asked here, with the same answers.
final class BookInspectionTests: AgentToolsTestCase {
    private static func fixture(_ name: String) throws -> JObject {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(name).json")
        return try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
    }
    private static let contract = Result { try AgentContract(resources: sources.appendingPathComponent("mac/Sources/Agents/Resources")) }

    /// A copy of a sample with the manifests of the file.
    private func open(_ all: JObject, sample: String) async throws -> Open {
        let folder = work.appendingPathComponent("Book.imageflow", isDirectory: true), files = FileManager.default
        try files.copyItem(at: Self.sources.appendingPathComponent("sample/\(sample)"), to: folder)
        // What ImageFlow writes into a template when it opens the book; a checkout that never opened the sample lacks it.
        let sdk = folder.appendingPathComponent("template/.imageflow-sdk", isDirectory: true)
        if !files.fileExists(atPath: sdk.path) {
            try files.createDirectory(at: sdk, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: sdk.appendingPathComponent("api.json"))
        }
        try? files.removeItem(at: folder.appendingPathComponent("photos"))
        try files.copyItem(at: Self.sources.appendingPathComponent("sample/shared/photos"), to: folder.appendingPathComponent("photos"))
        for (name, key) in [("project.json", "project"), ("photos.json", "photos")] {
            try Data(try XCTUnwrap(all.string(key)).utf8).write(to: folder.appendingPathComponent(name))
        }
        let template = try XCTUnwrap(all.object("template"))
        let declarations = try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(Record(template)))), defaultFormatID: XCTUnwrap(template.string("formatId")))
        let book = try await open(folder, Declared(declarations))
        let index = try XCTUnwrap(JSONParser.parse(Data(try XCTUnwrap(all.string("photos")).utf8)).object)
        for (id, fact) in all.object("facts")?.entries ?? [] {
            let file = index.object(id)?.string("path").map(folder.appendingPathComponent)
            book.window.photos[id] = AgentPicture(fact: Data(JSONText.compact(Value(fact))), file: file, thumbnail: nil, problem: nil)
        }
        return book
    }

    private func ask(_ book: Open, _ tool: String, _ args: JObject) async throws -> AgentValue {
        var arguments = Record(["project": .text(ExactString(book.handle))])
        for (key, value) in args.entries { arguments.set(ExactString(key), Value(value)) }
        let call = try Self.contract.get().call(tool, .object(arguments.object)), agent = book.agent
        return try await soon(tool) {
            do {
                switch call {
                case .inspectBook(let asked): return try AgentValue(encoding: try await agent.inspect(asked, by: Self.caller))
                case .getAuthoringContext(let asked): return try AgentValue(encoding: try await agent.context(asked, by: Self.caller))
                default: return AgentValue(.null)
                }
            } catch { return (error as? AgentFailure)?.result ?? AgentValue(.text(ExactString("\(error)"))) }
        }
    }

    private func repeatCalls(_ name: String, sample: String) async throws {
        let all = try Self.fixture("inspect-" + name), book = try await open(all, sample: sample), steps = all.array("steps")?.items.compactMap(\.object) ?? []
        XCTAssertGreaterThan(steps.count, 30)
        let fault = TemplateFault(isCompileError: true, try XCTUnwrap(all.array("fault")).items.map { try AgentValue(Value($0)).decoded() })
        let index = book.folder.appendingPathComponent("template/index.tsx"), code = try Data(contentsOf: index), broken = Data(try XCTUnwrap(all.string("broken")).utf8), root = await book.book.folder.path
        var isBroken = false
        let format = try XCTUnwrap(JSONParser.parse(Data(try XCTUnwrap(all.string("project")).utf8)).object).string("format")
        let template = Value.record(try Self.inFormat(XCTUnwrap(all.object("template")), format))
        for step in steps {
            let what = name + ": " + (step.string("name") ?? "")
            if isBroken != (step["broken"] != nil) {
                isBroken.toggle()
                try (isBroken ? broken : code).write(to: index)
                book.window.fault = isBroken ? fault : nil
                await book.session.checkOutside()
            }
            let revision = await book.revision
            let answer = try await ask(book, try XCTUnwrap(step.string("tool")), try XCTUnwrap(step.object("args")))
            var given = try XCTUnwrap(answer.value.record, what)
            if given["project"] != nil { given.set("project", .text(given["project"]?.text?.text == book.handle ? "HANDLE" : "?")) }
            if given["revision"] != nil { given.set("revision", .text(given["revision"]?.text?.text == revision ? "REVISION" : "?")) }
            if given["root"] != nil { given.set("root", .text(given["root"]?.text?.text == root ? "ROOT" : "?")) }
            if let own = given["template"], Self.difference(own, template) == nil { given.set("template", .text("TEMPLATE")) }
            try shorten(&given, what)
            if let difference = Self.difference(.record(given), Value(try XCTUnwrap(step["result"]))) { XCTFail(what + ": " + difference) }
        }
    }
    /// Names what ImageFlow ships as the file does, after comparing it with docs/.
    private func shorten(_ given: inout Record, _ what: String) throws {
        let docs = Self.sources.appendingPathComponent("docs")
        func text(_ path: String) throws -> String { try String(contentsOf: docs.appendingPathComponent(path), encoding: .utf8) }
        if let image = given["image"]?.record {
            let data = try XCTUnwrap(Data(base64Encoded: image["data"]?.text?.text ?? "")), drawn = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
            XCTAssertEqual([.number(Double(drawn.width)), .number(Double(drawn.height))], [image["width"], image["height"]], what)
            var image = image
            image.set("data", .text("IMAGE"))
            given.set("image", .record(image))
        }
        if let guide = given["guide"]?.text?.text {
            XCTAssertTrue(guide.contains("authoring-workflow"), what)
            given.set("guide", .text("GUIDE"))
        }
        if let topics = given["topics"]?.list {
            given.set("topics", .list(try topics.map { topic in
                let id = try XCTUnwrap(topic.record?["id"]?.text)
                XCTAssertEqual(topic.record?["bytes"], .number(Double(try text("template-api/\(id).md").utf8.count)), what)
                return .text(id)
            }))
        }
        if let topics = given["docs"]?.record {
            for topic in topics.entries { XCTAssertEqual(topic.value.text?.text, try text("template-api/\(topic.key).md"), what) }
            given.set("docs", .list(topics.entries.map { .text($0.key) }))
        }
        if let examples = given["examples"]?.list {
            given.set("examples", .list(try examples.map { example in
                let name = try XCTUnwrap(example.record?["name"]?.text), source = try text("examples/\(name).tsx")
                XCTAssertEqual("// " + (example.record?["description"]?.text?.text ?? ""), source.components(separatedBy: "\n")[0], what)
                guard let own = example.record?["source"]?.text else { return .text(name) }
                XCTAssertEqual(own.text, source, what)
                return .text(ExactString(name.text + " in full"))
            }))
        }
        if let capabilities = given["capabilities"]?.record {
            XCTAssertTrue(capabilities["templateApi"]?.record?["exports"]?.list?.contains(.text("defineTemplate")) == true, what)
            given.set("capabilities", .text("CAPABILITIES"))
        }
        if var sources = given["sources"]?.record {
            for source in sources.entries {
                var file = try XCTUnwrap(source.value.record)
                file.set("text", .number(Double(file["text"]?.text?.text.utf16.count ?? -1)))
                sources.set(source.key, .record(file))
            }
            given.set("sources", .record(sources))
        }
    }
    /// `inFormat` of BookCoreTests/Generator/shared.ts.
    private static func inFormat(_ template: JObject, _ id: String?) throws -> Record {
        let copy = template.clone()
        if let id, id != template.string("formatId"), let format = template.object("printFormats")?.object(id)?.clone() {
            format["structure"] = template.object("structures")?[id]
            copy["formatId"] = .string(id)
            copy["format"] = .object(format)
        }
        return Record(copy)
    }
    /// Where two values first differ; which key comes first is no part of the contract.
    private static func difference(_ given: Value, _ expected: Value, at path: String = "") -> String? {
        func shown(_ value: Value?) -> String { value.map { String(String(decoding: JSONText.compact($0), as: UTF8.self).prefix(300)) } ?? "nothing" }
        switch (given, expected) {
        case (.record(let a), .record(let b)):
            for entry in b.entries {
                guard let own = a[entry.key] else { return "\(path).\(entry.key): nothing instead of \(shown(entry.value))" }
                if let found = difference(own, entry.value, at: "\(path).\(entry.key)") { return found }
            }
            return a.entries.first { b[$0.key] == nil }.map { "\(path).\($0.key): \(shown($0.value)) instead of nothing" }
        case (.list(let a), .list(let b)):
            if a.count != b.count { return "\(path): \(a.count) items instead of \(b.count): \(shown(given)) instead of \(shown(expected))" }
            return a.indices.lazy.compactMap { difference(a[$0], b[$0], at: "\(path)[\($0)]") }.first
        default: return given == expected ? nil : "\(path): \(shown(given)) instead of \(shown(expected))"
        }
    }

    func testTheStarterIsDescribedAsElectronDescribesIt() async throws { try await repeatCalls("starter", sample: "starter") }
    func testTheCalendarIsDescribedAsElectronDescribesIt() async throws { try await repeatCalls("calendar", sample: "calendar") }
    func testTheTypographyBookIsDescribedAsElectronDescribesIt() async throws { try await repeatCalls("typography", sample: "typography") }
    /// Photo sets, split spreads, content that is set aside, sources that are not there.
    func testABookWithEverythingIsDescribedAsElectronDescribesIt() async throws { try await repeatCalls("everything", sample: "starter") }

    func testPhotoSheetsAreLaidOutAsInElectron() throws {
        let all = try Self.fixture("photo-sheets"), layouts = all.array("layouts")?.items.compactMap(\.object) ?? [], texts = all.array("texts")?.items.compactMap(\.object) ?? []
        XCTAssertEqual([layouts.count, texts.count], [12, 4])
        for one in layouts {
            let sizes = (one.array("sizes")?.items ?? []).map { size -> CGSize? in (size.array?.items.compactMap(\.number)).flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil } }
            let layout = PhotoSheet.Layout(sizes, maxEdge: Int(one.number("maxEdge")!), columns: Int(one.number("columns")!)), sheet = one.object("sheet")!
            XCTAssertEqual([layout.columns, layout.width, layout.height].map(Double.init), ["columns", "width", "height"].map { sheet.number($0)! })
            let cells = layout.cells.map { cell -> [Double] in [cell.photo.minX, cell.photo.minY, cell.photo.width, cell.photo.height, cell.label.minX, cell.label.minY, cell.label.width].map { Double($0) } }
            XCTAssertEqual(cells, one.array("cells")!.items.map { $0.array!.items.map { $0.number! } })
        }
        for one in texts { XCTAssertEqual(PhotoSheet.fitted(one.string("text")!, one.number("width")!), one.string("fitted")) }
    }

    // MARK: One revision

    private func starter() async throws -> Open { try await open(Self.fixture("inspect-starter"), sample: "starter") }
    private func inspect(_ book: Open, _ view: InspectBookArguments.View, session: String = "a", _ change: (inout InspectBookArguments) -> Void = { _ in }) async throws -> InspectBookResult {
        var asked = InspectBookArguments(project: book.handle, view: view, offset: 0)
        change(&asked)
        return try await book.agent.inspect(asked, by: AgentCaller(name: "Test", session: session))
    }
    private func title(_ result: InspectBookResult) -> String? { result.more["title"]?.value.text?.text }

    func testAnEditShowsWithItsRevision() async throws {
        let book = try await starter(), before = try await inspect(book, .summary)
        let edit = try await book.apply(book.request("title", #"[{ "op": "set_title", "title": "Another" }]"#)), after = try await inspect(book, .summary)
        XCTAssertEqual(title(after), "Another")
        XCTAssertEqual(after.revision, edit.answer?.revision)
        XCTAssertNotEqual(after.revision, before.revision)
        // As a base for the next edit.
        let next = ApplyBookChangesArguments(project: book.handle, expectedRevision: try XCTUnwrap(after.revision), idempotencyKey: "next", label: "Next",
                                             operations: [AgentValue(.record(Record(["op": .text("set_title"), "title": .text("Third")])))], dryRun: false)
        let answer = try await book.apply(next)
        XCTAssertEqual(answer.answer?.state, .ready)
    }

    func testAnEditWhileTheTemplateIsReadIsNotMixedIn() async throws {
        let book = try await starter(), before = await book.revision, queue = book.queue, session = book.session, once = Once()
        book.window.whileReading = {
            guard once.take() else { return }
            let operation = EditOperation(Record(["op": .text("set_title"), "title": .text("Meanwhile")]))
            let outcome = await queue.request(EditRequest(basedOn: await session.current.snapshot.revision, edit: .operations([operation])))
            guard case .applied = outcome else { return XCTFail("\(outcome)") }
        }
        // The edit went through although the inspection had begun, which tells of the book before it.
        let result = try await inspect(book, .summary)
        XCTAssertEqual(result.revision, before)
        XCTAssertNotEqual(title(result), "Meanwhile")
        let next = try await inspect(book, .summary), now = await book.revision
        XCTAssertEqual(title(next), "Meanwhile")
        XCTAssertEqual(next.revision, now)
    }

    func testATemplateThatChangesMeanwhileIsReadAgain() async throws {
        let book = try await starter(), file = book.folder.appendingPathComponent("template/index.tsx"), once = Once(), before = try await inspect(book, .summary)
        book.window.whileReading = {
            guard once.take() else { return }
            try? Data("export default {};\n".utf8).write(to: file)
        }
        let result = try await inspect(book, .summary), now = await book.revision
        XCTAssertEqual(result.revision, now)
        XCTAssertNotEqual(result.revision, before.revision)
        XCTAssertNotEqual(result.templateIdentity?.current.hash, before.templateIdentity?.current.hash)

        let count = Counter()
        book.window.whileReading = { try? Data("export default {}; // \(count.next())\n".utf8).write(to: file) }
        do {
            _ = try await inspect(book, .summary)
            XCTFail("A template that never rests was described.")
        } catch let failure as AgentFailure { XCTAssertEqual(failure.code, "SOURCE_CHANGED") }
        XCTAssertEqual(count.next(), 5)
    }

    // MARK: What else a reply says

    func testFindingsAreListedOnceForEachAgent() async throws {
        let book = try await starter()
        book.window.fault = TemplateFault(isCompileError: true, [AgentDiagnostic(code: "one", stage: .template, severity: .error, message: "One")])
        let first = try await inspect(book, .summary), second = try await inspect(book, .summary), other = try await inspect(book, .summary, session: "b")
        XCTAssertEqual([first.diagnostics.count, second.diagnostics.count, other.diagnostics.count], [1, 0, 1])
        XCTAssertEqual(second.more["diagnosticsUnchanged"]?.value.record?["errors"], .number(1))
        // The context lists all, always.
        let context = try await book.agent.context(GetAuthoringContextArguments(project: book.handle), by: AgentCaller(name: "Test", session: "a"))
        XCTAssertEqual(context.diagnostics?.map(\.code), ["one"])
    }

    func testTheSummaryNamesTheOpenEditor() async throws {
        let book = try await starter()
        book.window.say(.editing(OpenEditor(label: "text editor", spread: "coast", page: "left", field: "body")))
        let summary = try await inspect(book, .summary), spreads = try await inspect(book, .spreads)
        XCTAssertEqual(summary.activeEditor, .init(label: "text editor", spread: "coast", page: .left, field: "body"))
        XCTAssertNil(spreads.activeEditor)
    }

    func testElementsAreNotThereYet() async throws {
        let book = try await starter()
        do {
            _ = try await inspect(book, .elements) { $0.spread = "coast" }
            XCTFail("There is no rendered page.")
        } catch let failure as AgentFailure { XCTAssertEqual(failure.code, "TOOL_NOT_AVAILABLE") }
    }

    func testAPhotoThatCannotBeDrawnSaysWhy() async throws {
        let book = try await starter(), ids = book.window.photos.keys.sorted()
        book.window.photos[ids[0]] = AgentPicture(fact: nil, file: nil, thumbnail: nil, problem: "The drive is not connected.")
        let result = try await inspect(book, .sources) { ($0.photos, $0.sheet) = ([ids[0], ids[1]], .init(columns: 2, maxEdge: 500, format: .png)) }
        XCTAssertEqual(result.image?.cells.map(\.missing), ["The drive is not connected.", nil])
        XCTAssertEqual(result.image?.mimeType, .imagePng)
        // Different greys: the empty cell, and the paper around it.
        let data = try XCTUnwrap(result.image?.more["data"]?.value.text.flatMap { Data(base64Encoded: $0.text) })
        let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let cell = try XCTUnwrap(result.image?.cells[0].more), corner = CGPoint(x: Self.number(cell, "x"), y: Self.number(cell, "y"))
        XCTAssertEqual(try Self.red(image, at: CGPoint(x: corner.x + 2, y: corner.y + 2)), 0xD0)
        XCTAssertEqual(try Self.red(image, at: CGPoint(x: 1, y: 1)), 0xE9)
    }
    private static func number(_ map: AgentMap<AgentValue>, _ key: String) -> Double { if case .number(let number)? = map[key]?.value { return number }; return -1 }
    private static func red(_ image: CGImage, at point: CGPoint) throws -> UInt8 {
        var pixel: [UInt8] = [0, 0, 0, 0]
        let one = try XCTUnwrap(image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))))
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0]
    }

    // MARK: Files

    private func context(_ book: Open, _ paths: [String]) async throws -> GetAuthoringContextResult {
        try await book.agent.context(GetAuthoringContextArguments(project: book.handle, includeSource: paths), by: Self.caller)
    }

    func testFilesOutsideTheTemplateAndTheTextsAreNotRead() async throws {
        let book = try await starter(), files = FileManager.default, template = book.folder.appendingPathComponent("template")
        let secret = work.appendingPathComponent("secret.md")
        try Data("secret".utf8).write(to: secret)
        try files.createSymbolicLink(at: template.appendingPathComponent("link.md"), withDestinationURL: secret)
        try Data(count: 512_001).write(to: template.appendingPathComponent("large.css"))
        try Data(count: 10).write(to: template.appendingPathComponent("photo.png"))
        try files.createDirectory(at: template.appendingPathComponent("folder.ts"), withIntermediateDirectories: true)
        let paths = ["template/link.md", "template/large.css", "template/photo.png", "template/folder.ts", "template/gone.ts", "project.json", "template/index.tsx"]
        let result = try await context(book, paths)
        XCTAssertEqual(result.sources?.entries.map(\.key.text), ["template/index.tsx"])
        let findings = result.diagnostics?.filter { $0.location?.path != "template" }.map { "\($0.location?.path ?? ""): \($0.message)" }
        XCTAssertEqual(findings, [
            "template/link.md: The path points outside the book folder it must be in.",
            "template/large.css: Read this source using your workspace tools; it exceeds 512 KB.",
            "template/photo.png: Context reads support TS, TSX, CSS, JSON and Markdown files.",
            "template/folder.ts: Context reads require regular source files.",
            "template/gone.ts: The book has no file template/gone.ts.",
            "project.json: Use a relative path inside template/ or texts/.",
        ])
        // A template with a link in it has no hash.
        XCTAssertNil(result.templateIdentity?.current.hash)
        XCTAssertEqual(result.diagnostics?.first { $0.location?.path == "template" }?.message, "link.md is a symbolic link. Templates must contain their files.")
    }

    func testALongFileIsCut() async throws {
        let book = try await starter(), long = String(repeating: "a", count: 31_999) + "😀 and more"
        try Data(long.utf8).write(to: book.folder.appendingPathComponent("template/long.md"))
        let result = try await context(book, ["template/long.md"]), source = try XCTUnwrap(result.sources?["template/long.md"])
        XCTAssertEqual(source.text, String(repeating: "a", count: 31_999))
        XCTAssertTrue(source.truncated)
    }

    func testGeneratedFoldersAreListedAsOne() async throws {
        let book = try await starter(), template = book.folder.appendingPathComponent("template")
        for path in ["vendor/a/index.js", "vendor/b.js", ".imageflow-sdk/api.json", "fonts/One.woff2", "parts/a.tsx", ".hidden"] {
            let file = template.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        let result = try await book.agent.context(GetAuthoringContextArguments(project: book.handle), by: Self.caller), files = try XCTUnwrap(result.templateFiles)
        for one in ["template/vendor/", "template/.imageflow-sdk/", "template/fonts/", "template/parts/a.tsx", "template/.hidden", "template/index.tsx"] { XCTAssertTrue(files.contains(one), one) }
        XCTAssertFalse(files.contains { $0.hasPrefix("template/vendor/") && $0 != "template/vendor/" })
    }
}

/// True the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var isTaken = false
    func take() -> Bool { lock.withLock { defer { isTaken = true }; return !isTaken } }
}
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}
