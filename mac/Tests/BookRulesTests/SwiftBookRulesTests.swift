import XCTest
import Foundation
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowBookRules

/// The document core as the rules of a book on disk: an edit, Undo and Redo, and what the store asks the rules for.
final class SwiftBookRulesTests: XCTestCase {
    private var work = URL(fileURLWithPath: "/")
    private var folder: URL { work.appendingPathComponent("Book.imageflow", isDirectory: true) }

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-book-rules-" + UUID().uuidString, isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: work) }

    /// The book of the edit goldens, with its texts, as a folder.
    private func makeBook(withID: Bool = true) throws -> SwiftBookRules { SwiftBookRules(template: try writeBook(withID: withID)) }
    private func writeBook(withID: Bool = true) throws -> DefaultFormatDeclarations {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits/everything/book.json")
        let golden = try XCTUnwrap(JSONParser.parse(Data(contentsOf: fixture)).object)
        let project = try XCTUnwrap(JSONParser.parse(golden.string("project") ?? "").object)
        if !withID { project["bookId"] = nil }
        let book = try XCTUnwrap(LegacyConversion.files(project: JSONText.file(project), photos: Array((golden.string("photos") ?? "").utf8)))
        var files: [String: Data] = ["project.json": Data(book.project), "photos.json": Data(book.photos), "template/index.tsx": Data("export default {};\n".utf8)]
        for (_, path) in project.object("texts")?.entries ?? [] { if let path = path.string { files[path] = Data("A text.\n".utf8) } }
        for (path, bytes) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        return try Self.declarations(try XCTUnwrap(golden.object("template")))
    }
    private func template() throws -> JObject {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits/everything/book.json")
        return try XCTUnwrap(JSONParser.parse(Data(contentsOf: fixture)).object?.object("template"))
    }
    /// Not as a page reports it: the goldens' template declares a list with a default it does not accept itself, which no page may.
    private static func declarations(_ template: JObject) throws -> DefaultFormatDeclarations {
        try DefaultFormatDeclarations(Template(json: JSONText.compact(.record(Record(template)))), defaultFormatID: "square")
    }
    /// As the page answers.
    private static func reported(_ template: JObject, defaultFormat: String) -> [UInt8] {
        Array("{\"info\":".utf8) + JSONText.compact(.record(Record(template))) + Array(",\"defaultFormatId\":\"\(defaultFormat)\"}".utf8)
    }
    private func open(_ rules: any BookRules, saving: BookSaving = BookSaving()) async throws -> BookSession {
        try await BookSession.open(folder, locations: BookLocations(books: work.appendingPathComponent("state", isDirectory: true)), rules: rules, outsideChanges: .watched, saving: saving)
    }
    private func apply(_ session: BookSession, _ operations: String, label: String? = nil) async throws -> BookCommit {
        return try await session.apply(BookEdit(.operations(Self.operations(operations)), label: label), basedOn: await session.current.snapshot.revision)
    }

    private static func operations(_ json: String) throws -> [Record] { try XCTUnwrap(JSONParser.parse("[" + json + "]").array).items.map { Record(try XCTUnwrap($0.object)) } }
    /// What only the rules of a test understand, in the place of a text's contents.
    private func send(_ words: String, _ session: BookSession) async throws -> BookCommit {
        try await session.apply(BookEdit(.text(Self.words, contents: ExactString(words))), basedOn: await session.current.snapshot.revision)
    }
    fileprivate static let words: ExactString = "words of a test"

    private let count = #"{"op":"set_parameter","scope":"spread","spread":"every","key":"count","value":7}"#
    private let move = #"{"op":"move_spread","spread":"every","after":"pages"}"#

