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

    /// A long history with removals in it. Undo lists a removed photo after the others, as the desktop app does, so from
    /// then on photos.json has the entries it had in another order; until then, and in project.json always, the same bytes.
    func testAHistoryWithRemovedPhotosComesBackButForTheirOrder() throws {
        for name in ["quirks", "single-pages"] {
            var session = LiveSession(book: try Golden.edits(of: name).open(id: "11111111-2222-4333-8444-555555555555"))
            // As in `HistoryTests`: the first Undo writes where the photos are the app's way.
            try session.apply(.list([set("theme", name == "quirks" ? "light" : "dark")]))
            try session.undo()
            var states = [session.book], removals = 0
            let files = try Golden.edits(of: name).files.map(\.cases), rounds = 0..<(files.map(\.count).max() ?? 0)
            for item in rounds.flatMap({ n in files.compactMap { n < $0.count ? $0[n] : nil } }) {
                for step in item.array("steps")?.items.compactMap(\.object) ?? [] {
                    guard step.string("do") == nil, let operations = step["do"], states.count < 100 else { continue }
                    let random = states.count * 40
                    guard let edit = try? session.book.applying(operations, random: countedBytes(from: random)), !edit.change.isEmpty, edit.book.spreads.count > 6 else { continue }
                    try session.apply(operations, random: countedBytes(from: random))
                    if edit.book.photos.record.entries.count < states[states.count - 1].photos.record.entries.count { removals += 1 }
                    states.append(session.book)
                }
            }
            XCTAssertGreaterThan(removals, 0, name)
            var isReordered = false
            func check(_ expected: LiveBook, _ what: String) {
                XCTAssertTrue(session.book.projectFile() == expected.projectFile(), "\(name): \(what) gives another project.json")
                let (now, then) = (session.book.photos.record.entries, expected.photos.record.entries)
                XCTAssertEqual(Dictionary(uniqueKeysWithValues: now.map { ($0.key, $0.value) }), Dictionary(uniqueKeysWithValues: then.map { ($0.key, $0.value) }), "\(name): \(what)")
                if !isReordered { XCTAssertTrue(session.book.photosFile() == expected.photosFile(), "\(name): \(what) gives another photos.json") }
            }
            for _ in 1...2 {
                for expected in states.dropLast().reversed() {
                    let count = session.book.photos.record.entries.count
                    XCTAssertNotNil(try session.undo())
                    if session.book.photos.record.entries.count > count { isReordered = true }
                    check(expected, "undo")
                }
                for expected in states.dropFirst() {
                    XCTAssertNotNil(try session.redo())
                    check(expected, "redo")
                }
            }
        }
    }
}
