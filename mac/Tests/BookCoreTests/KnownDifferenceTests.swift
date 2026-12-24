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

    // MARK: Snapshots

    private let digest = String(repeating: "a", count: 64), id = "11111111-2222-4333-8444-555555555555"
    private func header(_ title: String, extra: String = "") -> [UInt8] {
        Array((#"{"version":2,"commitId":""# + id + #"","bookId":""# + id + #"","parents":[],"bookStateRevision":""# + digest + #"","createdAt":"2026-12-01T10:20:30Z","title":""# + title + #"","stateDigest":""# + digest + #"""# + extra + "}").utf8)
    }
    private func assertNotRead(_ text: String, _ error: SyncFormatError, line: UInt = #line) {
        let bytes = Array(text.utf8)
        XCTAssertThrowsError(try StateBlob.read(bytes, digest: ContentDigest.of(bytes)), line: line) { XCTAssertEqual($0 as? SyncFormatError, error, line: line) }
    }
    /// The Electron app cuts a title at 400 UTF-16 units, through an emoji if need be, and a Swift string holds no half of one.
    /// Its commit is still seen, as this Mac would push a fork without it; a new title loses the whole emoji.
    func testATitleCutThroughACharacter() throws {
        XCTAssertEqual(try CommitHeader.read(header(#"T\ud83d"#))?.title.text, "T\u{FFFD}")
        XCTAssertEqual(try CommitHeader.read(header(#"\ud83dA\ud83d\ude00\ude00"#))?.title.text, "\u{FFFD}A\u{1F600}\u{FFFD}")
        func title(_ text: String) throws -> String { try CommitHeader(commitID: id, bookID: id, parents: [], bookStateRevision: digest, createdAt: "2026-12-01T10:20:30Z", title: text, stateDigest: digest).title.text }
        let most = String(repeating: "x", count: 399)
        XCTAssertEqual(try title(most + "\u{1F600}"), most)
        XCTAssertEqual(try title(String(most.dropLast()) + "\u{1F600}y"), most.dropLast() + "\u{1F600}")
        XCTAssertEqual(try title(most + "yz"), most + "y")
    }
    /// A snapshot with half a character is refused whole: read with another one in its place, it would be another book.
    func testASnapshotWithHalfACharacterIsNotRead() {
        assertNotRead(#"{"version":1,"project":{"title":"\ud83d"}}"#, .unreadable)
        assertNotRead(#"{"version":1,"#, .incomplete)
    }
    /// The Electron app cuts the name of a Mac at 100 UTF-16 units and reads back what it wrote. Here the commit cannot be read,
    /// nor any later one that still carries the entry.
    func testANameOfAMacCutThroughACharacterIsNotRead() throws {
        func text(_ end: String) -> String {
            let name = String(repeating: "x", count: 99) + end
            return #"{"assetsMeta":{"assets":{},"version":1},"content":{},"named":{"p":{"at":"2026-12-01T10:20:30.123Z","by":""# + name + #"","digest":""# + digest + #""}},"originals":{},"photos":{},"project":{},"proxies":{},"version":1}"#
        }
        assertNotRead(text(#"\ud83d"#), .unreadable)
        let whole = Array(text("y").utf8)
        XCTAssertEqual(try StateBlob.read(whole, digest: ContentDigest.of(whole)).named?.entries.first?.value.by?.text.count, 100)
    }
    /// The parser stops at 256 levels. Only what a newer version adds could be nested so deeply in a commit.
    func testValuesNestedVeryDeeplyAreNotRead() {
        let deep = String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
        assertNotRead(#"{"version":1,"project":"# + deep + "}", .unreadable)
        XCTAssertThrowsError(try CommitHeader.read(header("T", extra: #","later":"# + deep))) { XCTAssertEqual($0 as? SyncFormatError, .newer) }
    }
    /// A file named like something every JavaScript object has counts there as present in a snapshot that lacks it.
    func testAFileNamedLikeAMemberOfAnObjectIsMissing() throws {
        let project = try XCTUnwrap(JSONParser.parse(#"{"texts":{"a":"toString"},"files":{}}"#).object)
        XCTAssertEqual(StateBlob.missingContent(of: project, in: JObject()), ["toString"])
    }
    /// `Date.parse` takes other spellings of a date as well. The app writes one form only; any other counts as unknown.
    func testADateInAnotherSpellingIsUnknown() {
        XCTAssertNotNil(CaptureTime.instant("2026-12-01T10:20:30+02:00"))
        for text in ["2026-12-01", "Tue, 01 Dec 2026 10:20:30 GMT", "2026-12-01 10:20:30Z"] { XCTAssertNil(CaptureTime.instant(text), text) }
    }
}