    /// Where a source is on the disk is no matter of Undo: the edit before it is what Undo takes back.
    func testALocatedSourceIsNoStepOfUndo() async throws {
        let rules = try makeBook(), session = try await open(rules), start = await session.current
        _ = try await apply(session, count, label: "Count")
        let id = try XCTUnwrap(try XCTUnwrap(JSONParser.parse(start.snapshot.photos).object).entries.first?.0)
        _ = try await apply(session, #"{"op":"relocate_sources","sources":[{"kind":"photo","id":""# + id + #"","path":"/elsewhere/a.jpg"}]}"#, label: "Locate source")
        var now = await session.current
        XCTAssertEqual(now.history.undo, "Count")
        XCTAssertTrue(String(decoding: now.snapshot.photos, as: UTF8.self).contains("\"name\": \"a.jpg\""))
        _ = try await session.undo()
        now = await session.current
        XCTAssertEqual(now.snapshot.project, start.snapshot.project)
        XCTAssertTrue(String(decoding: now.snapshot.photos, as: UTF8.self).contains("\"name\": \"a.jpg\""))
        await session.close()
    }

    /// Its file goes with it in the same save, and Undo of the edit before it leaves the name.
    func testATextWithAnotherNameTakesItsFileAlong() async throws {
        let rules = try makeBook(), session = try await open(rules), start = await session.current.snapshot
        let texts = try XCTUnwrap(JSONParser.parse(start.project).object?.object("texts")).entries
        let (id, path) = try XCTUnwrap(texts.lazy.compactMap { entry in entry.value.string.map { (entry.key, $0) } }.first), contents = try XCTUnwrap(start.documents[path])
        func rename(_ to: String) -> String { #"{"op":"relocate_sources","sources":[{"kind":"text","id":""# + id + #"","path":""# + to + #""}]}"# }
        _ = try await apply(session, count, label: "Count")
        _ = try await apply(session, rename("texts/new name.md"), label: "Rename source")
        _ = try await session.undo()
        let now = await session.current
        XCTAssertEqual(now.snapshot.documents["texts/new name.md"], contents)
        XCTAssertNil(now.snapshot.documents[path])
        XCTAssertNil(now.history.undo)
        if let taken = texts.compactMap(\.value.string).first(where: { $0 != path }) {
            do { _ = try await apply(session, rename(taken), label: "Rename source"); XCTFail("taken") } catch {}
        }
        await session.close()
    }

    func testAnEditIsSavedTakenBackAndRepeated() async throws {
        let rules = try makeBook(), session = try await open(rules), start = await session.current.snapshot
        let edit = try await apply(session, count, label: "Count")
        XCTAssertEqual(edit.paths, ["project.json"])
        XCTAssertEqual(edit.report.affectedSpreads, ["every"])
        func counted(from old: BookSnapshot, to new: BookSnapshot) async throws -> Value? {
            let (before, after) = try await rules.books(old, new), change = LiveChange(from: before, to: after)
            XCTAssertEqual(change.spreads.map(\.id), ["every"])
            return after.sheet("every")?.record.value(at: ["params", "count"])
        }
        let made = try await counted(from: start, to: edit.snapshot)
        XCTAssertEqual(made, .number(7))
        try await session.save()
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("project.json")), edit.snapshot.project)

        _ = try await apply(session, move)
        let taken = try await session.undo()
        XCTAssertEqual(taken?.snapshot.documents, edit.snapshot.documents)
        let first = try await session.undo()
        XCTAssertEqual(first?.snapshot.documents, start.documents)
        // The store took these steps back itself, and what changed is found by comparing.
        let back = try await counted(from: edit.snapshot, to: XCTUnwrap(first).snapshot)
        XCTAssertEqual(back, .number(5))
        let again = try await session.redo()
        XCTAssertEqual(again?.snapshot.documents, edit.snapshot.documents)
        await session.close()
    }

