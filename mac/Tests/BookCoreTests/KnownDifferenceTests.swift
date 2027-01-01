import XCTest
import Foundation
@testable import ImageFlowBookCore

/// Where Swift deliberately does not do what TypeScript does, or can hold less, pinned without any golden case: a fixture
/// made anew would only show what TypeScript does. docs/development/native/document-core.md lists these differences for people.
final class KnownDifferenceTests: XCTestCase {
    private let photos = #"{"a":{"path":"photos/a.jpg"},"b":{"path":"photos/b.jpg"}}"#
    private func template() throws -> Template {
        try Template(JSONParser.parse(#"{"parameters":{},"format":{"structure":{"facingPages":true}},"spreads":{"wide":{"label":"Wide","span":"spread","parameters":{},"elements":{},"boxes":{"one":{"type":"photo","label":"One"},"two":{"type":"photo","label":"Two"},"words":{"type":"markdown","label":"Words"},"set":{"type":"photoSet","label":"Set"}}}}}"#))
    }
    private func book(boxes: String, extra: String = "", params: String = "{}") throws -> LiveBook {
        let project = #"{"schemaVersion":1,"title":"T","template":{"id":"t","version":"1"},"params":"# + params + #","texts":{"story":"texts/story.md"},"files":{},"spreads":[{"id":"s","definition":"wide","params":{},"elements":{},"boxes":"# + boxes + "}]" + extra + "}"
        return try LiveBook(project: Array(project.utf8), photos: Array(photos.utf8), template: template())
    }
    private func drag(_ from: String, _ to: String) throws -> JSON {
        try JSONParser.parse(#"[{"op":"drag_content","from":{"spread":"s","box":""# + from + #""},"to":{"spread":"s","# + to + "}}]")
    }
    private func assertRefused(_ book: LiveBook, _ operations: JSON, _ error: CommandError, line: UInt = #line) {
        XCTAssertThrowsError(try book.applying(operations), line: line) { XCTAssertEqual($0 as? CommandError, error, line: line) }
    }

    /// The editor has what the other Mac set aside first, so two Macs that merge the same come out with different books.
    func testWhatBothSetAsideIsInOneOrder() throws {
        func version(_ photos: String...) throws -> BookVersion {
            let displaced = photos.map { #"{"from":"spread","box":"one","state":{"photo":""# + $0 + #"","params":{}}}"# }.joined(separator: ",")
            let project = try JSONParser.parse(Array((#"{"schemaVersion":3,"title":"T","template":{"id":"t","version":"1"},"texts":{},"files":{},"spreads":[{"id":"s","definition":"wide","params":{},"elements":{},"boxes":{},"displaced":["# + displaced + "]}]}").utf8))
            return BookVersion(project: try XCTUnwrap(project.object), photos: JObject(["a", "b", "c"].map { ($0, .record([("path", .string("photos/" + $0 + ".jpg"))])) }), content: JObject())
        }
        func kept(_ local: BookVersion, _ remote: BookVersion) throws -> [String] {
            let merged = try mergeBooks(base: version("c"), local: local, remote: remote)
            return (merged.project.array("spreads")?.items[0].object?.array("displaced")?.items ?? []).compactMap { $0.object?.object("state")?.string("photo") }
        }
        let (one, other) = (try version("c", "b"), try version("c", "a"))
        XCTAssertEqual(try kept(one, other), ["c", "a", "b"])
        XCTAssertEqual(try kept(other, one), ["c", "a", "b"])
        XCTAssertEqual(try kept(version("b"), other), ["a", "b"], "one has taken it back")
    }

    /// The editor swaps the photo with the text that a photo box holds since a template changed.
    func testADropOntoAPhotoBoxThatHoldsATextIsRefused() throws {
        let book = try book(boxes: #"{"one":{"photo":"a","params":{}},"two":{"text":"story","params":{}}}"#)
        assertRefused(book, try drag("one", #""box":"two""#), CommandError("BOX_TYPE_MISMATCH", "Stored box content has the wrong type.", operationIndex: 0))
    }

    /// A key that is a map with a comment in it: TypeScript knows its name, takes the two headers for the same and keeps the
    /// preferred one. Here they merge by line.
    func testFrontMatterWithACommentInAKeyIsMergedByLine() {
        func text(_ title: String) -> String { "---\ncreated: {{date # when\n  }}\ntitle: \(title)\n---\nBody\n" }
        let merged = mergeMarkdown(text("A"), text("A # one"), text("A # two"), prefer: .remote)
        XCTAssertEqual(merged.text, text("A # two"))
        XCTAssertEqual(merged.conflicts.map(\.winner), [.remote], "TypeScript has no conflict")
    }

    /// An unknown key keeps its value however deeply that is nested, up to a limit that a thread's stack allows.
    func testDeeplyNestedUnknownKeysAreKept() throws {
        func nested(_ depth: Int) -> String { String(repeating: #"{"in":["#, count: depth / 2) + "1" + String(repeating: "]}", count: depth / 2) }
        let deepest = JSONParser.maximumDepth - 2
        try onASmallStack {
            for depth in [200, deepest] {
                let book = try self.book(boxes: #"{"one":{"photo":"a","params":{}}}"#, extra: #","later":"# + nested(depth))
                let expected = JSONText.file(try XCTUnwrap(JSONParser.parse(#"{"later":"# + nested(depth) + "}").object))
                let saved = String(decoding: book.projectFile(), as: UTF8.self)
                XCTAssertTrue(saved.hasSuffix(String(decoding: expected, as: UTF8.self).dropFirst(2)), "depth \(depth)")
                // And through what reads, copies, compares and merges a whole book.
                let edited = try book.applying(self.drag("one", #""box":"two""#)).book
                XCTAssertEqual(try edited.restored(over: book).projectFile(), edited.projectFile())
                XCTAssertEqual(try LiveBook(project: edited.projectFile(), photos: Array(self.photos.utf8), template: self.template()).projectFile(), edited.projectFile())
                // A merge has the book as version 2 of the sync format does.
                func version(_ later: String) throws -> BookVersion {
                    let project = try XCTUnwrap(JSONParser.parse(self.book(boxes: "{}", extra: #","later":"# + later).projectFile()).object)
                    project["schemaVersion"] = .number(1)
                    return BookVersion(project: project, photos: try XCTUnwrap(JSONParser.parse(self.photos).object), content: JObject())
                }
                let merged = try mergeBooks(base: version(nested(depth)), local: version(nested(depth)), remote: version(nested(depth - 2)))
                XCTAssertEqual(merged.project["later"].map(Value.init), try Value(JSONParser.parse(nested(depth - 2))))
            }
        }
        XCTAssertThrowsError(try book(boxes: "{}", extra: #","later":"# + nested(JSONParser.maximumDepth + 2))) {
            XCTAssertEqual($0.localizedDescription, "project.json: The values are nested too deeply")
        }
    }
    /// Runs `body` on a thread with 512 KB of stack, what a thread of Swift's pool has.
    private func onASmallStack(_ body: @escaping () throws -> Void) throws {
        let work = Work(body: body), done = DispatchSemaphore(value: 0)
        let thread = Thread { work.result = Result { try work.body() }; done.signal() }
        thread.stackSize = 512 << 10
        thread.start()
        done.wait()
        try XCTUnwrap(work.result).get()
    }
    private final class Work: @unchecked Sendable {
        let body: () throws -> Void
        var result: Result<Void, any Error>?
        init(body: @escaping () throws -> Void) { self.body = body }
    }

    // MARK: Snapshots

    private let digest = String(repeating: "a", count: 64), id = "11111111-2222-4333-8444-555555555555"
    private func header(_ title: String, extra: String = "") -> [UInt8] {
        Array((#"{"version":2,"commitId":""# + id + #"","bookId":""# + id + #"","parents":[],"bookStateRevision":""# + digest + #"","createdAt":"2026-12-01T10:20:30Z","title":""# + title + #"","stateDigest":""# + digest + #"""# + extra + "}").utf8)
    }
    private func assertNotRead(_ text: String, _ error: SyncFormatError, line: UInt = #line) {
        let bytes = Array(text.utf8)
        XCTAssertThrowsError(try StateBlob.read(bytes, digest: ContentDigest.of(bytes)), line: line) { XCTAssertEqual($0 as? SyncFormatError, error, line: line) }
    }
    /// A snapshot with half a character is refused whole: read with another one in its place, it would be another book.
    func testASnapshotWithHalfACharacterIsNotRead() {
        assertNotRead(#"{"version":1,"project":{"title":"\ud83d"}}"#, .unreadable)
        assertNotRead(#"{"version":1,"#, .incomplete)
    }
}
