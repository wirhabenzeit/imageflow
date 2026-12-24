import XCTest
@testable import ImageFlowBookCore

/// The list of sheets and the facts of a book, for every book of the repository and some made up, each in many states
/// (Generator/sheet-list.ts): as the document service answers.
final class SheetListTests: XCTestCase {
    private static let files = Result { try read() }
    private func goldens() throws -> [Golden] { try Self.files.get() }
    private static func read() throws -> [Golden] {
        let files = try FileManager.default.contentsOfDirectory(atPath: Golden.fixtures.appendingPathComponent("sheet-list").path).filter { $0.hasSuffix(".json") }.sorted()
        XCTAssertEqual(files.count, 14)
        return try files.map { try Golden.named("sheet-list/" + $0.dropLast(5)) }
    }
    private func template(_ golden: Golden) throws -> Template {
        guard let name = golden.content.string("template") else { return try golden.template() }
        let held = try Golden.named(name).content
        return try Template(XCTUnwrap(held["info"] ?? held["template"]))
    }

    func testEveryStateIsListedAsTheServiceDoes() throws {
        var flags: [String: Int] = [:], covers: Set<String> = []
        for golden in try goldens() {
            let template = try template(golden), base = try golden.base("project"), photos = Array(try golden.text("photos").utf8), menus = golden.items("menus")
            golden.replay("states", golden.items("cases"), of: "sheet-list") { item in
                let item = try XCTUnwrap(item.object), book = try LiveBook(project: base.apply(item["project"]), photos: photos, template: template)
                let list = book.sheetList, facts = book.facts, name = item.string("name") ?? ""
                func differ(_ made: JSON, _ expected: JSON?, _ what: String) -> String? {
                    JSON.equal(made, expected) ? nil : "\(name): \(what): \(shown(made))\nnot \(expected.map(shown) ?? "nothing")"
                }
                func text(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }

                let rows = item.array("rows")?.items ?? []
                if list.rows.count != rows.count { return "\(name): \(list.rows.count) rows, not \(rows.count)" }
                if book.sheetIDs != list.rows.map(\.id) { return name + ": the sheets are not those of the list" }
                for (row, expected) in zip(list.rows, rows) {
                    let expected = try XCTUnwrap(expected.array).items, a = row.actions
                    let can = [("movable", row.isMovable), ("swap", row.canSwapPages), ("add", a.add), ("duplicate", a.duplicate), ("delete", a.delete), ("up", a.up), ("down", a.down), ("start", a.start), ("end", a.end)].filter(\.1).map(\.0)
                    for flag in can { flags[flag, default: 0] += 1 }
                    let made: JSON = .list([.string(row.id.text), .string(row.pages), .string(row.name), .string(can.joined(separator: " ")), text(row.layout)])
                    if let problem = differ(made, .list(Array(expected.prefix(5))), "row") { return problem }
                    let menu = menus[Int(try XCTUnwrap(expected[5].number))]
                    if let problem = differ(.list(row.layoutChoices.map { .list([.string($0.id), .string($0.label)]) }), menu, "menu of " + row.id.text) { return problem }
                }
                let cover = list.listsCover ? "laid-out" : "none"
                covers.insert(cover + (list.coverLabel == nil ? "" : " with a label"))
                let above: JSON = .record([("title", .string(list.title)), ("pages", .number(Double(list.pageCount))), ("spreads", .number(Double(list.spreadCount))), ("cover", .string(cover)), ("coverLabel", text(list.coverLabel))])
                let format = facts.format.map { [("formatLabel", JSON.string($0.label)), ("sheetWidthMM", .number($0.sheetWidth)), ("sheetHeightMM", .number($0.sheetHeight))] } ?? []
                let whole: JSON = .record([("title", .string(facts.title)), ("hasCover", .bool(facts.hasCover))] + format)
                let sequence = book.context.template.format.pageSequence(book.spreads.map(\.footprint))
                return differ(above, item["book"], "book") ?? differ(whole, item["info"], "info") ?? differ(.list(sequence.entries.map { .string($0.text) }), item["pages"], "pages")
            }
        }
        // Each thing a sheet can do is possible somewhere, and not everywhere but for Delete.
        let all = try goldens().flatMap { $0.cases }.reduce(0) { $0 + ($1.array("rows")?.items.count ?? 0) }
        for flag in ["movable", "swap", "add", "duplicate", "delete", "up", "down", "start", "end"] { XCTAssertTrue((1..<all).contains(flags[flag] ?? 0), flag) }
        XCTAssertEqual(covers, ["laid-out with a label", "none", "none with a label"])
    }

    func testThePagesOfASheet() throws {
        for golden in try goldens() {
            let template = try template(golden)
            golden.replay("formats", golden.items("formats"), of: "sheet-list") { item in
                let item = try XCTUnwrap(item.object), format = try XCTUnwrap(template.printFormats[item.string("format") ?? ""])
                let made: JSON = .list(format.sheetPages.map { page in
                    .record([("side", .string(page.side?.rawValue ?? "page")), ("trimX", .number(page.trimX)), ("safeLeft", .number(page.safeLeft)), ("safeRight", .number(page.safeRight)),
                             ("bleedX", .number(page.bleedX)), ("bleedWidth", .number(page.bleedWidth))])
                })
                return JSON.equal(made, item["pages"]) ? nil : "\(shown(made))\nnot \(item["pages"].map(shown) ?? "nothing")"
            }
        }
    }

    /// The caller puts the names a template gives its sheets in the place of the labels.
    func testANameCanBeReplaced() throws {
        var list = try Golden.edits(of: "starter").open().sheetList
        let before = list
        list.rows[1].name = "May"
        XCTAssertNotEqual(list, before)
        XCTAssertEqual(list.rows.map(\.id), before.rows.map(\.id))
    }
}
