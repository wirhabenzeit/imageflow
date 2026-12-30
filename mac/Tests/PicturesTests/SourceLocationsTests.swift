import XCTest
@testable import ImageFlowLocations
@testable import ImageFlowPictures

/// Where the linked files of a book are on this Mac (`locations.json`), and the bookmarks that follow them, with real files.
final class SourceLocationsTests: PicturesTestCase {
    private var book: URL { folder.appendingPathComponent("Book.imageflow") }
    private var outside: URL { folder.realPath!.appendingPathComponent("outside") }

    override func setUp() async throws {
        try await super.setUp()
        for own in [book.appendingPathComponent("photos"), outside] { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true) }
    }
    private func file(_ name: String, _ text: String = "a text") throws -> URL {
        let url = outside.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    private func move(_ from: URL, _ to: URL) throws {
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: from, to: to)
    }

    // MARK: Bookmarks

    func testABookmarkFollowsItsFile() throws {
        let start = try file("a.md"), moved = outside.appendingPathComponent("sub/b.md"), bookmark = FileBookmark(start)
        XCTAssertEqual(bookmark.resolve(), FileBookmark.Resolved(url: start, isStale: false))
        try move(start, moved)
        XCTAssertEqual(bookmark.resolve(), FileBookmark.Resolved(url: moved, isStale: true))
        XCTAssertEqual(FileBookmark(moved).resolve(), FileBookmark.Resolved(url: moved, isStale: false), "renewed")
        // A program saves by putting a new file in the place of the old one.
        let again = FileBookmark(moved)
        try Data("newer".utf8).write(to: moved, options: .atomic)
        XCTAssertEqual(again.resolve()?.url, moved)
        try FileManager.default.removeItem(at: moved)
        XCTAssertNil(again.resolve())
        XCTAssertNil(FileBookmark(data: nil, path: start.path).resolve())
        XCTAssertNil(FileBookmark(data: Data("no bookmark".utf8), path: start.path).resolve())
        XCTAssertNil(FileBookmark(outside.appendingPathComponent("none.md")).data)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ call: String) { lock.withLock { all.append(call) } }
        var list: [String] { lock.withLock { all } }
    }
    func testAccessIsStartedAndStoppedOnlyInASandbox() throws {
        struct Stop: Error {}
        let calls = Calls(), bookmark = FileBookmark(try file("a.md"))
        func scope(_ isNeeded: Bool) -> SecurityScope { SecurityScope(isNeeded: isNeeded, start: { _ in calls.add("start"); return true }, stop: { _ in calls.add("stop") }) }
        XCTAssertNotNil(bookmark.access(scope(false)) { $0 })
        XCTAssertNotNil(FileBookmark(outside, readOnly: true, scope(false)).data)
        XCTAssertEqual(calls.list, [])
        // A plain bookmark does not resolve with a security scope, so the token is made of what it leads to.
        let found = try XCTUnwrap(bookmark.resolve())
        do {
            let access = FileAccess(found, scope(true))
            XCTAssertThrowsError(try withExtendedLifetime(access) { calls.add("body"); throw Stop() })
        }
        XCTAssertEqual(calls.list, ["start", "body", "stop"])
        do { _ = FileAccess(found, SecurityScope(isNeeded: true, start: { _ in false }, stop: { _ in calls.add("stop") })) }
        XCTAssertEqual(calls.list.count, 3, "what was not started is not stopped")
    }

    /// A second caller would forget one of the rules sooner or later: no question to the user, nothing in the Trash, access that ends.
    func testNothingElseMakesOrResolvesBookmarks() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardizedFileURL
        let calls = ["bookmarkData(", "resolvingBookmarkData", "startAccessingSecurityScopedResource", "stopAccessingSecurityScopedResource"]
        var found: Set<String> = []
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)) where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if calls.contains(where: text.contains) { found.insert(url.lastPathComponent) }
        }
        XCTAssertEqual(found, ["FileBookmark.swift"])
    }

    // MARK: The store

    func testTheFileIsReadAsItWasWritten() throws {
        var known = SourceLocations()
        known.grant(try file("a.jpg"), to: "photo:a")
        known.grant(try file("t.csv"), to: "file:t", accept: [".csv", ".tsv"])
        known.grant(folder: outside)
        known.note(photos: ["p": "LOCAL-1/L0/001"])
        XCTAssertEqual(try SourceLocations(known.file()), known)
        XCTAssertEqual(known.path(of: "photo:a"), outside.appendingPathComponent("a.jpg").path)
        XCTAssertEqual(known.accept("file:t"), [".csv", ".tsv"])
        // One of a later version is not taken for an empty one.
        XCTAssertThrowsError(try SourceLocations(Data(#"{"version":2}"#.utf8))) { XCTAssertEqual($0 as? SourceLocations.Problem, .newer) }
        XCTAssertThrowsError(try SourceLocations(Data("{".utf8))) { XCTAssertEqual($0 as? SourceLocations.Problem, .damaged) }
        for index in 0..<10 { known.grant(folder: outside.appendingPathComponent("f\(index)")) }
        XCTAssertEqual(known.folders.map { ($0.path as NSString).lastPathComponent }, (2..<10).map { "f\($0)" })
    }

    /// What a book of formats 1 to 7 has goes over with its conversion, but nothing that the user has not approved for just this path.
    func testWhatALegacyBookKnowsIsTakenOver() throws {
        let a = try file("a.jpg"), b = try file("b.jpg"), t = try file("t.csv")
        let grants = try JSONSerialization.data(withJSONObject: ["photo:a": ["path": a.path], "photo:b": ["path": "/other/b.jpg"], "file:t": ["path": t.path, "accept": [".csv"]],
                                                                 "folder:" + outside.path: ["path": outside.path], "trust:book": ["path": "trusted"]])
        var known = try SourceLocations(nil, approvals: grants)
        XCTAssertNotNil(known.allowed("photo:a", at: a.path))
        XCTAssertNil(known.allowed("photo:a", at: nil), "a book of format 8 has no path, and `approvals.json` counts for none")
        XCTAssertNil(known.allowed("photo:b", at: b.path))
        known.take(paths: ["photo:a": a.path, "photo:b": b.path, "file:t": t.path], photos: ["p": "L"])
        XCTAssertEqual(known.entries.keys.sorted(), ["file:t", "photo:a"])
        XCTAssertTrue(known.entries.values.allSatisfy { $0.place.data != nil })
        XCTAssertEqual([known.accept("file:t") ?? [], known.folders.map(\.path), [known.photos["p"] ?? ""]], [[".csv"], [outside.path], ["L"]])
        XCTAssertEqual(try SourceLocations(known.file()), known, "nothing of it is only in `approvals.json`")
    }

    // MARK: Finding

    private let linkedText = Data(##"{"texts":{"n":{"linked":{"name":"n.md"}}}}"##.utf8)
    private func source(_ known: SourceLocations) throws -> FileSource { try XCTUnwrap(FileSource.all(project: linkedText, photos: Data("{}".utf8), known).first) }
    private func problem(_ known: SourceLocations) throws -> (PictureUnavailable, String)? {
        if case .failure(let problem) = try source(known).find(in: book.realPath!.path, known) { return (problem.state, problem.text) }
        return nil
    }

    func testAnOriginalIsFoundThroughItsBookmark() throws {
        let start = try file("n.md"), moved = outside.appendingPathComponent("sub/m.md")
        var known = SourceLocations()
        XCTAssertEqual(try problem(known)?.0, .unapproved)
        XCTAssertTrue(FileSource.isElsewhere(try problem(known)?.1), "nobody located it here")
        known.grant(start, to: "markdown:n")
        XCTAssertEqual(try source(known).original(in: book, known), start)
        try move(start, moved)
        XCTAssertEqual(try source(known).original(in: book, known), moved)
        try FileManager.default.removeItem(at: moved)
        XCTAssertEqual(try problem(known)?.0, .missing)
    }

    /// Another file has the last known path, and the bookmark leads nowhere, as after a Mac was restored: only its bytes say that it is the original.
    func testAnotherFileAtTheLastKnownPathIsNotTaken() throws {
        let place = try file("n.md", "the original"), grant = SourceGrantFile(bookmark: Data("lost".utf8), path: place.path)
        let known = try SourceLocations(try grant.file("markdown:n")), digest = PictureHash.sha256(Data("the original".utf8))
        XCTAssertEqual(try problem(known)?.0, .unapproved)
        XCTAssertFalse(FileSource.isElsewhere(try problem(known)?.1))
        let search = SourceSearch(folder: book.realPath!.path, locations: known, store: try store())
        XCTAssertEqual(search.stillThere([try source(known)], digests: [:]), [], "nobody knows what was in it")
        let back = search.stillThere([try source(known)], digests: ["markdown:n": [digest]])
        XCTAssertEqual(back.map(\.path), [place.path])
        XCTAssertEqual(back.map(\.isGone), [true])
        try Data("another".utf8).write(to: place)
        XCTAssertEqual(search.stillThere([try source(known)], digests: ["markdown:n": [digest]]), [])
        XCTAssertThrowsError(try source(known).original(in: book, known))
    }
    private struct SourceGrantFile {
        let bookmark: Data, path: String
        func file(_ key: String) throws -> Data { try JSONSerialization.data(withJSONObject: ["version": 1, "sources": [key: ["bookmark": bookmark.base64EncodedString(), "path": path]]]) }
    }

    /// The bookmark is renewed once a file has moved, by whoever hears of it.
    func testAMovedOriginalIsTold() async throws {
        let start = try file("n.md"), moved = outside.appendingPathComponent("sub/m.md"), mailbox = PictureMailbox()
        var known = SourceLocations()
        known.grant(start, to: "markdown:n")
        try move(start, moved)
        let files = BookFileSources(store: try store(), facts: PictureFactMemory(), mailbox: mailbox, pace: .init(quiet: 0.05, poll: .milliseconds(100), half: .milliseconds(50)), mirror: { _, _ in })
        await files.open([try source(known)], at: PicturesPlace(folder: book, locations: known, state: nil))
        var told: [FoundOriginal] = []
        while told.isEmpty, let event = await mailbox.next() { if case .renamed(let found) = event { told = found } }
        XCTAssertEqual(told.map(\.path), [moved.path])
        XCTAssertEqual(told.map(\.from), [start.path])
        let read = await files.documents["markdown:n"]
        XCTAssertEqual(read?.file ?? moved, moved)
        await files.close()
    }
}
