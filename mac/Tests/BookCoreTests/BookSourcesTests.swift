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
        let everything = try book("everything"), sources = try everything.book.sources(), photos = labels(sources.photos)
        let project = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(everything.project)) as? [String: Any])
        let first = try XCTUnwrap((project["spreads"] as? [[String: Any]])?.first?["id"] as? String)
        XCTAssertEqual(photos["aurora"], "Pages 4–5, 6–7, 10–11, 14–15, 48–49")
        // A place names its sheet by the spread's ID, so it stays right when the sheets move.
        let sunset = try XCTUnwrap(sources.photos.first { $0.id == "sunset" })
        XCTAssertEqual(sunset.use.places.first.map { [$0.sheet, $0.pages] }, [first, "1"])
        XCTAssertEqual(sunset.use.places.map(\.label).prefix(2), ["Page 1", "Pages 8–9"])
        XCTAssertEqual([sunset.path?.split(separator: "/").last.map(String.init), sunset.title], ["sunset.jpg", "The peaks at sunset"])
        XCTAssertEqual(sunset.provider, .package)
        XCTAssertEqual(sunset.own["title"], sunset.title)
        XCTAssertNotNil(sunset.use.places.first?.layout)
        XCTAssertGreaterThan(try XCTUnwrap(sources.resolution), 0)
        XCTAssertEqual(sources.texts.first { $0.id == "notebook" }?.use.label, "Pages 38–39")
        XCTAssertEqual(sources.bookID, "book")
        XCTAssertEqual(sources.importMode, .copy)
        XCTAssertEqual(sources.fileTypes, [".gpx", ".csv", ".json"])
        // Pages that are counted one by one.
        XCTAssertEqual(labels(try book("calendar").book.sources().photos)["island"], "Pages 1, 5, 12")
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
}
