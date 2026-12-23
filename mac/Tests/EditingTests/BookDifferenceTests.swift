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
