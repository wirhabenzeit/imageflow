import XCTest
@testable import ImageFlowPictures

/// The programs of a Mac that a book's pictures and texts can come from, and what is left of them where they cannot run.
final class DesktopProvidersTests: PicturesTestCase {
    /// A book that came from a Mac keeps its Lightroom photos on an iPad: shown by their previews, out of reach, and not on their way for ever.
    func testPhotosOfAnAbsentLightroomAreShownByTheirPreviews() async throws {
        let store = try store(), facts = PictureFactMemory(), digest = String(repeating: "a", count: 64)
        try store.put(digest, testPicture(300, 200))
        let revisions = PictureRevisions(revision: "1")
        facts.record(PictureFact(digest: digest, facts: PictureFacts(width: 300, height: 200), revisions: revisions, verified: "2026-12-02T08:00:00.000Z"), for: "p1")
        let book = BookPictures(providers: [AbsentLightroom()], store: store, facts: facts, staging: folder.appendingPathComponent("staging"))
        let photos = ["p1", "p2"].map { PictureReference(id: $0, locator: .lightroom(catalog: "CATALOG", uuid: "00000000-0000-4000-8000-00000000000" + String($0.last!))) }
        await book.open(photos)
        await book.settle()
        let states = await book.states
        let away = PictureProblem(state: .offline, text: AbsentLightroom.words)
        XCTAssertEqual(states, ["p1": .unavailable(away, fact: facts.fact("p1")), "p2": .unavailable(away, fact: nil)])
        XCTAssertEqual(facts.fact("p1")?.digest, digest, "its preview is still the book's")
        XCTAssertEqual(AbsentLightroom().repairs(for: .offline), [], "there is nothing to open")
        await book.close()
    }

    #if os(macOS)
    func testAMacHasLightroomAndObsidian() throws {
        XCTAssertEqual(LightroomProvider.colors, AbsentLightroom.colors)
        let vault = folder.appendingPathComponent("My Vault"), note = vault.appendingPathComponent("Trips/Day 1.md").path
        XCTAssertNil(Obsidian.address(of: note))
        try FileManager.default.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        let address = try XCTUnwrap(Obsidian.address(of: note))
        XCTAssertTrue(address.absoluteString.hasPrefix("obsidian://open?path=%2F"), address.absoluteString)
        XCTAssertTrue(address.absoluteString.hasSuffix("My%20Vault%2FTrips%2FDay%201.md"), address.absoluteString)
    }
    #endif
}
