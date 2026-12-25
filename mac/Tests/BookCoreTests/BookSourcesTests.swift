import Foundation
import XCTest
@testable import ImageFlowBookCore

/// Which photos, texts and files a book has and where it uses them, as the strip lists them.
final class BookSourcesTests: XCTestCase {
    /// A sample book with other content in some places.
    private func book(_ name: String, _ change: (inout [String: Any]) -> Void = { _ in }) throws -> (project: [UInt8], photos: [UInt8], book: LiveBook) {
        let start = try Golden.edits(of: name).start
        var project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(start.text("project").utf8)) as? [String: Any])
        change(&project)
        let bytes = Array(try JSONSerialization.data(withJSONObject: project)), photos = Array(try start.text("photos").utf8)
        return (bytes, photos, try LiveBook(project: bytes, photos: photos, template: start.template(), id: "book"))
    }
    private func labels(_ list: [BookSources.Photo]) -> [String: String] { Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.use.label) }) }

    func testWhereAPhotoIsUsed() throws {
        let sources = try book("everything").book.sources(), photos = labels(sources.photos)
        XCTAssertEqual(photos["aurora"], "Pages 4–5, 6–7, 10–11, 14–15, 48–49")
        // The first sheet is one page, and the window counts it as the second, behind the cover.
        let sunset = try XCTUnwrap(sources.photos.first { $0.id == "sunset" })
        XCTAssertEqual(sunset.use.places.first, .init(sheet: 1, pages: "1"))
        XCTAssertEqual(sunset.use.places.map(\.label).prefix(2), ["Page 1", "Pages 8–9"])
        XCTAssertEqual([sunset.provider, sunset.path?.split(separator: "/").last.map(String.init), sunset.title], ["package", "sunset.jpg", "The peaks at sunset"])
        XCTAssertEqual(sources.texts.first { $0.id == "notebook" }?.use.label, "Pages 38–39")
        XCTAssertEqual([sources.bookID, sources.importMode], ["book", "copy"])
        XCTAssertEqual(sources.fileTypes, [".gpx", ".csv", ".json"])
        // Pages that are counted one by one.
        XCTAssertEqual(labels(try book("calendar").book.sources().photos)["island"], "Pages 1, 5, 12")
    }

    func testTheCoverAndWhatIsSetAside() throws {
        let sources = try book("everything") { project in
            var cover = project["cover"] as? [String: Any] ?? [:]
            cover["boxes"] = ["no-such-box": ["photo": "island"]]
            project["cover"] = cover
        }.book.sources()
        let island = try XCTUnwrap(sources.photos.first { $0.id == "island" })
        XCTAssertEqual(island.use.aside.last, .init(sheet: 0, pages: "Cover"))
        XCTAssertTrue(island.use.label.hasPrefix("Pages 6–7"), island.use.label)
        let light = try XCTUnwrap(try book("lists").book.sources().photos.first { $0.id == "light" })
        XCTAssertEqual(light.use.label, "Not placed · set aside on pages 3–4, pages 5–6, pages 9–10")
        XCTAssertFalse(light.use.isUnused)
        // Placed and set aside on one sheet is placed there.
        for photo in sources.photos { XCTAssertTrue(Set(photo.use.places.map(\.sheet)).isDisjoint(with: photo.use.aside.map(\.sheet)), photo.id) }
    }

    func testValuesOfParametersCount() throws {
        let own = try book("lists") { project in
            project["params"] = ["track": "kvaenan", "stops": [["id": "table", "file": "upper"]], "photo": "nobody"]
            var spreads = project["spreads"] as! [[String: Any]]
            var values = spreads[1]["params"] as? [String: Any] ?? [:]
            values["track"] = "linked"
            spreads[1]["params"] = values
            project["spreads"] = spreads
        }
        let files = Dictionary(uniqueKeysWithValues: own.book.sources().files.map { ($0.id, $0) })
        XCTAssertEqual(files["kvaenan"]?.use.label, "Book settings")
        XCTAssertEqual(files["kvaenan"]?.use.places.map(\.sheet), [nil])
        XCTAssertEqual(files["upper"]?.use.label, "Book settings")
        XCTAssertEqual(files["linked"]?.use.places.count, 1)
        XCTAssertEqual(files["linked"]?.isLinked, true)
        // The ID of a list's item is no value.
        XCTAssertEqual(files["table"]?.use.isUnused, true)
        XCTAssertEqual(files["table"]?.use.label, "Not placed")
    }

    func testABookWhoseTemplateCannotBeRead() throws {
        let own = try book("lists"), sources = try LiveBook.withoutTemplate(project: own.project, photos: own.photos).sources(knowsLayouts: false)
        XCTAssertEqual(sources.photos.map(\.id), own.book.sources().photos.map(\.id))
        // What is kept counts as shown.
        XCTAssertTrue(sources.photos.allSatisfy(\.use.aside.isEmpty))
        let light = try XCTUnwrap(sources.photos.first { $0.id == "light" })
        XCTAssertTrue(light.use.places.allSatisfy { $0.label.hasPrefix("Spread ") }, light.use.label)
        XCTAssertFalse(light.use.isUnused)
        XCTAssertEqual(sources.fileTypes, [])
    }

    func testNamesOfStoredCopies() {
        XCTAssertEqual(BookSources.readable("texts/tx-e33c351e-44e-1: Towards Kegety.md"), "1: Towards Kegety.md")
        XCTAssertEqual(BookSources.readable("photos/ph-e33c351e-44e-IMG_1.jpg"), "IMG_1.jpg")
        XCTAssertEqual(BookSources.readable("/Users/me/Notes/Day 1.md"), "Day 1.md")
        XCTAssertEqual(BookSources.readable("texts/tx-short.md"), "tx-short.md")
    }

    /// As tests/source-items.test.ts has it.
    func testWhatATileShowsOfAText() {
        func excerpt(_ text: String, _ dialect: String? = nil) -> TextExcerpt { TextExcerpt(text, dialect: dialect) }
        let day = excerpt("---\ntitle: Towards Kegety\ndate: 2026-08-17\nplaces:\n  - Kegety pass\n---\n\nWe left Bishkek early.\n")
        XCTAssertEqual([day.heading, day.body, "\(day.words)"], ["Towards Kegety", "We left Bishkek early.", "4"])
        XCTAssertEqual(excerpt("# Day 1\n---\nRule above").heading, "Day 1")
        XCTAssertEqual(excerpt("---\n\n---\nText").body, "Text")
        let diary = excerpt("---\ntitle: Karakol Valley\n---\n\nWe wake up early.\n\n### 20.08. Tyres in Bishkek\n\nAn early start.")
        XCTAssertEqual([diary.heading, diary.body], ["Karakol Valley", "We wake up early. 20.08. Tyres in Bishkek An early start."])
        XCTAssertNil(excerpt("We wake up.\n\n## Later").heading)
        XCTAssertEqual(excerpt("# Day 1\r\n\r\nA **bold** [link](https://example.org).\r\n> Said\r\n").body, "A bold link. Said")
        let note = "# [[Trip#Day 1|Day one]]\n\nSee [[Trip#Day 1]] ==now== %%not this%% ![[a.png]]\n> [!note]- Careful"
        XCTAssertEqual([excerpt(note, "obsidian").heading, excerpt(note, "obsidian").body], ["Day one", "See Trip > Day 1 now Careful"])
        XCTAssertEqual(excerpt("One – two, 3").words, 3)
        // A list names the text above how it begins: the name is not said twice.
        let twice = excerpt("---\ntitle: Karakol Valley\n---\n\n**Karakol valley**\n\nWe wake up early.")
        XCTAssertEqual([twice.body, twice.body(below: "Karakol Valley")], ["Karakol valley We wake up early.", "We wake up early."])
        XCTAssertEqual(excerpt("Kegety\n\nA pass.").body(below: "Kegety.md"), "A pass.")
        XCTAssertEqual(excerpt("# Day 1\n\n## Day 1\nAn early start.").body(below: "Day 1"), "An early start.")
        XCTAssertEqual(excerpt("We wake up early.").body(below: "We"), "We wake up early.")
        XCTAssertEqual(excerpt("").words, 0)
    }
}