    /// New spreads are named in the reply, for the page to select. They and another format go back and come again.
    /// The session gives up while the rules are in the middle of a batch: they stop before the next operation, nothing of the batch is in the book, and whoever comes next has them.
    func testAnEditThatIsGivenUpEndsBetweenItsOperationsAndLeavesNothing() async throws {
        let begun = RulesCall<Void>(), goOn = DispatchSemaphore(value: 0), isUp = RulesCall<Void>(), drawn = Counter(), limits = Counter()
        // Each new spread draws an id. The first is held there, and with it the actor.
        let rules = SwiftBookRules(template: try writeBook(), random: RandomBytes { count in
            if drawn.next() == 1 {
                begun.end(.success(()))
                _ = goOn.wait(timeout: .now() + 30)
            }
            return (0..<count).map { _ in .random(in: 0...255) }
        })
        var saving = BookSaving.onRequest
        // The first limit is that of opening the book, the second that of the batch.
        saving.rulesTimer = { seconds in
            let isOfBatch = limits.next() == 2
            return { if isOfBatch { try await isUp.answer() } else { try await Task.sleep(for: .seconds(seconds)) } }
        }
        let session = try await open(rules, saving: saving), start = await session.current.snapshot
        let insert = #"{"op":"insert_spread","definition":"panorama","after":"every"}"#
        func edit(_ operations: String...) -> Task<BookCommit, Error> {
            Task { try await session.apply(BookEdit(.operations(Self.operations(operations.joined(separator: ",")))), basedOn: start.revision) }
        }
        let batch = edit(insert, insert, insert)
        try await begun.answer()
        isUp.end(.success(()))
        do { _ = try await batch.value; XCTFail("committed") } catch { XCTAssertEqual(error as? BookError, .rulesSilent) }
        // Both wait for the actor. One is given up there, and does nothing when its turn comes.
        let unwanted = Task { try await rules.apply(BookEdit(.operations(Self.operations(insert))), to: start, context: RulesContext()) }
        let next = edit(count)
        unwanted.cancel()
        goOn.signal()
        do { _ = try await unwanted.value; XCTFail("carried out") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let made = try await next.value
        XCTAssertEqual(drawn.count, 1, "an operation was carried out for nobody")
        func spreads(_ book: BookSnapshot) throws -> [String] { try JSONParser.parse(book.project).object?.array("spreads")?.items.compactMap { $0.object?.string("id") } ?? [] }
        XCTAssertEqual(made.before.documents, start.documents)
        XCTAssertEqual(try spreads(made.snapshot), try spreads(start))
        await session.abandon()
    }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func next() -> Int { lock.withLock { value += 1; return value } }
    }

