import XCTest
@testable import ImageFlowBookCore

/// How the conflict sheet names what a merge reports.
final class ConflictNamesTests: XCTestCase {
    private func json(_ text: String) throws -> JObject { try XCTUnwrap(JSONParser.parse(Array(text.utf8)).object) }

    func testConflictsAreNamedAsTheAppNamesThings() throws {
        let template = try Golden.edits(of: "starter").start.template()
        let layout = try XCTUnwrap(template.layouts.entries.first { $0.value.span == .spread && $0.value.boxes.entries.contains { $0.value.kind == .photo } && $0.value.parameters.entries.contains { !$0.value.label.isEmpty } })
        let box = try XCTUnwrap(layout.value.boxes.entries.first { $0.value.kind == .photo }), field = try XCTUnwrap(layout.value.parameters.entries.first { !$0.value.label.isEmpty && $0.value.label != $0.key })
        func version(_ heading: String, _ photo: String, _ digest: String, extra: String? = nil, extraHeading: String = "") throws -> BookVersion {
            func spread(_ id: String, _ heading: String, _ photo: String) -> String { #"{"id":"\#(id)","definition":"\#(layout.key)","params":{"\#(field.key)":"\#(heading)"},"boxes":{"\#(box.key)":{"photo":"\#(photo)"}},"elements":{}}"# }
            let spreads = [spread("7fb73993-a", heading, photo)] + (extra.map { [spread($0, extraHeading, "p1")] } ?? [])
            return BookVersion(project: try json(#"{"schemaVersion":1,"title":"Coast","template":{"id":"t","version":"1"},"params":{},"texts":{"tx-b6":"texts/tx-b6/2024-07-11.md"},"files":{},"spreads":[\#(spreads.joined(separator: ","))]}"#),
                               photos: try json(#"{"p1":{"path":"photos/p1.jpg"},"p2":{"path":"photos/p2.jpg"},"p3":{"path":"photos/p3.jpg"}}"#), content: try json(#"{"texts/tx-b6/2024-07-11.md":"\#(digest)"}"#))
        }
        // The second spread was deleted here and edited there.
        let base = try version("One", "p1", "a", extra: "gone", extraHeading: "Old"), mine = try version("Two", "p2", "b"), theirs = try version("Three", "p3", "c", extra: "gone", extraHeading: "New")
        let conflicts = try mergeBooks(base: base, local: mine, remote: theirs).conflicts
        let books = try [mine, theirs].map { try LiveBook(project: JSONText.file($0.project), photos: JSONText.file($0.photos), template: template) }
        let names = ConflictNames(books, titles: ["7fb73993-a": "Day one"], sources: ["markdown:tx-b6": "Thursday", "photo:p2": "Pier"])
        func place(_ path: [String]) throws -> String { names.location(of: try XCTUnwrap(conflicts.first { $0.path == path }, "\(conflicts.map(\.path))")) }

        let sheet = try XCTUnwrap(books[0].sheetList.rows.first { $0.id == "7fb73993-a" }), pages = (sheet.pages.contains("–") ? "Pages " : "Page ") + sheet.pages
        XCTAssertEqual(try place(["spreads", "7fb73993-a", "params", field.key]), pages + " “Day one” → " + field.value.label)
        XCTAssertEqual(try place(["spreads", "7fb73993-a", "boxes", box.key]), pages + " “Day one” → " + box.value.label)
        XCTAssertTrue(try place(["spreads", "gone"]).hasSuffix(" on the other Mac"), "what only the other version has is named by that one")
        XCTAssertEqual(try place(["content", "texts/tx-b6/2024-07-11.md"]), "Text “Thursday”")
        let photo = try XCTUnwrap(conflicts.first { $0.path == ["spreads", "7fb73993-a", "boxes", box.key] })
        XCTAssertEqual([names.summary(photo, .local), names.summary(photo, .remote)], ["Photo “Pier”", "Photo “p3.jpg”"])
        // Nobody has these any more.
        let unknown = ConflictNames([])
        for conflict in conflicts { XCTAssertEqual(unknown.location(of: conflict), conflict.location) }
    }
}
