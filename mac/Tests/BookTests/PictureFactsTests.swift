import XCTest
@testable import ImageFlowBook

/// `assets-meta.json`, which the session writes beside the book's documents.
final class PictureFactsTests: BookTestCase {
    private func fact(_ digit: Character, _ more: String = "") -> String {
        "{\"camera\":{\"make\":\"X\"},\"digest\":\"\(String(repeating: digit, count: 64))\",\"height\":2,\(more)\"verified\":\"2026-12-23T10:00:00.000Z\",\"width\":3}"
    }
    private func data(_ facts: [String: String]) -> [String: Data] { facts.mapValues { Data($0.utf8) } }
    private func stored(_ folder: URL) throws -> NSDictionary {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: folder.appendingPathComponent("assets-meta.json"))) as? NSDictionary)
    }

    func testFactsAreKeptBesideTheBookAndAreNoEdit() async throws {
        let folder = try makeBook()
        try write("{\"zebra\": {\"kept\": 1.0}, \"version\": 1, \"assets\": {\"one\": \(fact("a", "\"later\":[1],")), \"two\": \(fact("b"))}}", folder, "assets-meta.json")
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Mine"])
        try await session.save()
        try await edit(session, ["texts/intro.md": "Unsaved"])
        let before = await session.current
        await session.record(pictureFacts: data(["one": fact("c", "\"newer\":true,"), "three": fact("d"), "broken": "{"]))

        let file = try stored(folder), assets = try XCTUnwrap(file["assets"] as? [String: NSDictionary])
        XCTAssertEqual(file["zebra"] as? NSDictionary, ["kept": 1.0])
        XCTAssertEqual(Set(assets.keys), ["one", "two", "three"])
        XCTAssertEqual(assets["one"]?["digest"] as? String, String(repeating: "c", count: 64))
        XCTAssertEqual(assets["one"]?["newer"] as? Bool, true)
        XCTAssertEqual(assets["two"]?["digest"] as? String, String(repeating: "b", count: 64))
        XCTAssertEqual(try BookFiles.names(in: folder.path).filter { $0.hasPrefix(BookPath.stagingPrefix) }, [])

        await session.checkOutside()
        let after = await session.current
        XCTAssertEqual(after.snapshot.revision, before.snapshot.revision)
        XCTAssertEqual(after.number, before.number)
        XCTAssertEqual(after.history, before.history)
        XCTAssertEqual(after.durability, before.durability)
        XCTAssertNil(after.outsideChange)
        XCTAssertEqual(after.folderModified, try BookFiles.modified(folder.path))
        // Undo and the save know nothing of it.
        _ = try await session.undo()
        try await session.save()
        XCTAssertEqual(try stored(folder), file)
        await session.close()
        for await event in events(session) { XCTFail("\(event)") }
    }

    func testFactsOfAnotherProgramStayAndANewerFormatIsNotWrittenOver() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        await session.record(pictureFacts: data(["one": fact("a")]))
        try write("{\"assets\": {\"one\": \(fact("b")), \"theirs\": \(fact("c"))}, \"version\": 1}", folder, "assets-meta.json")
        await session.record(pictureFacts: data(["two": fact("d")]))
        let assets = try XCTUnwrap(try stored(folder)["assets"] as? [String: NSDictionary])
        // `one` was written before theirs, and is not put back.
        XCTAssertEqual(assets.mapValues { ($0["digest"] as? String)?.first }, ["one": "b", "theirs": "c", "two": "d"])

        let newer = "{\"version\": 2, \"assets\": []}"
        try write(newer, folder, "assets-meta.json")
        await session.record(pictureFacts: data(["one": fact("a")]))
        XCTAssertEqual(text(folder, "assets-meta.json"), newer)

        for damaged in ["{\"version\": 1, \"assets\": ", "[]", "{\"version\": 1}"] {
            try write(damaged, folder, "assets-meta.json")
            await session.record(pictureFacts: data(["one": fact("a")]))
            XCTAssertEqual((try stored(folder)["assets"] as? NSDictionary)?.count, 1, damaged)
        }
        await session.close()
    }

    /// Another program writes the file between the session's reading and its replacing of it.
    func testAWriteOfAnotherProgramMeanwhileIsNotLost() async throws {
        let folder = try makeBook(), path = folder.path + "/assets-meta.json", theirs = "{\"assets\": {\"theirs\": \(fact("c"))}, \"version\": 1}"
        try write("{\"assets\": {}, \"version\": 1}", folder, "assets-meta.json")
        let isWritten = Box(false)
        try BookFiles.$fault.withValue({ call, name in
            // The flush of the new file, right before it takes its place.
            guard call == .flush, name.contains(BookPath.stagingPrefix), !isWritten.value else { return nil }
            isWritten.value = true
            try? Data(theirs.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            return nil
        }) { XCTAssertTrue(try PictureFactsFile.write(data(["one": fact("a")]), in: folder.path)) }
        XCTAssertEqual(Set(try XCTUnwrap(try stored(folder)["assets"] as? [String: NSDictionary]).keys), ["one", "theirs"])
    }
}