    func testNewSpreadsAndAnotherFormat() async throws {
        let session = try await open(makeBook()), start = await session.current.snapshot
        let edit = try await apply(session, #"{"op":"select_format","format":"landscape"},{"op":"insert_spread","definition":"panorama","after":"every","ref":"new"},{"op":"insert_spread","definition":"panorama","after":"$new"}"#)
        let project = try JSONParser.parse(edit.snapshot.project).object, spreads = project?.array("spreads")?.items.compactMap { $0.object?.string("id") } ?? []
        XCTAssertEqual(project?.string("format"), "landscape")
        XCTAssertEqual(spreads.count, (try JSONParser.parse(start.project).object?.array("spreads")?.items.count ?? 0) + 2)
        XCTAssertEqual(edit.report.references.map(\.name), ["new"])
        XCTAssertEqual(spreads.drop { $0 != "every" }.dropFirst().first, edit.report.references.first?.spread)
        // The next edit is judged by the new format, which has no cover.
        do {
            _ = try await apply(session, #"{"op":"switch_layout","cover":true,"definition":"cover"}"#)
            XCTFail("a cover in a format without one")
        } catch { XCTAssertTrue("\(error) \(error.localizedDescription)".contains("The active format has no exterior cover."), "\(error)") }
        let back = try await session.undo(), again = try await session.redo()
        XCTAssertEqual(back?.snapshot.documents, start.documents)
        XCTAssertEqual(again?.snapshot.documents, edit.snapshot.documents)
        await session.close()
    }

    func testARefusedCommandSaysWhyAndLeavesTheBook() async throws {
        let session = try await open(makeBook()), before = await session.current
        do {
            _ = try await apply(session, count + #",{"op":"move_spread","spread":"nowhere","after":null}"#)
            XCTFail("the batch was carried out")
        } catch { XCTAssertTrue("\(error) \(error.localizedDescription)".contains("Spread nowhere does not exist."), "\(error)") }
        let after = await session.current
        XCTAssertEqual(after.snapshot.documents, before.snapshot.documents)
        XCTAssertEqual(after.history, before.history)
        await session.close()
    }

    /// Steps the store leaves to the rules: photos and texts that were added since stay listed, moved ones stay where they are.
    func testAStepOnABookThatMovedOn() async throws {
        let rules = try makeBook(), session = try await open(Adding(rules: rules)), photo = #"{"added":{"path":"photos/added.jpg"}}"#
        _ = try await apply(session, count)
        _ = try await send(photo, session)
        let imported = await session.current.snapshot
        XCTAssertNotNil(try JSONParser.parse(imported.photos).object?["added"])
        let back = try await session.undo(), manifest = try XCTUnwrap(back?.snapshot)
        XCTAssertNotNil(try JSONParser.parse(manifest.photos).object?["added"], "the photo stays listed")
        let opened = try await session.revert(to: .opened), project = try XCTUnwrap(opened?.snapshot.project)
        XCTAssertNotNil(try JSONParser.parse(XCTUnwrap(opened?.snapshot.photos)).object?["added"])
        let spreads = try JSONParser.parse(project).object?.array("spreads")?.items.compactMap(\.object) ?? []
        XCTAssertEqual(spreads.first { $0.string("id") == "every" }?.object("params")?.number("count"), 5)
        await session.close()
    }
    /// A photo that a step took out goes again when the step is repeated, although the book moved on; one added since stays.
    func testARemovalThatIsRepeatedOnABookThatMovedOn() async throws {
        let session = try await open(Listing(rules: try makeBook())), start = await session.current.snapshot
        func send(_ command: String) async throws { _ = try await self.send(command, session) }
        func listed(_ snapshot: BookSnapshot?) throws -> [String] { try XCTUnwrap(JSONParser.parse(XCTUnwrap(snapshot).photos).object).keys.sorted() }
        let photos = try listed(start), photo = try XCTUnwrap(photos.first)
        try await send("remove " + photo)
        try await send("add since")
        let back = try await session.undo(), again = try await session.redo(), last = try await session.undo()
        XCTAssertEqual(try listed(back?.snapshot), (photos + ["since"]).sorted())
        XCTAssertEqual(try listed(again?.snapshot), (photos.dropFirst() + ["since"]).sorted())
        XCTAssertEqual(try listed(last?.snapshot), (photos + ["since"]).sorted())
        await session.close()
    }
    /// Photos of a library have no copy in the folder, so Undo of their import takes them off the list, and a book as it was opened has none of them.
    func testAnImportFromALibraryIsTakenBack() async throws {
        let session = try await open(Listing(rules: try makeBook())), start = await session.current.snapshot
        func listed(_ snapshot: BookSnapshot?) throws -> Set<String> { Set(try XCTUnwrap(JSONParser.parse(XCTUnwrap(snapshot).photos).object).keys) }
        let photos = try listed(start)
        let add = #"{"op":"add_sources","kind":"photo","sources":[{"photos":{"cloud":"CLOUD-0001:001:x"}},{"lightroom":{"catalog":"C0FFEE00-0000-4000-8000-000000000001","uuid":"6A0D2D52-0D4E-4B1E-9B9B-000000000001"}}]}"#
        let imported = try await apply(session, add, label: "Import assets"), now = try listed(imported.snapshot)
        XCTAssertEqual(now.count, photos.count + 2)
        let back = try await session.undo(), again = try await session.redo()
        XCTAssertEqual(back?.snapshot.photos, start.photos)
        XCTAssertEqual(again?.snapshot.photos, imported.snapshot.photos)
        // A file that came since, which is no step, stays.
        _ = try await send("add added", session)
        let later = try await session.undo(), last = try await session.redo()
        XCTAssertEqual(try listed(later?.snapshot), photos.union(["added"]))
        XCTAssertEqual(try listed(last?.snapshot), now.union(["added"]))
        await session.close()
    }
    /// The core's rules with what changes the list of photos: `remove <id>`, and `add <id>`, which is no step.
    private struct Listing: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
        func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            guard let command = edit.words else { return try await rules.apply(edit, to: book, context: context) }
            let words = command.split(separator: " ").map { String($0) }, photos = try XCTUnwrap(JSONParser.parse(book.photos).object)
            photos[words[1]] = words[0] == "add" ? .record([("path", .string("photos/" + words[1] + ".jpg"))]) : nil
            return BookChange(edits: ["photos.json": .write(Data(JSONText.file(photos)))], label: "Photos", undoable: words[0] == "remove")
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }

    /// A text that moved since a step wrote it: the step's content goes to where the text is now, and the old place, which the
    /// book no longer lists, stays empty.
    func testAStepOnATextThatMovedSince() async throws {
        let session = try await open(Texts(rules: try makeBook())), start = await session.current.snapshot
        let place = try XCTUnwrap(try Self.texts(start).first { $0.path.hasPrefix("texts/") }), old = Data("A text.\n".utf8), new = Data("Edited.\n".utf8)
        func send(_ command: String) async throws { _ = try await self.send(command, session) }
        func check(_ snapshot: BookSnapshot?, _ expected: Data, _ what: String) throws {
            let snapshot = try XCTUnwrap(snapshot, what)
            XCTAssertEqual(snapshot.documents["texts/moved.md"], expected, what)
            let listed = Set(try Self.texts(snapshot).map(\.path))
            XCTAssertEqual(snapshot.documents.keys.filter { $0.hasPrefix("texts/") && !listed.contains($0) }, [], what)
        }
        try await send("write " + place.path + " Edited.")
        try await send("move " + place.id + " texts/moved.md")
        try check(await session.current.snapshot, new, "moved")
        try check(try await session.undo()?.snapshot, old, "undone where it is now")
        try check(try await session.redo()?.snapshot, new, "repeated there")
        try check(try await session.revert(to: .opened)?.snapshot, old, "as it was opened")
        try await session.save()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(place.path).path))
        await session.close()
    }
    private static func texts(_ snapshot: BookSnapshot) throws -> [(id: String, path: String)] {
        (try JSONParser.parse(snapshot.project).object?.object("texts")?.entries ?? []).compactMap { id, text in (text.string ?? text.object?.string("path")).map { (id, $0) } }
    }
    /// The core's rules with edits of texts, which the core has no commands for: `write <path> <words>`, and as changes that
    /// are no steps `rewrite <path> <words>` and `move <id> <path>`.
    private struct Texts: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
        func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            let words = (edit.words ?? "").split(separator: " ", maxSplits: 2).map { String($0) }
            guard words[0] == "move" else { return BookChange(edits: [words[1]: .write(Data((words[2] + "\n").utf8))], label: "Text", undoable: words[0] == "write") }
            let project = try XCTUnwrap(JSONParser.parse(book.project).object), texts = try XCTUnwrap(project.object("texts")), text = try XCTUnwrap(texts[words[1]])
            let path = try XCTUnwrap(text.string ?? text.object?.string("path"))
            if let place = text.object { place["path"] = .string(words[2]) } else { texts[words[1]] = .string(words[2]) }
            return BookChange(edits: ["project.json": .write(Data(JSONText.file(project))), path: .remove, words[2]: .write(try XCTUnwrap(book.documents[path]))], label: "Move", undoable: false)
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }

    // MARK: What the rules are given

    /// What the page of a template answers is not to be trusted.
    func testWhatAPageReportsIsChecked() throws {
        func fault(_ answer: [UInt8]) throws -> TemplateDeclarationFault {
            do { _ = try DefaultFormatDeclarations(reported: answer) } catch { return try XCTUnwrap(error as? TemplateDeclarationFault, "\(error)") }
            throw TemplateDeclarationFault(message: "nothing was refused")
        }
        func fault(_ answer: String) throws -> TemplateDeclarationFault { try fault(Array(answer.utf8)) }
        let named = try fault(#"{"error":"This template needs a later ImageFlow.","issues":[{"path":"contract","message":"This template needs a later ImageFlow."},{"path":5}]}"#)
        XCTAssertEqual(named.localizedDescription, "Template → contract: This template needs a later ImageFlow.")
        XCTAssertEqual(named.issues, [.init(path: "contract", message: "This template needs a later ImageFlow.")])
        // One that says the place itself.
        let placed = try fault(#"{"error":"Template → version: Too short","issues":[{"path":"version","message":"Too short"},{"path":"label","message":"No text"}]}"#)
        XCTAssertEqual(placed.localizedDescription, "Template → version: Too short")
        XCTAssertEqual(placed.issues.map(\.path), ["version", "label"])
        XCTAssertEqual(try fault(#"{"error":"maps is not defined"}"#), TemplateDeclarationFault(message: "maps is not defined"))
        XCTAssertEqual(try fault("{\"error\":\"\(String(repeating: "x", count: 9000))\"}").message.count, 2000)
        for nothing in ["{}", "[]", "null", #"{"info":{}}"#, #"{"error":5}"#] { XCTAssertEqual(try fault(nothing).message, "The template did not load.", nothing) }
        XCTAssertFalse(try fault("{").message.isEmpty)
        XCTAssertThrowsError(try DefaultFormatDeclarations(reported: Array(String(repeating: "[", count: 100_000).utf8)))

        let changed = try template()
        changed["version"] = .number(5)
        let checked = try fault(Self.reported(changed, defaultFormat: "square"))
        XCTAssertEqual(checked.issues.map(\.path), ["version"])
        XCTAssertTrue(checked.message.hasPrefix("Template → version: "), checked.message)
        let hidden = Array(#"{"info":{"spreads":{"__proto__":{}}},"defaultFormatId":"square"}"#.utf8)
        XCTAssertEqual(try fault(hidden).issues.map(\.message), ["The template reported an invalid name."])
    }
    /// A book that chose another format than the default one, and goes back to none: it is judged by the default format again. The
    /// template's square format, the default, has a cover, and landscape has none.
    func testABookThatChoseAnotherFormatGoesBackToTheDefault() async throws {
        let declarations = try writeBook(), rules = SwiftBookRules(template: declarations), session = try await open(rules)
        let cover = #"{"op":"switch_layout","cover":true,"definition":"wrapPhoto"}"#, format = #"{"op":"select_format","format":"landscape"}"#
        _ = try await apply(session, format)
        // As after an edit of the template: the declarations are read again while the book has the other format.
        await rules.use(template: declarations)
        do { _ = try await apply(session, cover); XCTFail("a cover in a format without one") } catch { XCTAssertEqual((error as? CommandError)?.code, "COVER_UNAVAILABLE", "\(error)") }
        _ = try await session.undo()
        _ = try await apply(session, cover)
        try await session.save()
        await session.close()

        // Opened in the other format, with rules that ask for the declarations.
        let file = folder.appendingPathComponent("project.json"), project = try XCTUnwrap(JSONParser.parse(Data(contentsOf: file)).object)
        project["format"] = .string("landscape")
        try Data(JSONText.file(project)).write(to: file)
        let source = Source(declarations: declarations), again = try await open(SwiftBookRules(template: source))
        do { _ = try await apply(again, cover); XCTFail("a cover in a format without one") } catch { XCTAssertEqual((error as? CommandError)?.code, "COVER_UNAVAILABLE", "\(error)") }
        _ = try await apply(again, count)
        let place = await again.current.snapshot.folder
        XCTAssertEqual(source.asked, [place], "asked once, for the folder of the book")
        await again.close()
    }
    /// Without declarations the book opens, takes in what another program changes and refuses edits; each asks the source again.
    func testASourceOfDeclarationsThatFails() async throws {
        let source = Source(declarations: try writeBook()), rules = SwiftBookRules(template: source)
        source.fails = true
        let session = try await open(rules)
        do { _ = try await apply(session, count); XCTFail("edited without a template") } catch {
            guard case .unreadable(reason: nil, _)? = error as? TemplateDeclarationsError else { return XCTFail("\(error)") }
        }
        let file = folder.appendingPathComponent("project.json"), good = try Data(contentsOf: file), project = try XCTUnwrap(JSONParser.parse(good).object)
        project["title"] = .string("Theirs")
        try Data(JSONText.file(project)).write(to: file)
        await session.checkOutside()
        let taken = await session.current.snapshot.project
        XCTAssertEqual(try JSONParser.parse(taken).object?.string("title"), "Theirs")
        source.fails = false
        _ = try await apply(session, count)
        XCTAssertGreaterThanOrEqual(source.asked.count, 2)
        await session.close()

        // What is wrong with the book itself is still found.
        source.fails = true
        try Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"id\": \"every\"", with: "\"id\": \"pages\"").utf8).write(to: file)
        do { _ = try await open(SwiftBookRules(template: source)); XCTFail("two spreads have one ID") } catch { XCTAssertTrue("\(error) \(error.localizedDescription)".contains("Spread IDs must be unique."), "\(error)") }
    }
    private final class Source: TemplateDeclarationsSource, @unchecked Sendable {
        struct Failure: Error {}
        private let lock = NSLock(), declarations: DefaultFormatDeclarations
        private var folders: [URL] = [], isFailing = false
        init(declarations: DefaultFormatDeclarations) { self.declarations = declarations }
        var asked: [URL] { lock.withLock { folders } }
        var fails: Bool { get { lock.withLock { isFailing } } set { lock.withLock { isFailing = newValue } } }
        func defaultFormatDeclarations(for book: BookSnapshot) async throws -> DefaultFormatDeclarations {
            try lock.withLock {
                folders.append(book.folder)
                if isFailing { throw Failure() }
                return declarations
            }
        }
    }

    /// `replace_source` needs to know both originals. The box `hero` of the spread `every` has a crop.
    func testReplacingAPhotoNeedsItsOriginal() async throws {
        let session = try await open(makeBook()), start = await session.current.snapshot
        func box(_ snapshot: BookSnapshot) throws -> JObject? {
            try JSONParser.parse(snapshot.project).object?.array("spreads")?.items.compactMap(\.object).first { $0.string("id") == "every" }?.object("boxes")?.object("hero")
        }
        let old = try XCTUnwrap(box(start)?.string("photo")), new = try XCTUnwrap(JSONParser.parse(start.photos).object?.keys.first { $0 != old })
        let crops = try XCTUnwrap(box(start)?["crops"] ?? box(start)?["focus"], "the box has a crop")
        let command = BookEdit(.operations(try Self.operations(#"{"op":"replace_source","source":"\#(old)","with":"\#(new)"}"#)))
        func replace(_ originals: [ExactString: PhotoOriginal?]) async throws -> BookCommit {
            try await session.apply(command, basedOn: await session.current.snapshot.revision, context: RulesContext(originals: originals))
        }
        let wide = PhotoOriginal(width: 6000, height: 4000, caption: "Its own"), small = PhotoOriginal(width: 3000, height: 2000), tall = PhotoOriginal(width: 4000, height: 6000)
        for known: [ExactString: PhotoOriginal?] in [[:], [ExactString(old): wide], [ExactString(new): small]] {
            do { _ = try await replace(known); XCTFail("replaced without knowing the photos") } catch { XCTAssertEqual((error as? CommandError)?.code, "ORIGINALS_UNKNOWN", "\(error)") }
        }
        let untouched = await session.current.snapshot
        XCTAssertEqual(untouched.documents, start.documents)
        // With itself, which changes nothing: as in TypeScript nobody asks for its size.
        let itself = try await apply(session, #"{"op":"replace_source","source":"\#(old)","with":"\#(old)"}"#)
        XCTAssertEqual(itself.paths, [])

        let kept = try box(try await replace([ExactString(old): wide, ExactString(new): small]).snapshot)
        XCTAssertEqual(kept?.string("photo"), new)
        XCTAssertEqual((kept?["crops"] ?? kept?["focus"]).map(Value.init), Value(crops))
        _ = try await session.undo()
        // Of another shape, or known to be out of reach.
        for other in [tall, nil] {
            let reset = try box(try await replace([ExactString(old): wide, ExactString(new): other]).snapshot)
            XCTAssertEqual(reset?.string("photo"), new)
            XCTAssertNil(reset?["crops"] ?? reset?["focus"])
            _ = try await session.undo()
        }
        do {
            _ = try await replace([ExactString(old): PhotoOriginal(width: 0, height: 1)])
            XCTFail("a photo without a width")
        } catch { XCTAssertEqual((error as? CommandError)?.code, "INVALID_FACTS", "\(error)") }
        await session.close()
    }

    /// Operations may be a page's or an agent's, whose word nobody takes: they are values here, and their form is checked all the same.
    func testTheFormOfOperationsIsChecked() async throws {
        let rules = try makeBook(), session = try await open(rules), book = await session.current.snapshot
        func outcome(_ operations: [Record]) async -> String {
            do { return "\(try await rules.apply(BookEdit(.operations(operations)), to: book, context: RulesContext()).report.messages.count)" } catch { return (error as? CommandError)?.code ?? "\(error)" }
        }
        func setting(_ value: Double) throws -> [Record] { try Self.operations(count).map { $0.setting(["key"], .text("free")).setting(["value"], .number(value)) } }
        let good = [await outcome(try Self.operations(count + "," + move)), await outcome(try setting(-0.0))]
        XCTAssertEqual(good, ["2", "1"])
        for bad in [[], [Record()], try Self.operations(move + #",{"op":"move_spread","spread":"every","after":null,"more":1}"#), try Self.operations(#"{"op":"set_title","title":7}"#), try setting(.nan), try setting(.infinity)] {
            let code = await outcome(bad)
            XCTAssertTrue(["INVALID_OPERATION", "INVALID_PARAMETER"].contains(code), "\(code) \(bad)")
        }
        await session.close()
    }

    /// A state is read once: whoever goes back to it, also to the book as it was opened, or changes a text beside it, has the same sheets.
    func testAStateOfTheBookIsReadOnce() async throws {
        let rules = try makeBook(), session = try await open(rules), opened = await session.current.snapshot
        func isSame(_ a: BookSnapshot?, _ b: BookSnapshot) async throws -> Bool {
            let (one, other) = try await rules.books(XCTUnwrap(a), b)
            return one.spreads.count == other.spreads.count && zip(one.spreads, other.spreads).allSatisfy { $0 === $1 }
        }
        let text = ExactString(try XCTUnwrap(try Self.texts(opened).first { $0.path.hasPrefix("texts/") }).id)
        let first = try await apply(session, count).snapshot, second = try await apply(session, move).snapshot
        let written = try await session.apply(BookEdit(.text(text, contents: "New")), basedOn: second.revision).snapshot
        var same = [try await isSame(written, second)]
        _ = try await session.undo()
        same.append(try await isSame(try await session.undo()?.snapshot, first))
        same.append(try await isSame(try await session.undo()?.snapshot, opened))
        same.append(try await isSame(try await session.redo()?.snapshot, first))
        XCTAssertEqual(same, [true, true, true, true])
        // The template was edited: it is read again, by the new declarations.
        let before = try await rules.loaded(first).spreads
        await rules.use(template: try Self.declarations(template()))
        let after = try await rules.loaded(first).spreads
        XCTAssertFalse(zip(before, after).contains { $0 === $1 })
        await session.close()
    }

    /// The core's rules with an import, which the core has no command for yet: what ends `photos.json`, as text.
    private struct Adding: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func conversion(of book: BookSnapshot) async throws -> BookConversion? { nil }
        func apply(_ edit: BookEdit, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            guard let photo = edit.words else { return try await rules.apply(edit, to: book, context: context) }
            let photos = try XCTUnwrap(JSONParser.parse(book.photos).object), added = try XCTUnwrap(JSONParser.parse(photo).object)
            for (id, photo) in added.entries { photos[id] = photo }
            return BookChange(edits: ["photos.json": .write(Data(JSONText.file(photos)))], label: "Import")
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }
}

private extension BookEdit {
    /// What only the rules of a test understand (`send`); nil for an edit of the core's.
    var words: String? { if case .text(SwiftBookRulesTests.words, let contents) = change { contents.text } else { nil } }
}
