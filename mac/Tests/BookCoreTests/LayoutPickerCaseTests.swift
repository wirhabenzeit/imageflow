import XCTest
@testable import ImageFlowBookCore

/// The layout picker against the answers of the Node process of the first native versions, which is gone, asked for every sheet of the books in the repository and
/// of made-up ones, as they are and after edits. Nothing writes these files anew.
final class LayoutPickerCaseTests: XCTestCase {
    private static let names = ["starter", "released-starter", "calendar", "released-calendar", "typography", "released-typography", "field-notes", "spread-starter",
                                "everything", "families", "quirks", "single-sheets", "inside-covers", "single-pages", "sources"]

    private func sources(_ golden: Golden) throws -> LayoutTileSources {
        let files = try XCTUnwrap(golden.content.object("files"))
        func texts(_ key: String) -> [ExactString: String] { Dictionary(uniqueKeysWithValues: (files.object(key)?.entries ?? []).compactMap { id, text in text.string.map { (ExactString(id), $0) } }) }
        let photos = (files.object("photos")?.entries ?? []).map { id, json -> (ExactString, LayoutTileSources.Photo) in
            let photo = json.object, size = photo?.object("size")
            return (ExactString(id), .init(isReadable: photo?["isReadable"]?.bool == true, size: size.flatMap { size in size.number("width").flatMap { width in size.number("height").map { (width, $0) } } },
                                           revision: photo?.string("revision"), digest: photo?.string("digest"), state: photo?.string("state")))
        }
        return LayoutTileSources(folder: try XCTUnwrap(files.string("folder")), drawing: "drawing", templateHash: files.string("templateHash"), network: files.array("network")?.strings ?? [],
                                 photos: Dictionary(uniqueKeysWithValues: photos), texts: texts("texts"), files: texts("files"))
    }
    /// As the files have them.
    private func json(_ choices: [LayoutPicker.Choice]) -> [UInt8] {
        JSONText.compact(Value(.list(choices.map { .record([("id", .string($0.id)), ("label", .string($0.label)), ("allowed", .bool($0.isAllowed)), ("span", .string($0.span.rawValue)),
                                                            ("consequence", .string($0.consequence)), ("aspectRatio", .number($0.aspectRatio))]) })))
    }

    func testThePickerIsAsBefore() throws {
        for name in Self.names {
            let golden = try Golden.named("layout-picker/" + name), project = try golden.base("project"), photos = Array(try golden.text("photos").utf8), template = try golden.template()
            let sources = try sources(golden), pieces = try XCTUnwrap(golden.content.array("pieces")).strings.map { Array($0.utf8) }
            let books = try golden.items("states").map { try LiveBook(project: project.apply($0.object?["project"]), photos: photos, template: template) }
            for (state, book) in zip(golden.items("states"), books) {
                // The sheets there are, the cover among them only where the files list it.
                let listed = ([coverID] + book.spreads.map(\.id)).filter { book.listedSheet($0) != nil }
                XCTAssertEqual(listed, texts(state.object?["sheets"]), name)
            }
            func piece(_ json: JSON?) throws -> [UInt8] { pieces[Int(try XCTUnwrap(json?.number))] }
            // A book is asked again after every edit, and most answers are ones it gave before.
            var sample = CaseSample()
            golden.replay("pickers", sample.of(golden) { ["\($0.number("choices") ?? -1)", "\($0.string("asked") ?? "")"] }, of: "layout-picker") { item in
                let item = try XCTUnwrap(item.object), sheet = ExactString(try XCTUnwrap(item.string("sheet"))), book = books[Int(try XCTUnwrap(item.number("state")))]
                let picker = try XCTUnwrap(book.layoutPicker(for: sheet, page: item.string("asked").flatMap(PageSide.init)))
                if picker.sheet != sheet || picker.page?.rawValue != item.string("page") { return "\(sheet): page \(String(describing: picker.page))" }
                if picker.current.map(ExactString.init) != item.string("current").map(ExactString.init) { return "\(sheet): current \(String(describing: picker.current))" }
                let choices = json(picker.choices), expected = try piece(item["choices"])
                return choices == expected ? nil : "\(sheet): " + difference(choices, expected)
            }
            golden.replay("tile keys", golden.items("keys"), of: "layout-picker") { item in
                let item = try XCTUnwrap(item.object), sheet = ExactString(try XCTUnwrap(item.string("sheet"))), book = books[Int(try XCTUnwrap(item.number("state")))]
                let key = Array(try XCTUnwrap(book.layoutTileKey(for: sheet, sources: sources)).utf8)
                var expected = [UInt8(ascii: "[")]
                for (n, part) in try XCTUnwrap(item.array("key")).items.enumerated() { if n > 0 { expected.append(UInt8(ascii: ",")) }; expected += try piece(part) }
                expected.append(UInt8(ascii: "]"))
                return key == expected ? nil : "\(sheet): " + difference(key, expected)
            }
        }
    }

    func testASheetTheBookDoesNotHaveHasNoPicker() throws {
        let golden = try Golden.named("layout-picker/starter"), book = try LiveBook(project: Array(golden.text("project").utf8), photos: Array(golden.text("photos").utf8), template: golden.template())
        XCTAssertNil(book.layoutPicker(for: "nowhere"))
        XCTAssertNil(book.layoutTileKey(for: "nowhere", sources: try sources(golden)))
    }

    /// Such a header has no form in JSON. The key is not TypeScript's then, but it has to change with the header all the same.
    func testAHeaderThatCannotBeReadStillChangesTheKey() throws {
        let golden = try Golden.named("layout-picker/sources"), book = try LiveBook(project: Array(golden.text("project").utf8), photos: Array(golden.text("photos").utf8), template: golden.template())
        func key(_ header: String, _ body: String = "Text") throws -> String? {
            var sources = try sources(golden)
            sources.texts["header0"] = "---\n" + header + "\n---\n" + body
            return book.layoutTileKey(for: "every", sources: sources)
        }
        XCTAssertEqual(try key("a: !!binary aGk="), try key("a: !!binary aGk=", "Another text"))
        XCTAssertNotEqual(try key("a: !!binary aGk="), try key("a: !!binary aG8="))
        XCTAssertNotEqual(try key("a: !!binary aGk="), try key("a: 1"))
    }
}
