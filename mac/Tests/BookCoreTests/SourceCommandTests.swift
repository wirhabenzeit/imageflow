import XCTest
@testable import ImageFlowBookCore

/// What the replay cannot see of the commands about sources: how the change describes them, and what a caller leaves out.
final class SourceCommandTests: XCTestCase {
    private func operation(_ name: String, _ fields: [(String, JSON)]) -> JSON { .record([("op", .string(name))] + fields) }
    private func set(_ key: String, _ value: String) -> JSON { operation("set_parameter", [("scope", .string("document")), ("key", .string(key)), ("value", .string(value))]) }

    /// A setting that a removed file took with it is named also in a batch that wrote another one.
    func testTheChangeNamesTheSettingsAFileWasTakenFrom() throws {
        var session = LiveSession(book: try Golden.edits(of: "everything").open())
        try session.apply(.list([set("track", "kvaenan")]))
        let remove = operation("remove_sources", [("kind", .string("file")), ("sources", .list([.string("kvaenan")]))])
        let edit = try session.apply(.list([set("plain", "x"), remove]))
        XCTAssertEqual(edit.change.parameters.map(\.address.key), ["plain", "track"])
        XCTAssertEqual(edit.change.parameters.map(\.value), [.text("x"), nil])
        XCTAssertEqual(edit.change.sources, [LiveChange.Source(kind: .files, id: "kvaenan", entry: nil)])
        let back = try XCTUnwrap(session.undo())
        XCTAssertEqual(back.parameters.map(\.value), [nil, .text("kvaenan")])
    }

    /// Without the originals a crop is reset, and the message says why.
    func testAReplacedPhotoKeepsItsCropOnlyIfBothOriginalsAreKnown() throws {
        let book = try Golden.edits(of: "everything").open()
        let replace = JSON.list([operation("replace_source", [("source", .string("segla")), ("with", .string("shore"))])])
        func hero(_ edit: LiveEdit) throws -> Record { try XCTUnwrap(edit.book.sheet("every")?.record.value(at: ["boxes", "hero"])?.record) }
        let unknown = try book.applying(replace), size = PhotoOriginal(width: 3, height: 2)
        XCTAssertNil(try hero(unknown)["crops"])
        XCTAssertTrue(unknown.messages[0].contains("as the shapes are not known"), unknown.messages[0])
        let known = try hero(book.applying(replace, originals: ["segla": size, "shore": size]))
        XCTAssertEqual(known["photo"], .text("shore"))
        XCTAssertNotNil(known["crops"])
        XCTAssertNotNil(known["rotation"])
    }

    /// The photo table changes, takes out and restores entries without checking the others. That has to give what checking
    /// everything gives, for any two tables: photos that moved to another kind of source, came, went or have numbers as IDs.
    func testAPhotoTableChangesOnlyWhatDiffers() throws {
        var state: UInt64 = 625
        func random(_ below: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(below)) }
        let ids = ["10", "2", "b", "a", "7", "long-id", "z"]
        func entry(isWrittenByTheApp: Bool) -> JObject {
            let photo = JObject()
            if random(2) == 0 { photo["title"] = .string("Title \(random(2))") }
            switch random(isWrittenByTheApp ? 4 : 5) {
            case 0: photo["path"] = .string("photos/\(random(2)).jpg")
            case 1: photo["path"] = .string("/linked/\(random(2)).jpg"); photo["linked"] = .bool(true)
            case 2: photo["lightroom"] = .record([("catalog", .string("catalog-1")), ("uuid", .string("photo-uuid-\(random(2))"))])
            case 3: photo["photos"] = .record([("cloud", .string("cloud-id-\(random(2))")), ("name", .string("a.jpg"))])
            default: photo["path"] = .string("photos/old.jpg"); photo["linked"] = .bool(false)
            }
            if random(3) == 0 { photo["future"] = .number(1) }
            return photo
        }
        func checked(_ photos: JObject) throws -> PhotoTable { PhotoTable(try BookSchema.parsePhotos(.object(photos))) }
        func assertSame(_ a: PhotoTable, _ b: PhotoTable, _ what: String) {
            XCTAssertEqual(String(decoding: a.file, as: UTF8.self), String(decoding: b.file, as: UTF8.self), what)
            XCTAssertEqual(a.namesOtherSources, b.namesOtherSources, what)
            for id in ids { XCTAssertEqual(a[ExactString(id)], b[ExactString(id)], what) }
        }
        for round in 0..<3000 {
            let isWrittenByTheApp = round % 4 > 0
            func table() throws -> PhotoTable {
                let photos = JObject()
                for _ in 0..<random(9) { photos[ids[random(ids.count)]] = .object(entry(isWrittenByTheApp: isWrittenByTheApp)) }
                return try checked(photos)
            }
            let then = try table()
            var now = random(3) == 0 ? try table() : then
            for _ in 0..<random(4) {
                let id = ids[random(ids.count)], photos = now.record.object
                if random(3) == 0 {
                    photos[id] = nil
                    let next = now.removing([ExactString(id)])
                    assertSame(next, try checked(photos), "removing \(id), round \(round)")
                    now = next
                } else if photos.has(id) {
                    let photo = entry(isWrittenByTheApp: isWrittenByTheApp)
                    photos[id] = .object(photo)
                    let next = try now.setting(ExactString(id), to: photo)
                    assertSame(next, try checked(photos), "setting \(id), round \(round)")
                    now = next
                }
            }
            let membership = ids.filter { _ in random(3) == 0 }.map(ExactString.init)
            assertSame(try then.restored(over: now, membership: membership), try then.restoredWhole(over: now, membership: membership), "undo, round \(round)")
            assertSame(try now.restored(over: then, membership: membership), try now.restoredWhole(over: then, membership: membership), "redo, round \(round)")
        }
    }
}
