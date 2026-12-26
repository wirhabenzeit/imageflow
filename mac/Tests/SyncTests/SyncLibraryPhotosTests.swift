import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

private extension TestPictures {
    func set(key: String, preview: Data, of digest: String, _ id: String) {
        known.keys[id] = SyncDigest.of(Data(key.utf8))
        previews[digest] = SyncPreview(bytes: preview, type: .jpeg)
    }
}

/// Photos of a library that both Macs have. Each makes its own preview of an edit there, so the digests differ, and only the content revision tells that it is the same one (#587).
final class SyncLibraryPhotosTests: EngineTestCase {
    private func digest(_ mac: Mac, _ content: String) -> String { SyncDigest.of(Data("\(mac.name)'s preview of \(content)".utf8)) }
    /// The library of this Mac shows the photo with this content, and the Mac has made a preview of it.
    private func shows(_ mac: Mac, _ content: String, id: String = "segla", verified: String = "2026-12-01T10:00:00.000Z") async {
        let digest = digest(mac, content)
        await mac.pictures.set(key: content, preview: jpeg("\(mac.name)'s preview of \(content)"), of: digest, id)
        let fact = #"{"width": 10, "height": 8, "digest": "\#(digest)", "verified": "\#(verified)", "revisions": {"revision": "\#(content)", "contentRevision": "\#(content)"}}"#
        await mac.session.record(pictureFacts: [id: Data(fact.utf8)])
    }
    private func fact(_ mac: Mac, _ id: String = "segla") throws -> String? { ((try mac.json("assets-meta.json")["assets"] as? NSDictionary)?[id] as? NSDictionary)?["digest"] as? String }
    private func uploads(_ mac: Mac) -> [String] { mac.store.requests().filter { ($0.hasPrefix("put") || $0.hasPrefix("batch")) && !$0.contains("lock") } }
    /// Two Macs that have synced the photo as it was at first.
    private func library() async throws -> (Mac, Mac) {
        let (one, other) = try await pair()
        try await one.edit(#"{"project": {"schemaVersion": 4}, "photos": {"segla": {"photos": {"cloud": "CLOUD-0001:001:x"}}}}"#)
        await shows(one, "first")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        // It has the other's preview, and makes none.
        await other.pictures.set(key: "first", preview: jpeg("Studio's preview of first"), of: digest(one, "first"), "segla")
        try await inSync(other.engine.sync())
        clock.wait(60)
        for mac in [one, other] { _ = mac.store.requests() }
        return (one, other)
    }

    func testThePreviewsOfTheSameEditAreNotSentTwice() async throws {
        let (one, other) = try await library()
        for mac in [one, other] { await shows(mac, "edited") }
        XCTAssertNotEqual(try fact(one), try fact(other))
        try await inSync(one.engine.sync())
        clock.wait(60)
        let count = try await commits().count
        let got = try await inSync(other.engine.sync())
        XCTAssertEqual([got.pulled.count, got.pushed.count], [1, 0])
        XCTAssertEqual(uploads(other), [])
        XCTAssertEqual(try fact(other), digest(one, "edited"), "the one that was there first names the preview")
        let preview = await other.pictures.preview(of: digest(one, "edited"))
        XCTAssertNotNil(preview)
        for mac in [one, other] {
            let quiet = try await inSync(mac.engine.sync()), hasEdits = try await mac.engine.hasEdits()
            XCTAssertEqual(quiet.pulled + quiet.pushed, [])
            XCTAssertFalse(hasEdits, mac.name)
        }
        let later = try await commits().count
        XCTAssertEqual(later, count)
        try await assertSame(one, other)
    }

    /// The library of one Mac hears of the edit only when the book has synced.
    func testALibraryThatCatchesUp() async throws {
        let (one, other) = try await library()
        await shows(one, "edited")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let count = try await commits().count
        await shows(other, "edited")
        let look = try await other.engine.hasEdits()
        XCTAssertTrue(look)
        _ = other.store.requests()
        let quiet = try await inSync(other.engine.sync()), hasEdits = try await other.engine.hasEdits()
        XCTAssertEqual(quiet.pushed, [])
        XCTAssertEqual(uploads(other), [])
        XCTAssertFalse(hasEdits)
        // An edit of the book takes nothing of it along.
        try await other.title("Later")
        clock.wait(60)
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        let sent = try await commits()
        XCTAssertEqual(sent.count, count + 1)
        XCTAssertEqual(try fact(one), digest(one, "edited"))
        try await assertSame(one, other)
    }

    /// The book was edited, too, so that the versions are merged.
    func testInAMerge() async throws {
        let (one, other) = try await library()
        for mac in [one, other] { await shows(mac, "edited") }
        try await one.title("Mine")
        try await inSync(one.engine.sync())
        clock.wait(60)
        try await other.caption("shore", "Theirs")
        try await inSync(other.engine.sync())
        let tip = try await tips()[0], blob = try StateBlob.read(Array(try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + tip.stateDigest))), digest: tip.stateDigest)
        XCTAssertEqual(PushedFacts.digests(blob.facts)["segla"], digest(one, "edited"))
        XCTAssertFalse(uploads(other).contains { $0.contains("/proxies/") })
        XCTAssertEqual(try fact(other), digest(one, "edited"))
        try await inSync(one.engine.sync())
        try await assertSame(one, other)
    }

    /// What this Mac's library shows of the photo now is something else, or another picture altogether.
    func testAnotherEditStillGoesUp() async throws {
        let (one, other) = try await library()
        await shows(one, "edited")
        await shows(other, "edited again")
        try await inSync(one.engine.sync())
        clock.wait(60)
        let sent = try await inSync(other.engine.sync())
        XCTAssertEqual([sent.pulled.count, sent.pushed.count], [1, 1])
        XCTAssertTrue(uploads(other).contains { $0.contains("/proxies/" + digest(other, "edited again")) })
        try await inSync(one.engine.sync())
        XCTAssertEqual(try fact(one), digest(other, "edited again"))
        try await assertSame(one, other)
    }

    func testOnlyOnePictureCanHaveTheSameContent() throws {
        func side(_ photo: String, _ fact: String) throws -> (photo: JObject?, fact: JObject?) { (try JSONParser.parse(photo).object, try JSONParser.parse(fact).object) }
        let photo = #"{"photos": {"cloud": "CLOUD-0001:001:x", "local": "LOCAL-1/L0/001"}, "caption": "A"}"#, same = #"{"photos": {"cloud": "CLOUD-0001:001:x"}}"#
        let edited = #"{"digest": "a", "revisions": {"revision": "1", "contentRevision": "c"}}"#
        XCTAssertTrue(PushedFacts.haveSameContent(try side(photo, edited), try side(same, #"{"digest": "b", "revisions": {"revision": "2", "contentRevision": "c"}}"#)))
        XCTAssertFalse(PushedFacts.haveSameContent(try side(photo, edited), try side(same, #"{"digest": "a", "revisions": {"revision": "1", "contentRevision": "d"}}"#)))
        // Another photo that was edited at the same time.
        XCTAssertFalse(PushedFacts.haveSameContent(try side(photo, edited), try side(#"{"photos": {"cloud": "CLOUD-0002:001:x"}}"#, edited)))
        XCTAssertFalse(PushedFacts.haveSameContent(try side(photo, edited), try side(#"{"path": "photos/a.jpg"}"#, edited)))
        // Without a content revision on both sides the digest tells.
        XCTAssertTrue(PushedFacts.haveSameContent(try side(photo, edited), try side(same, #"{"digest": "a", "revisions": {"revision": "2"}}"#)))
        XCTAssertFalse(PushedFacts.haveSameContent(try side(photo, edited), try side(same, #"{"digest": "b", "revisions": {"revision": "1"}}"#)))
    }
}
