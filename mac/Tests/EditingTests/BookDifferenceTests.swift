import XCTest
import Foundation
import ImageFlowBookCore
import ImageFlowEditing

final class BookDifferenceTests: EditingTestCase {
    func testWhatTheWindowDrawsAgain() async throws {
        let book = try await open(EditGolden("everything")), books = book.queue.follow()
        let first = try await books.book()
        _ = await book.ask(.setParameter(ParameterAddress(sheet: "every", key: "count"), to: .number(7)))
        let second = try await books.book()
        let parameter = await book.queue.difference(from: first, to: second)
        let one = try XCTUnwrap(parameter), change = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(one.change.utf8)) as? [String: Any])
        XCTAssertEqual((change["spreads"] as? [[String: Any]])?.map { $0["id"] as? String }, ["every"])
        XCTAssertTrue(try XCTUnwrap(one.sheets).contains("every"))
        XCTAssertLessThan(try XCTUnwrap(one.sheets).count, try Self.sheets(second).count, "not the whole book")

        // A title may be printed anywhere.
        _ = await book.ask(EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string("Another"))]))))
        let third = try await books.book(), title = await book.queue.difference(from: second, to: third)
        XCTAssertNil(try XCTUnwrap(title).sheets)

        // Every sheet between the two places has other page numbers.
        let ids = try Self.sheets(third)
        _ = await book.ask(.moveSpread(ExactString(ids[1]), after: ExactString(ids[2])))
        let fourth = try await books.book(), move = await book.queue.difference(from: third, to: fourth)
        XCTAssertTrue(try XCTUnwrap(XCTUnwrap(move).sheets).isSuperset(of: ids[1...2]))
        await book.session.abandon()
    }

    /// The follower gets the latest book only. A panel that was told of the one before may have read one that came after it, as when the user does something else right after Undo.
    func testASheetThatIsAsItWasButWasAnotherInBetween() async throws {
        let book = try await open(EditGolden("everything")), books = book.queue.follow(), count = ParameterAddress(sheet: "every", key: "count")
        _ = try await books.book()
        _ = await book.ask(.setParameter(count, to: .number(7)))
        let first = try await books.book()
        _ = await book.ask(.undo)
        _ = await book.ask(.setParameter(count, to: .number(7)))
        let last = try await books.book(), there = await book.queue.difference(from: first, to: last)
        XCTAssertEqual([first.number, last.number], [2, 4])
        XCTAssertEqual(last.project, first.project)
        XCTAssertEqual(there?.sheets?.contains("every"), true)
        XCTAssertEqual(there?.concernsSources, false)
        // The page has shown neither.
        let change = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(there).change.utf8)) as? [String: Any])
        XCTAssertEqual((change["spreads"] as? [Any])?.count ?? 0, 0)
        // With too many in between it is not known.
        for number in 0..<24 { _ = await book.ask(.setParameter(count, to: .number(number.isMultiple(of: 2) ? 3 : 4))) }
        let late = try await books.book(), all = await book.queue.difference(from: last, to: late)
        XCTAssertTrue(late.needsReload)
        XCTAssertNotNil(all)
        XCTAssertNil(all?.sheets)
        await book.session.abandon()
    }

    /// A new photo has to be read, but no sheet shows it yet.
    func testAnImportDrawsNoSheetAgain() async throws {
        let book = try await open(EditGolden("everything")), books = book.queue.follow(), start = try await books.book()
        let photos: [LibraryPhoto] = [.photos(cloud: "CLOUD-0001:001:x", local: "LOCAL-1/L0/001", name: "one.HEIC"), .lightroom(catalog: "C0FFEE00-0000-4000-8000-000000000001", uuid: "6A0D2D52-0D4E-4B1E-9B9B-000000000001", name: nil)]
        let outcome = await book.ask(.addPhotos(photos), label: "Import assets")
        XCTAssertEqual(outcome.edit?.messages, ["Imported 2 photos."])
        XCTAssertEqual(outcome.edit?.history.undo, "Import assets")
        let imported = try await books.book(), there = await book.queue.difference(from: start, to: imported)
        XCTAssertTrue(imported.needsReload)
        XCTAssertEqual(there?.sheets, [])
        XCTAssertEqual(there?.concernsSources, true)
        guard case .unchanged(_, _, let messages) = await book.ask(.addPhotos(photos)) else { return XCTFail("they are in the book") }
        XCTAssertEqual(messages, ["2 files are already in this book; nothing new to import."])
        _ = await book.ask(.undo)
        let back = try await books.book(), away = await book.queue.difference(from: imported, to: back)
        XCTAssertEqual(back.photos, start.photos)
        XCTAssertEqual(away?.sheets, [])
        await book.session.abandon()
    }

    /// Another program lists a photo that a sheet names already.
    func testAPhotoThatASheetNamedBeforeItCame() async throws {
        let book = try await open(EditGolden("everything")) { TestRules(rules: $0) }, books = book.queue.follow()
        _ = try await books.book()
        func test(_ what: String) throws -> EditOperation { EditOperation(Record(try XCTUnwrap(JSONParser.parse(Data((#"{"op":"test","# + what + "}").utf8)).object))) }
        let hero = EditOperation(Record(JObject([("op", .string("assign_source")), ("spread", .string("title")), ("box", .string("hero")), ("kind", .string("photo")), ("source", .string("late"))])))
        // It comes, is placed and goes from the list without the sheet being told.
        _ = await book.ask(try test(#""photos":{"late":{"path":"photos/late.jpg"}}"#))
        let listed = try await books.book()
        let placed = await book.ask(hero)
        XCTAssertNotNil(placed.edit, "\(placed)")
        let shown = try await books.book(), there = await book.queue.difference(from: listed, to: shown)
        XCTAssertTrue(there?.sheets?.contains("title") == true)
        _ = await book.ask(try test(#""photos":{"late":null}"#))
        let gone = try await books.book()
        for (from, to) in [(shown, gone), (gone, shown)] {
            let difference = await book.queue.difference(from: from, to: to)
            XCTAssertEqual(difference?.sheets, ["title"])
        }
        await book.session.abandon()
    }

    /// The asset strip is asked for again only after an edit that may change what it says.
    func testWhichEditsConcernTheSources() async throws {
        let book = try await open(EditGolden("everything")), books = book.queue.follow()
        func crop(_ x: Double) -> EditOperation {
            EditOperation(Record(JObject([("op", .string("set_crop")), ("spread", .string("title")), ("box", .string("hero")), ("centerX", .number(x)), ("centerY", .number(0.5)), ("zoom", .number(1.5))])))
        }
        let caption = ParameterAddress(sheet: "every", key: "caption")
        let edits: [(String, EditOperation, Bool)] = [
            ("a number", .setParameter(ParameterAddress(sheet: "every", key: "count"), to: .number(7)), false),
            ("a text", .setParameter(caption, to: .text("Another one")), false),
            ("the id of a text", .setParameter(caption, to: .text("arrival")), true),
            ("no longer the id of a text", .setParameter(caption, to: .text("Another one")), true),
            ("a first crop", crop(0.25), false),
            ("another crop", crop(0.75), false),
            ("a layout", .switchLayout("coast", page: .left, to: "photo"), true),
            ("a title", EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string("Another"))]))), true),
            ("a move", .moveSpread("coast", after: "days"), true)
        ]
        var before = try await books.book()
        for (what, edit, concerns) in edits {
            _ = await book.ask(edit)
            let after = try await books.book()
            XCTAssertNotEqual(after.project, before.project, what)
            for (from, to, way) in [(before, after, what), (after, before, what + ", undone")] {
                let difference = await book.queue.difference(from: from, to: to)
                XCTAssertEqual(try XCTUnwrap(difference).concernsSources, concerns, way)
            }
            before = after
        }
        await book.session.abandon()
    }
    private static func sheets(_ book: FollowerBook) throws -> [String] {
        let project = try XCTUnwrap(JSONSerialization.jsonObject(with: book.project) as? [String: Any])
        return (project["spreads"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
}
