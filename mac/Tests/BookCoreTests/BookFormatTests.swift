import XCTest
@testable import ImageFlowBookCore

/// Book format 8 (docs/decisions/0019-book-format-8-source-locations.md): what an entry says of its source, how a book of formats 1 to 7 becomes one, and what is refused.
final class BookFormatTests: XCTestCase {
    private static let sections = [("photos", "photo"), ("texts", "markdown"), ("files", "file")]
    /// A book with one source.
    private func book(_ section: String, _ entry: JSON?, format: Int, extra: [(String, JSON)] = []) -> (project: [UInt8], photos: [UInt8]) {
        let list = JSON.record(entry.map { [("one", $0)] } ?? [])
        var members: [(String, JSON)] = [("schemaVersion", .number(Double(format))), ("title", .string("Any")), ("template", .record([("id", .string("any")), ("version", .string("1"))])),
                                         ("spreads", .list([]))] + extra
        if section != "photos" { members.append((section, list)) }
        return (JSONText.file(JObject(members)), section == "photos" ? JSONText.file(list.object!) : Array("{}".utf8))
    }
    private func entry(_ section: String, project: [UInt8], photos: [UInt8]) throws -> JSON? {
        try (section == "photos" ? JSONParser.parse(photos).object : JSONParser.parse(project).object?.object(section))?["one"]
    }

