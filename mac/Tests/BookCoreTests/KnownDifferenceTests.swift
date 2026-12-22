import XCTest
import Foundation
@testable import ImageFlowBookCore

/// Where Swift deliberately does not do what TypeScript does, or can hold less, pinned without any golden case: a fixture
/// made anew would only show what TypeScript does. mac/README.md lists these differences for people.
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

    /// The editor swaps the photo with the text that a photo box holds since a template changed.
    func testADropOntoAPhotoBoxThatHoldsATextIsRefused() throws {
        let book = try book(boxes: #"{"one":{"photo":"a","params":{}},"two":{"text":"story","params":{}}}"#)
        assertRefused(book, try drag("one", #""box":"two""#), CommandError("BOX_TYPE_MISMATCH", "Stored box content has the wrong type.", operationIndex: 0))
    }
    /// The editor moves a photo that `photos.json` does not list like any other.
    func testADropOfAPhotoThatIsNotListedIsRefused() throws {
        let book = try book(boxes: #"{"one":{"photo":"gone","params":{}},"two":{"photo":"a","params":{}}}"#)
        for target in [#""box":"two""#, #""set":"set""#] {
            XCTAssertThrowsError(try book.applying(drag("one", target)), target) { XCTAssertEqual(($0 as? CommandError)?.code, "SOURCE_NOT_FOUND", target) }
        }
        XCTAssertNoThrow(try book.applying(drag("two", #""set":"set""#)), "a listed one moves")
    }

    /// Bytes that no Swift string can hold: the book stays closed, since writing it would change what nobody edited.
    func testTextsThatASwiftStringCannotHoldSayWhy() throws {
        func message(_ project: [UInt8]) throws -> String {
            do { _ = try LiveBook(project: project, photos: Array(photos.utf8), template: template()); return "opened" } catch { return error.localizedDescription }
        }
        let start = #"{"schemaVersion":1,"title":""#
        XCTAssertEqual(try message(Array((start + #"\ud83d"}"#).utf8)), "project.json: A text holds half a character")
        XCTAssertEqual(try message(Array(start.utf8) + [0xFF] + Array(#""}"#.utf8)), "project.json: A text is not UTF-8")
    }

    /// `{{date}}` without quotes is a map with a map as its key, which TypeScript rewrites; here the front matter merges by line.
    func testFrontMatterWithAPlaceholderIsMergedByLine() {
        func text(_ title: String, _ place: String) -> String { "---\ncreated: {{date}}\ntitle: \(title)\nplace: \(place)\n---\nBody\n" }
        let merged = mergeMarkdown(text("A", "P"), text("B", "Q"), text("C", "P"), prefer: .remote)
        XCTAssertEqual(merged.text, text("C", "P"))
        XCTAssertEqual(merged.conflicts.count, 1)
        XCTAssertEqual(merged.conflicts.first?.winner, .remote)
        XCTAssertNil(merged.conflicts.first?.field, "the overlapping edits as a whole, not one field")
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
                func version(_ later: String) throws -> BookVersion {
                    BookVersion(project: try XCTUnwrap(JSONParser.parse(self.book(boxes: "{}", extra: #","later":"# + later).projectFile()).object), photos: try XCTUnwrap(JSONParser.parse(self.photos).object), content: JObject())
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
}
