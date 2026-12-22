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
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("BookCoreTests/Fixtures/edits-everything.json")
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
