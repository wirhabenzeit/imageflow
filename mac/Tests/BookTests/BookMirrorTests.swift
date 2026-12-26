import XCTest
@testable import ImageFlowBook

/// The copies of linked texts and parameter files in the book.
final class BookMirrorTests: BookTestCase {
    private func reading(_ key: String, _ path: String, _ text: String) -> MirrorReading { MirrorReading(key: key, path: path, contents: Data(text.utf8)) }
    private func index(_ folder: URL) throws -> String { String(decoding: try Data(contentsOf: folder.appendingPathComponent("mirror.json")), as: UTF8.self) }

    func testTheFilesAreElectrons() throws {
        let folder = try makeBook(), day = Date(timeIntervalSince1970: 1_766_000_000)
        XCTAssertTrue(try BookMirror.write([reading("markdown:tx-1", "/x/Note.MD", "One"), reading("file:data", "/x/track.GPX", "Two"), reading("file:.up", "/x/a.b", "Three"),
                                            reading("file:gone", "/x/a.b", "Four")], linked: ["markdown:tx-1", "file:data", "file:.up"], in: folder.path, now: day))
        XCTAssertEqual(try index(folder), """
            {
              "sources": {
                "file:data": {
                  "digest": "\(BookFiles.digest(Data("Two".utf8)))",
                  "ext": ".gpx",
                  "observed": "2025-12-17T19:33:20.000Z"
                },
                "markdown:tx-1": {
                  "digest": "\(BookFiles.digest(Data("One".utf8)))",
                  "ext": ".md",
                  "observed": "2025-12-17T19:33:20.000Z"
                }
              },
              "version": 1
            }

            """)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("mirror/texts/tx-1.md"), encoding: .utf8), "One")
        XCTAssertEqual(BookMirror.copy(of: "file:data", in: folder)?.contents, Data("Two".utf8))
        XCTAssertEqual(try BookFiles.names(in: folder.path + "/mirror/files"), ["data.gpx"])
        // The same again, later.
        XCTAssertFalse(try BookMirror.write([reading("file:data", "/x/track.GPX", "Two")], linked: ["markdown:tx-1", "file:data"], in: folder.path))
        // One that is linked no longer.
        XCTAssertTrue(try BookMirror.write([], linked: ["file:data"], in: folder.path))
        XCTAssertNil(BookMirror.copy(of: "markdown:tx-1", in: folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path + "/mirror/texts/tx-1.md"))
        // Other bytes in the file than the index says count as none.
        try write("Changed", folder, "mirror/files/data.gpx")
        XCTAssertNil(BookMirror.copy(of: "file:data", in: folder))
    }

    /// A copy of another Mac was chosen for the one there was. Meanwhile this Mac has read its original.
    func testACopyThatHasChangedSinceIsNotReplaced() throws {
        let folder = try makeBook(), theirs = Data("Theirs".utf8)
        func copy(replacing text: String?) -> MirrorCopy {
            let entry = "{\"digest\":\"\(BookFiles.digest(theirs))\",\"ext\":\".md\",\"observed\":\"2026-12-01T10:00:00.000Z\"}"
            return MirrorCopy(key: "markdown:a", entry: Data(entry.utf8), contents: theirs, replacing: text.map { BookFiles.digest(Data($0.utf8)) })
        }
        XCTAssertTrue(try BookMirror.write([reading("markdown:a", "/x/a.md", "Two")], linked: ["markdown:a"], in: folder.path))
        for before in ["One", nil] {
            XCTAssertEqual(try BookMirror.take([copy(replacing: before)], in: folder.path), [])
            XCTAssertEqual(BookMirror.copy(of: "markdown:a", in: folder)?.contents, Data("Two".utf8))
        }
        XCTAssertEqual(try BookMirror.take([copy(replacing: "Two")], in: folder.path), ["markdown:a"])
        XCTAssertEqual(BookMirror.copy(of: "markdown:a", in: folder)?.contents, theirs)
    }

    func testANewerIndexAndAFolderElsewhereAreLeftAlone() throws {
        let folder = try makeBook()
        try write("{\"version\":2,\"sources\":{}}", folder, "mirror.json")
        XCTAssertFalse(try BookMirror.write([reading("markdown:a", "/x/a.md", "One")], linked: ["markdown:a"], in: folder.path))
        XCTAssertEqual(try index(folder), "{\"version\":2,\"sources\":{}}")
        try write("{", folder, "mirror.json")
        let elsewhere = work.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        XCTAssertEqual(symlink(elsewhere.path, folder.path + "/mirror"), 0)
        XCTAssertFalse(try BookMirror.write([reading("markdown:a", "/x/a.md", "One")], linked: ["markdown:a"], in: folder.path))
        XCTAssertEqual(try BookFiles.names(in: elsewhere.path), [])
    }

    func testTheSessionWritesThemAndItIsNoEdit() async throws {
        let folder = try makeBook()
        let session = try await open(folder), before = await session.current
        await session.record(mirror: [reading("markdown:a", "/x/a.md", "One")], linked: ["markdown:a"])
        XCTAssertEqual(BookMirror.copy(of: "markdown:a", in: folder)?.contents, Data("One".utf8))
        await session.checkOutside()
        let after = await session.current
        XCTAssertEqual(after.number, before.number)
        XCTAssertEqual(after.folderModified, try BookFiles.modified(folder.path))
        await session.close()
        await session.record(mirror: [], linked: [])
        XCTAssertNotNil(BookMirror.copy(of: "markdown:a", in: folder))
        for await event in events(session) { XCTFail("\(event)") }
    }
}
