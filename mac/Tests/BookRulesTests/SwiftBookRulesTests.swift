import XCTest
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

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
    private func makeBook(withID: Bool = true) throws -> SwiftBookRules {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits/everything/book.json")
        let golden = try XCTUnwrap(JSONParser.parse(Data(contentsOf: fixture)).object)
        let project = try XCTUnwrap(JSONParser.parse(golden.string("project") ?? "").object)
        if !withID { project["bookId"] = nil }
        var files: [String: Data] = ["project.json": Data(JSONText.file(project)), "photos.json": Data((golden.string("photos") ?? "").utf8), "template/index.tsx": Data("export default {};\n".utf8)]
        for (_, path) in project.object("texts")?.entries ?? [] { if let path = path.string { files[path] = Data("A text.\n".utf8) } }
        for (path, bytes) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: file)
        }
        return try SwiftBookRules(template: Data(JSONText.compact(Value(golden["template"] ?? .null))))
    }
    private func open(_ rules: any BookRules) async throws -> BookSession {
        try await BookSession.open(folder, locations: BookLocations(books: work.appendingPathComponent("state", isDirectory: true)), rules: rules)
    }
    private func apply(_ session: BookSession, _ operations: String, label: String? = nil) async throws -> BookCommit {
        let label = label.map { ",\"label\":\"" + $0 + "\"" } ?? ""
        return try await session.apply(Data(("{\"operations\":[" + operations + "]" + label + "}").utf8), basedOn: await session.current.snapshot.revision)
    }
    private func reply(_ data: Data?) throws -> JObject { try XCTUnwrap(JSONParser.parse(XCTUnwrap(data)).object) }

    private let count = #"{"op":"set_parameter","scope":"spread","spread":"every","key":"count","value":7}"#
    private let move = #"{"op":"move_spread","spread":"every","after":"pages"}"#

    func testAnEditIsSavedTakenBackAndRepeated() async throws {
        let rules = try makeBook(), session = try await open(rules), start = await session.current.snapshot
        let edit = try await apply(session, count, label: "Count")
        XCTAssertEqual(edit.paths, ["project.json"])
        let answer = try reply(edit.reply)
        XCTAssertEqual(answer.array("affectedSpreads")?.strings, ["every"])
        XCTAssertEqual(answer.object("change")?.array("spreads")?.items.first?.object?.object("state")?.object("params")?.number("count"), 7)
        try await session.save()
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("project.json")), edit.snapshot.project)

        _ = try await apply(session, move)
        let taken = try await session.undo()
        XCTAssertEqual(taken?.snapshot.documents, edit.snapshot.documents)
        let first = try await session.undo()
        XCTAssertEqual(first?.snapshot.documents, start.documents)
        // The store took these steps back itself; what changed for the page is asked of the rules.
        let back = try reply(await rules.change(from: edit.snapshot, to: start)).object("change")
        XCTAssertEqual(back?.array("spreads")?.items.first?.object?.object("state")?.object("params")?.number("count"), 5)
        let again = try await session.redo()
        XCTAssertEqual(again?.snapshot.documents, edit.snapshot.documents)
        await session.close()
    }

    /// New spreads are named in the reply, for the page to select. They and another format go back and come again.
    func testNewSpreadsAndAnotherFormat() async throws {
        let session = try await open(makeBook()), start = await session.current.snapshot
        let edit = try await apply(session, #"{"op":"select_format","format":"landscape"},{"op":"insert_spread","definition":"panorama","after":"every","ref":"new"},{"op":"insert_spread","definition":"panorama","after":"$new"}"#)
        let answer = try reply(edit.reply), created = answer.array("created")?.strings ?? []
        XCTAssertEqual(created.count, 2)
        XCTAssertEqual(answer.object("references")?.string("new"), created.first)
        XCTAssertEqual(answer.object("change")?.object("fields")?.string("format"), "landscape")
        let spreads = try JSONParser.parse(edit.snapshot.project).object?.array("spreads")?.items.compactMap { $0.object?.string("id") } ?? []
        XCTAssertEqual(spreads.drop { $0 != "every" }.dropFirst().prefix(2).map { $0 }, created)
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

    /// The first edit gives a book its ID, which is the store's and stays when the edit is taken back.
    func testABookWithoutAnID() async throws {
        let session = try await open(makeBook(withID: false)), id = await session.bookID
        let edit = try await apply(session, count)
        XCTAssertEqual(try JSONParser.parse(edit.snapshot.project).object?.string("bookId"), id)
        let back = try await session.undo()
        let project = try XCTUnwrap(back?.snapshot.project)
        XCTAssertEqual(try JSONParser.parse(project).object?.string("bookId"), id)
        let again = try await session.redo()
        XCTAssertEqual(again?.snapshot.documents, edit.snapshot.documents)
        _ = try await apply(session, move)
        await session.close()
    }

    func testABookThatIsNoneIsNotOpened() async throws {
        let rules = try makeBook(), file = folder.appendingPathComponent("project.json")
        let project = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"id\": \"every\"", with: "\"id\": \"pages\"")
        try project.write(to: file, atomically: true, encoding: .utf8)
        do { _ = try await open(rules); XCTFail("two spreads have one ID") } catch { XCTAssertTrue("\(error) \(error.localizedDescription)".contains("Spread IDs must be unique."), "\(error)") }
    }

    /// Steps the store leaves to the rules: photos and texts that were added since stay listed, moved ones stay where they are.
    func testAStepOnABookThatMovedOn() async throws {
        let rules = try makeBook(), session = try await open(Adding(rules: rules)), photo = #","added":{"path":"photos/added.jpg"}}"#
        _ = try await apply(session, count)
        _ = try await session.apply(Data(photo.utf8), basedOn: await session.current.snapshot.revision)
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
        func send(_ command: String) async throws { _ = try await session.apply(Data(command.utf8), basedOn: await session.current.snapshot.revision) }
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
    /// The core's rules with what changes the list of photos: `remove <id>`, and `add <id>`, which is no step.
    private struct Listing: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            let words = String(decoding: commands, as: UTF8.self).split(separator: " ").map { String($0) }, photos = try XCTUnwrap(JSONParser.parse(book.photos).object)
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
        func send(_ command: String) async throws { _ = try await session.apply(Data(command.utf8), basedOn: await session.current.snapshot.revision) }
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
    /// What the place holds now is not what the step left there: it is not written over, and nothing is written elsewhere.
    func testAStepLeavesATextItDoesNotKnow() async throws {
        let session = try await open(Texts(rules: try makeBook())), start = await session.current.snapshot
        let place = try XCTUnwrap(try Self.texts(start).first { $0.path.hasPrefix("texts/") })
        for command in ["write " + place.path + " Edited.", "move " + place.id + " texts/moved.md", "rewrite texts/moved.md Another."] {
            _ = try await session.apply(Data(command.utf8), basedOn: await session.current.snapshot.revision)
        }
        let before = await session.current.snapshot
        let back = try await session.undo()
        XCTAssertEqual(back?.snapshot.documents, before.documents)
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
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            let words = String(decoding: commands, as: UTF8.self).split(separator: " ", maxSplits: 2).map { String($0) }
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

    /// The core's rules with an import, which the core has no command for yet: what ends `photos.json`, as text.
    private struct Adding: BookRules {
        let rules: SwiftBookRules
        func validate(_ book: BookSnapshot) async throws { try await rules.validate(book) }
        func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            guard commands.first == UInt8(ascii: ",") else { return try await rules.apply(commands, to: book, context: context) }
            let photos = try XCTUnwrap(JSONParser.parse(book.photos).object), added = try XCTUnwrap(JSONParser.parse(Data("{".utf8) + commands.dropFirst()).object)
            for (id, photo) in added.entries { photos[id] = photo }
            return BookChange(edits: ["photos.json": .write(Data(JSONText.file(photos)))], label: "Import")
        }
        func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
            try await rules.replay(step, direction, on: book, context: context)
        }
    }
}