    func testEveryEntryAsItIsConverted() throws {
        let golden = try Golden.named("format8/entries")
        for (section, kind) in Self.sections {
            for item in golden.items(section).compactMap(\.object) {
                let what = section + ", " + (item.string("what") ?? ""), old = book(section, item["old"], format: 1), new = try XCTUnwrap(item["new"])
                let made = try XCTUnwrap(LegacyConversion.files(project: old.project, photos: old.photos), what)
                XCTAssertEqual(try entry(section, project: made.project, photos: made.photos).map(shown), shown(new), what)
                XCTAssertEqual(made.locations, LegacyLocations(paths: item.string("path").map { [kind + ":one": $0] } ?? [:], locals: item.string("local").map { ["one": $0] } ?? [:]), what)
                XCTAssertEqual(try BookSchema.load(project: old.project, photos: old.photos).locations, made.locations, what)
                XCTAssertNil(try LegacyConversion.files(project: made.project, photos: made.photos), "it has the format")
                XCTAssertEqual(try BookSchema.load(project: made.project, photos: made.photos).locations, LegacyLocations())
            }
        }
    }
    func testWhatIsNotTheFormatIsRefused() throws {
        let golden = try Golden.named("format8/refused")
        for (section, _) in Self.sections {
            for item in golden.items(section) {
                let book = book(section, item, format: 8)
                XCTAssertThrowsError(try BookSchema.load(project: book.project, photos: book.photos), section + " " + shown(item))
            }
        }
        for item in [#""a""#, #"{}"#, #"[1]"#, #"["page-3d"]"#] {
            let book = try book("photos", nil, format: 8, extra: [("requires", JSONParser.parse(item))])
            XCTAssertThrowsError(try BookSchema.load(project: book.project, photos: book.photos), item)
            XCTAssertEqual((try? LegacyConversion.files(project: book.project, photos: book.photos)) == nil, true)
        }
        let known = book("photos", nil, format: 8, extra: [("requires", .list([]))])
        XCTAssertNoThrow(try BookSchema.load(project: known.project, photos: known.photos))
        // Half of a book, as a checkout can leave it: the two files are of one format.
        let old = book("photos", try JSONParser.parse(#"{"path":"/a.jpg","linked":true}"#), format: 8)
        XCTAssertThrowsError(try BookSchema.load(project: old.project, photos: old.photos))
    }

    /// Books made by hand, or by another program, that formats 1 to 7 took: `linked` was read only where it is `true`, and `requires` was a member like any other.
    func testWhatTheOlderFormatsTookIsRead() throws {
        let own = [#"{"path":"texts/a.md","dialect":"obsidian"%}"#: #"{"path":"texts/a.md","dialect":"obsidian"}"#, #"{"path":"/a.md","dialect":"obsidian"%,"more":1}"#: #"{"linked":{"name":"a.md"},"dialect":"obsidian","more":1}"#]
        for (written, expected) in own {
            for linked in ["", #","linked":false"#, #","linked":null"#, #","linked":{}"#, #","linked":{"name":"b.md"}"#, #","linked":"yes""#, #","linked":1"#, #","linked":[true]"#] {
                let what = written.replacingOccurrences(of: "%", with: linked), old = book("texts", try JSONParser.parse(what), format: 6)
                let made = try XCTUnwrap(LegacyConversion.files(project: old.project, photos: old.photos), what)
                XCTAssertEqual(try entry("texts", project: made.project, photos: made.photos).map(shown), shown(try JSONParser.parse(expected)), what)
                XCTAssertNoThrow(try BookSchema.load(project: made.project, photos: made.photos), what)
            }
        }
        for value in ["[]", #"["page-3d"]"#, #""a""#, "null", #"{"a":1}"#, "true"] {
            let old = book("photos", nil, format: 1, extra: [("requires", try JSONParser.parse(value)), ("legacyRequires", .bool(true))])
            let made = try XCTUnwrap(LegacyConversion.files(project: old.project, photos: old.photos), value), project = try JSONParser.parse(made.project).object
            XCTAssertEqual([project?["requires"], project?["legacyRequires_"], project?["legacyRequires"]].map { $0.map(shown) }, [nil, shown(try JSONParser.parse(value)), "true"])
            XCTAssertNoThrow(try BookSchema.load(project: made.project, photos: made.photos), value)
        }
    }

    func testANameIsOneLineOfAtMost255Units() {
        XCTAssertEqual(SourceLocator.label(of: "/a/" + String(repeating: "x", count: 300))?.utf16.count, 255)
        // 👩‍👩‍👧 has eight units, and is left out as a whole.
        let family = "👩‍👩‍👧", name = String(repeating: "x", count: 250) + family
        XCTAssertEqual(SourceLocator.label(of: "/a/" + name), String(repeating: "x", count: 250))
        for path in ["/a/b.jpg", "/a/b.jpg/", "a\\b.jpg", "b.jpg"] { XCTAssertEqual(SourceLocator.label(of: path), "b.jpg") }
        XCTAssertNil(SourceLocator.label(of: "/"))
        XCTAssertNil(SourceLocator.label(of: ""))
    }

    /// Every sample book, also with a linked source of each kind: the same book after the conversion, with every key it had and no path of this Mac.
    func testTheSampleBooks() throws {
        let compat = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tests/compat/books").standardizedFileURL
        var books = try ["starter", "calendar", "typography"].map { name in
            (name, try Array(Data(contentsOf: compat.appendingPathComponent(name + "/project.json"))), try Array(Data(contentsOf: compat.appendingPathComponent(name + "/photos.json"))))
        }
        books += try Golden.books(.edits).map { ($0.book, Array(try $0.start.text("project").utf8), Array(try $0.start.text("photos").utf8)) }
        for (name, project, photos) in books {
            for isLinked in [false, true] {
                let old = try XCTUnwrap(JSONParser.parse(project).object), index = try XCTUnwrap(JSONParser.parse(photos).object), place = "/Users/anna/Secret folder/"
                if isLinked {
                    index["away"] = try JSONParser.parse(#"{"path":"\#(place)a.jpg","linked":true,"later":{"x":1}}"#)
                    for section in ["texts", "files"] {
                        let list = old.object(section) ?? JObject()
                        list["away"] = try JSONParser.parse(#"{"path":"\#(place)\#(section)","linked":true}"#)
                        old[section] = .object(list)
                    }
                    old["later"] = .record([("x", .number(1))])
                }
                let made = try XCTUnwrap(LegacyConversion.files(project: JSONText.file(old), photos: JSONText.file(index)), name)
                let text = String(decoding: made.project + made.photos, as: UTF8.self)
                XCTAssertFalse(text.contains("Secret folder"), name)
                XCTAssertFalse(text.contains(#""local""#), name)
                let new = try XCTUnwrap(JSONParser.parse(made.project).object), newIndex = try XCTUnwrap(JSONParser.parse(made.photos).object)
                XCTAssertEqual(new.number("schemaVersion"), 8, name)
                XCTAssertEqual(new.keys, old.keys, name)
                XCTAssertEqual(newIndex.keys, index.keys, name)
                for key in old.keys where !["schemaVersion", "texts", "files"].contains(key) { XCTAssertTrue(JSON.equal(old[key], new[key]), name + " " + key) }
                if isLinked {
                    XCTAssertEqual(newIndex["away"].map(shown), #"{"linked":{"name":"a.jpg"},"later":{"x":1}}"#, name)
                    XCTAssertEqual(Set(made.locations.paths.keys).isSuperset(of: ["photo:away", "markdown:away", "file:away"]), true, name)
                    XCTAssertEqual(made.locations.paths["file:away"], place + "files")
                }
                // The same again from the book in its new format, as it is saved.
                let live = try LiveBook.withoutTemplate(project: made.project, photos: made.photos), before = try LiveBook.withoutTemplate(project: JSONText.file(old), photos: JSONText.file(index))
                XCTAssertEqual(live.projectFile(), before.projectFile(), name)
                XCTAssertEqual(live.photosFile(), before.photosFile(), name)
            }
        }
    }

    /// What a newer version put beside the name stays when the source is located, copied from a panel or restored by Undo.
    func testUnknownMembersOfALinkedSourceStay() throws {
        let written = #"{"linked":{"name":"a.jpg","root":"Export"},"caption":"A"}"#
        let made = book("photos", try JSONParser.parse(written), format: 8), book = try LiveBook.withoutTemplate(project: made.project, photos: made.photos)
        XCTAssertEqual(try entry("photos", project: made.project, photos: book.photosFile()).map(shown), written)
        let located = try book.applying(try JSONParser.parse(#"[{"op":"relocate_sources","sources":[{"kind":"photo","id":"one","path":"/Users/anna/b.jpg"}]}]"#)).book
        XCTAssertEqual(try entry("photos", project: made.project, photos: located.photosFile()).map(shown), #"{"linked":{"name":"b.jpg","root":"Export"},"caption":"A"}"#)
        XCTAssertEqual(try entry("photos", project: made.project, photos: book.restored(over: located).photosFile()).map(shown), #"{"linked":{"name":"b.jpg","root":"Export"},"caption":"A"}"#)
        XCTAssertFalse(String(decoding: located.photosFile() + located.projectFile(), as: UTF8.self).contains("anna"))
    }
}
