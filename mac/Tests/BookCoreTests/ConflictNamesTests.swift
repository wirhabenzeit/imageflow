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

    private struct Merged { let conflicts: [MergeConflict], names: ConflictNames }
    /// One spread with a photo set, a list and a box, as the common version, this Mac and the other one have it.
    private func merged(_ states: [String], photos: String = #"{"p1":{"path":"photos/p1.jpg"},"p2":{"path":"photos/p2.jpg"},"p3":{"path":"photos/p3.jpg"},"p4":{"path":"photos/p4.jpg"}}"#, facts: String = "{}") throws -> Merged {
        let template = try Golden.edits(of: "everything").start.template()
        let versions = try states.map { state in
            BookVersion(project: try json(#"{"schemaVersion":7,"title":"Coast","template":{"id":"t","version":"1"},"params":{},"texts":{},"files":{},"spreads":[{"id":"s","definition":"everythingSpread",\#(state)}]}"#),
                        photos: try json(photos), content: JObject())
        }
        let books = try versions.dropFirst().map { try LiveBook(project: JSONText.file($0.project), photos: JSONText.file($0.photos), template: template) }
        return Merged(conflicts: try mergeBooks(base: versions[0], local: versions[1], remote: versions[2]).conflicts, names: ConflictNames(Array(books), facts: [Record(try json(facts))]))
    }

    /// The number of what one side deleted is that of something else there.
    func testAnItemThatOneSideDeletedSaysWhereItIsCounted() throws {
        func state(_ items: [String], _ stops: [(String, String)], turned: Bool = false) -> String {
            let boxes = items.map { #""\#($0)":{"photo":"\#($0.replacingOccurrences(of: "k", with: "p"))"\#(turned && $0 == "k3" ? #","rotation":90"# : "")}"# }.joined(separator: ",")
            let list = stops.map { #"{"id":"\#($0.0)","name":"\#($0.1)"}"# }.joined(separator: ",")
            return #""params":{"stops":[\#(list)]},"boxes":{\#(boxes)},"sets":{"strip":[\#(items.map { "\"\($0)\"" }.joined(separator: ","))]},"elements":{}"#
        }
        let base = state(["k1", "k2", "k3", "k4"], [("a", "A"), ("b", "B"), ("c", "C")]), deleted = state(["k1", "k2", "k4"], [("a", "A"), ("c", "C")])
        let edited = state(["k1", "k2", "k3", "k4"], [("a", "A"), ("b", "Bay"), ("c", "C")], turned: true)
        for (states, whose) in [([base, deleted, edited], " on the other Mac"), ([base, edited, deleted], " on this Mac")] {
            let merged = try merged(states), places = merged.conflicts.map { merged.names.location(of: $0) }
            XCTAssertTrue(places.contains { $0.hasSuffix("Strip 3" + whose) }, "\(places)")
            XCTAssertTrue(places.contains { $0.hasSuffix("Stops → Item 2" + whose) }, "\(places)")
        }
    }
    func testTwoPhotosOfOneNameAreToldApart() throws {
        func state(_ photo: String) -> String { #""params":{},"boxes":{"k1":{"photo":"\#(photo)"}},"sets":{"strip":["k1"]},"elements":{}"# }
        func sides(_ photos: String, _ facts: String = "{}") throws -> [String] {
            let merged = try merged(["p1", "p2", "p3"].map(state), photos: photos, facts: facts), conflict = try XCTUnwrap(merged.conflicts.first { $0.path.last == "k1" })
            return [merged.names.summary(conflict, .local), merged.names.summary(conflict, .remote)]
        }
        let first = #""p1":{"path":"photos/p1.jpg"}"#
        XCTAssertEqual(try sides(#"{\#(first),"p2":{"path":"/a/Trip/IMG_1.jpg","linked":true},"p3":{"path":"/a/Home/IMG_1.jpg","linked":true}}"#), ["Photo “IMG_1.jpg” (Trip)", "Photo “IMG_1.jpg” (Home)"])
        let owned = #"{\#(first),"p2":{"path":"photos/p2/IMG_1.jpg"},"p3":{"path":"photos/p3/IMG_1.jpg"}}"#
        XCTAssertEqual(try sides(owned, #"{"p2":{"captured":{"dateTime":"2024-07-11T10:03:00","offset":null}},"p3":{"captured":{"dateTime":"2024-07-12T10:03:00","offset":null}}}"#),
                       ["Photo “IMG_1.jpg” (taken 2024-07-11 10:03:00)", "Photo “IMG_1.jpg” (taken 2024-07-12 10:03:00)"])
        XCTAssertEqual(try sides(owned), ["Photo “IMG_1.jpg” (photos/p2/IMG_1.jpg)", "Photo “IMG_1.jpg” (photos/p3/IMG_1.jpg)"])
    }
    func testTheCropsOfABoxAreNamedByTheirLayouts() throws {
        func state(_ zoom: Int) -> String {
            let crop = #"{"centerX":0.5,"centerY":0.5,"zoom":\#(zoom)}"#
            return #""params":{},"boxes":{"k1":{"photo":"p1","crops":{"everythingSpread":\#(crop),"everything":\#(crop)}}},"sets":{"strip":["k1"]},"elements":{}"#
        }
        let merged = try merged([1, 2, 3].map(state)), places = merged.conflicts.map { merged.names.location(of: $0) }
        XCTAssertEqual(Set(places.compactMap { $0.components(separatedBy: " → ").last }), ["Crop (Everything wide)", "Crop (Everything)"], "\(places)")
    }
}
