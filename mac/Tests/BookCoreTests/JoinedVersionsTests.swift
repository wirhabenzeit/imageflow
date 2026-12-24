import XCTest
@testable import ImageFlowBookCore

/// What a merge of several versions is made of, beside the merge itself.
final class JoinedVersionsTests: XCTestCase {
    private func object(_ json: String) throws -> JObject { try XCTUnwrap(JSONParser.parse(Array(json.utf8)).object) }
    private func book(_ title: String, _ spreads: String, photos: String = "{}", content: String = "{}") throws -> BookVersion {
        let project = #"{"schemaVersion": 3, "title": "\#(title)", "template": {"id": "t", "version": "1"}, "texts": {}, "files": {}, "spreads": [\#(spreads)]}"#
        return BookVersion(project: try object(project), photos: try object(photos), content: try object(content))
    }
    private func spread(_ id: String, _ params: String = "{}") -> String { #"{"id": "\#(id)", "definition": "one", "params": \#(params), "boxes": {}, "elements": {}}"# }

    func testWhatIsInDisputeIsNoVersionOfEither() throws {
        let one = try book("A", spread("x", #"{"tone": "warm", "size": 1}"#) + "," + spread("y"), content: #"{"template/a.css": "1", "template/b.css": "1"}"#)
        let other = try book("B", spread("x", #"{"tone": "cold", "size": 1}"#), content: #"{"template/a.css": "2", "template/b.css": "1"}"#)
        let base = try XCTUnwrap(agreement(of: [one, other]))

        // Both have the same by now, but for what each of them has deleted.
        let here = try book("A", spread("y"), content: #"{"template/a.css": "1"}"#)
        let there = try book("A", spread("x", #"{"tone": "warm", "size": 1}"#) + "," + spread("y"), content: #"{"template/a.css": "1", "template/b.css": "1"}"#)
        let merged = try mergeBooks(base: base, local: here, remote: there)
        XCTAssertEqual(merged.conflicts.map(\.id), ["spread-delete-edit:spreads/x"], "its tone was in dispute, so it may have been deleted for another one")
        XCTAssertNil(merged.content["template/b.css"], "nobody disputed this file")

        // A value that was in dispute and is gone on one side.
        let toneless = try book("A", spread("x", #"{"size": 1}"#) + "," + spread("y"), content: #"{"template/b.css": "1"}"#)
        XCTAssertEqual(Set(try mergeBooks(base: base, local: toneless, remote: there).conflicts.map(\.id)), ["spread-param:spreads/x/params/tone", "template-file:content/template/a.css"])
        // A spread that only one of them had.
        let without = try book("A", spread("x", #"{"tone": "warm", "size": 1}"#), content: there.contentText)
        XCTAssertEqual(try mergeBooks(base: base, local: without, remote: there).conflicts.map(\.id), ["spread-delete-edit:spreads/y"])
        // What nobody touched is no conflict.
        XCTAssertEqual(try mergeBooks(base: base, local: there, remote: there).conflicts.count, 0)
    }

    /// A photo that both have deleted since, while a setting still names it.
    func testWhatIsInDisputeGetsIntoNoBook() throws {
        let one = try book("A", spread("x"), photos: #"{"a": {"path": "photos/a.jpg", "caption": "One"}}"#), other = try book("A", spread("x"))
        let edited = try book("A", spread("x"), photos: #"{"a": {"path": "photos/a.jpg", "caption": "Two"}}"#), now = try book("A", spread("x", #"{"opener": "a"}"#))
        for others in [other, edited] {
            let base = try XCTUnwrap(agreement(of: [one, others]))
            XCTAssertTrue(base.photos.has("a"))
            XCTAssertTrue(try mergeBooks(base: base, local: now, remote: now).photos.isEmpty)
        }
        XCTAssertEqual(try mergeBooks(base: one, local: now, remote: now).photos.keys, ["a"], "one that nobody disputes comes back")
    }
    /// What both set aside in a spread that was in dispute.
    func testWhatWasSetAsideInADispute() throws {
        func version(_ photos: String...) throws -> BookVersion {
            let displaced = photos.map { #"{"from": "spread", "box": "one", "state": {"photo": "\#($0)", "params": {}}}"# }.joined(separator: ", ")
            return try book("A", #"{"id": "x", "definition": "one", "params": {}, "boxes": {}, "elements": {}, "displaced": [\#(displaced)]}"#, photos: #"{"a": {"path": "photos/a.jpg"}, "b": {"path": "photos/b.jpg"}}"#)
        }
        let base = try XCTUnwrap(agreement(of: [version("a", "b"), book("A", "")]))
        XCTAssertEqual(try mergeBooks(base: base, local: version("a"), remote: version("a", "b")).conflicts.map(\.id), ["spread-field:spreads/x/displaced"])
        XCTAssertEqual(try mergeBooks(base: base, local: version("a", "b"), remote: version("a", "b")).conflicts.count, 0)
    }

    func testFactsOfTwoVersions() throws {
        func fact(_ digest: String, _ day: Int, _ rating: Int) -> String { #"{"digest": "\#(digest)", "width": 1, "height": 1, "verified": "2026-12-0\#(day)T10:00:00.000Z", "extra": {"rating": \#(rating)}}"# }
        func facts(_ fact: String) throws -> JObject { try object(#"{"a": \#(fact)}"#) }
        let before = try facts(fact("old", 1, 1))
        // Looked at again later is no change; a new original, though it was seen earlier, is.
        let seen = try facts(fact("old", 5, 1)), exported = try facts(fact("new", 2, 1)), rated = try facts(fact("old", 3, 4)), exportedToo = try facts(fact("newer", 4, 1))
        func joined(_ a: JObject, _ b: JObject) -> (String?, Double?) {
            let fact = PushedFacts.joined(a, b, since: [before]).object("a")
            return (fact?.string("digest"), fact?.object("extra")?.number("rating"))
        }
        for (a, b, digest, rating) in [(seen, exported, "new", 1.0), (seen, rated, "old", 4), (exported, rated, "new", 4), (exported, exportedToo, "newer", 1)] {
            for (one, other) in [(a, b), (b, a)] {
                let result = joined(one, other)
                XCTAssertEqual(result.0, digest)
                XCTAssertEqual(result.1, rating)
            }
        }
    }

    func testAMergeIsNamedByWhatIsInIt() throws {
        let digest = String(repeating: "a", count: 64), id = "11111111-2222-4333-8444-555555555555"
        func parent(_ n: Int) throws -> CommitHeader {
            try CommitHeader(commitID: "0000000\(n)-2222-4333-8444-555555555555", bookID: id, parents: [], bookStateRevision: digest, createdAt: "2026-12-01T10:20:3\(n).000Z", title: "T", stateDigest: digest)
        }
        func merge(_ title: String, _ parents: Int...) throws -> CommitHeader { try CommitHeader(joining: parents.map(parent), bookStateRevision: digest, title: title, stateDigest: digest) }
        let one = try merge("T", 1, 2)
        XCTAssertEqual(one, try merge("T", 1, 2))
        XCTAssertEqual(one.createdAt, "2026-12-01T10:20:32.000Z")
        XCTAssertEqual(try CommitHeader.read(one.encoded()), one)
        XCTAssertEqual(Set([one, try merge("U", 1, 2), try merge("T", 1, 3), try merge("T", 1, 2, 3)].map(\.commitID)).count, 4)
    }

    func testWhereAnOriginalBelongs() throws {
        for (path, place) in [("photos/a.jpg", "photos/a.jpg"), ("photos/../../a.jpg", nil), ("/photos/a.jpg", nil), ("project.json", nil), ("photos//a.jpg", nil)] {
            XCTAssertEqual(PushedFacts.place(of: JObject([("path", .string(path))])), place)
        }
        XCTAssertNil(PushedFacts.place(of: JObject([("path", .string("photos/a.jpg")), ("linked", .bool(true))])))
    }
}
private extension BookVersion {
    var contentText: String { String(decoding: JSONText.compact(Value(.object(content))), as: UTF8.self) }
}
