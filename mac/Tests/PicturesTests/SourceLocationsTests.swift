import XCTest
@testable import ImageFlowLocations
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary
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

    /// What was taken for a conversion that did not happen gives way to what the book says by the one that does, unless the user has located the source since.
    func testPlacesOfAConversionThatDidNotHappen() throws {
        let a = try file("a.jpg"), b = try file("b.jpg"), c = try file("c.jpg"), key = "photo:a"
        func grants(_ path: String) throws -> Data { try JSONSerialization.data(withJSONObject: [key: ["path": path]]) }
        var known = try SourceLocations(nil, approvals: grants(a.path))
        known.take(paths: [key: a.path], photos: [:])
        // Linked to another file in ImageFlow 1.1.
        let early = try SourceLocations(known.file(), approvals: grants(b.path))
        XCTAssertEqual([early.allowed(key, at: a.path)?.place.path, early.allowed(key, at: b.path)?.place.path, early.allowed(key, at: c.path)?.place.path], [a.path, b.path, nil])
        for (path, place, hint) in [(a.path, a.path, nil), (b.path, b.path, nil), (c.path, nil, c.path)] as [(String, String?, String?)] {
            var again = early
            again.take(paths: [key: path], photos: [:])
            XCTAssertEqual([again.path(of: key), again.unapproved[key]], [place, hint])
        }
        // So with the photos of Apple Photos.
        var one = SourceLocations(), noted: SourceLocations
        one.take(paths: [:], photos: ["p": "L1", "q": "L1", "r": "L1"])
        one = try SourceLocations(one.file())
        noted = one
        noted.note(photos: ["p": "L3"])
        for (known, name) in [(one, "L2"), (noted, "L3")] {
            var again = known
            again.take(paths: [:], photos: ["p": "L2", "q": "L1"])
            XCTAssertEqual(again.photos, ["p": name, "q": "L1"])
        }

        // In the book itself by now.
        var none = early
        none.take(paths: [:], photos: [:])
        XCTAssertEqual(none.entries, [:])

        // Located in this app, or converted: older manifests that come back do not change it.
        var located = early, settled = early
        located.grant(c, to: key)
        XCTAssertTrue(settled.settle())
        XCTAssertFalse(settled.settle())
        for (known, path) in [(located, c.path), (settled, a.path)] {
            var again = try SourceLocations(known.file(), approvals: grants(b.path))
            XCTAssertEqual(again.allowed(key, at: b.path)?.place.path, path)
            again.take(paths: [key: b.path], photos: [:])
            XCTAssertEqual(again.path(of: key), path)
        }
    }

    /// Another version of the book, as a book of its own, has the places of the sources that it calls the same.
    func testWhatACopyOfAnotherVersionKnows() throws {
        var known = SourceLocations()
        for name in ["a", "b", "c", "d"] { known.grant(try file(name + ".jpg"), to: "photo:" + name) }
        known.grant(folder: outside)
        known.note(photos: ["p": "L"])
        let names = ["photo:a": "a.jpg", "photo:b": "other.jpg", "photo:c": "c.jpg", "photo:new": "a.jpg"], shared = known.shared(with: names, own: ["photo:a": "a.jpg", "photo:b": "b.jpg"])
        XCTAssertEqual(shared.entries, known.entries.filter { ["photo:a", "photo:c"].contains($0.key) }, "b is another file there, the book has c no more, and the version has no d")
        XCTAssertEqual([shared.folders.count, shared.photos.count, shared.unapproved.count], [0, 0, 0])
    }

    /// Of a book of format 8 whose state has only `approvals.json`: the key and the name have to agree, or the path that is known from the conversion.
    func testGrantsAreTakenOverByTheirKeys() throws {
        let a = try file("a.jpg"), b = try file("b.jpg"), t = try file("t.csv")
        let grants = try JSONSerialization.data(withJSONObject: ["photo:a": ["path": a.path], "photo:b": ["path": b.path], "photo:gone": ["path": "/x/gone.jpg"], "file:t": ["path": t.path, "accept": [".csv"]], "trust:book": ["path": "trusted"]])
        let names = ["photo:a": "a.jpg", "photo:b": "other.jpg", "file:t": "t.csv", "photo:new": "a.jpg"]
        for follows in [false, true] {
            var known = try SourceLocations(nil, approvals: grants)
            known.takeGrants(for: names, follows: follows)
            XCTAssertEqual(known.entries.keys.sorted(), ["file:t", "photo:a"], "b is linked to another file since, and new was never allowed")
            XCTAssertEqual(known.accept("file:t"), [".csv"])
            XCTAssertEqual(known.entries["photo:a"]?.place.data != nil, follows)
        }
        // The conversion has seen that the grant is for another file of that name.
        var known = try SourceLocations(nil, approvals: grants)
        known.take(paths: ["photo:a": "/elsewhere/a.jpg"], photos: [:])
        known = try SourceLocations(known.file(), approvals: grants)
        known.takeGrants(for: names, follows: true)
        XCTAssertNil(known.allowed("photo:a", at: nil))
        XCTAssertTrue(SourceLocations.isName("a-b.jpg", of: "/x/a\nb.jpg") && !SourceLocations.isName("", of: "/"))
    }

    /// One entry that cannot be read takes no other with it, and is no approval by its path alone.
    func testADamagedEntryIsPassedOver() throws {
        var known = SourceLocations()
        known.grant(try file("a.jpg"), to: "photo:a")
        known.grant(folder: outside)
        known.note(photos: ["p": "L"])
        var written = try XCTUnwrap(JSONSerialization.jsonObject(with: known.file()) as? [String: Any]), sources = try XCTUnwrap(written["sources"] as? [String: Any])
        XCTAssertFalse(known.isIncomplete)
        sources["photo:b"] = ["path": "/b.jpg", "bookmark": "no base64!"]
        sources["photo:c"] = ["bookmark": 1]
        sources["photo:d"] = "text"
        written["sources"] = sources
        written["folders"] = (written["folders"] as? [Any] ?? []) + [1]
        written["photos"] = ["p": ["local": "L"], "q": [:]]
        let read = try SourceLocations(JSONSerialization.data(withJSONObject: written))
        XCTAssertTrue(read.isIncomplete)
        XCTAssertEqual([read.entries, SourceLocations().entries], [known.entries, [:]])
        XCTAssertEqual([read.folders, read.folders], [known.folders, known.folders])
        XCTAssertEqual(read.photos, known.photos)
        XCTAssertEqual(try SourceLocations(read.file()), known)
        XCTAssertTrue(try SourceLocations(Data(#"{"version":1,"sources":[]}"#.utf8)).isIncomplete)
    }

    // MARK: Finding

    /// A name with an umlaut is on the disk as it was written, precomposed or not, and the path of a URL is always decomposed.
    func testNamesWithAccentsAreFound() async throws {
        let store = try store(), libraries = try PictureLibraries(.init(userData: folder.appendingPathComponent("user"), staging: folder.appendingPathComponent("staging"), version: "test", looksUpPlaces: false), photos: PhotosLibrarySource(FakePhotosLibrary(status: "authorized", assets: [])))
        for (at, name) in ["f\u{FC}r.md", "w\u{FC}/plain.md", "fu\u{308}s.md"].enumerated() {
            let path = outside.path + "/\(at)/" + name, parent = String(path.prefix(upTo: path.lastIndex(of: "/")!))
            mkdir(outside.path + "/\(at)", 0o755)
            mkdir(parent, 0o755)
            let made = open(path, O_CREAT | O_WRONLY, 0o644)
            XCTAssertGreaterThanOrEqual(made, 0)
            write(made, "a text", 6)
            close(made)
            let real = try XCTUnwrap(realpath(path, nil))
            XCTAssertTrue(String(cString: real).utf8.elementsEqual(path.utf8), "the disk has the name as written")
            free(real)

            let project = Data(#"{"texts":{"n":{"linked":{"name":"\#(FileName.last(path))"}}}}"#.utf8)
            var taken = try SourceLocations(nil, approvals: JSONSerialization.data(withJSONObject: ["markdown:n": ["path": path]])), granted = SourceLocations()
            taken.take(paths: ["markdown:n": path], photos: [:])
            granted.grant(URL(fileURLWithPath: path), to: "markdown:n")
            for known in [taken, granted, try SourceLocations(granted.file())] {
                let source = try XCTUnwrap(FileSource.all(project: project, photos: Data("{}".utf8), known).first)
                XCTAssertEqual(try Data(contentsOf: source.original(in: book, known)), Data("a text".utf8), name)
                let pictures = libraries.open(facts: nil, record: { _ in }), place = PicturesPlace(folder: book, locations: known, state: nil)
                let copies = await pictures.copies(of: nil, project: project, photos: Data("{}".utf8), place: place, mirrored: { _ in Data?.none }, into: folder, progress: { _, _ in })
                XCTAssertEqual([copies.items.count, copies.missing.count], [1, 0], name)
            }
            // Locate…, and Locate Folder… by the bytes.
            let search = SourceSearch(folder: book.realPath!.path, locations: SourceLocations(), store: store)
            XCTAssertEqual(try search.check(.markdown, "n", at: path, accept: nil).path, path)
            let missing = try XCTUnwrap(FileSource.all(project: project, photos: Data("{}".utf8)).first)
            XCTAssertEqual(search.look(for: [missing], in: outside.path + "/\(at)", digests: ["markdown:n": [PictureHash.sha256(Data("a text".utf8))]]).found.map(\.path), [path])

            // A link in the place of the file, or of its folder, leads elsewhere.
            let source = try XCTUnwrap(FileSource.all(project: project, photos: Data("{}".utf8), granted).first), other = try file("other/" + name)
            unlink(path)
            symlink(other.path, path)
            XCTAssertThrowsError(try source.original(in: book, granted), name)
            unlink(path)
            rmdir(parent)
            symlink(other.deletingLastPathComponent().path, parent)
            XCTAssertThrowsError(try source.original(in: book, granted), name)
        }
    }

    /// What nobody approved before the conversion, as in a copy made by the Finder: Locate Folder… approves what is at its own place, also where nobody knows what was in it.
    func testUnapprovedPlacesServeLocateFolder() throws {
        let start = try file("n.md"), names = ["markdown:n"]
        var known = SourceLocations()
        known.take(paths: ["markdown:n": start.path], photos: [:])
        known = try SourceLocations(known.file())
        XCTAssertEqual([known.entries.count, known.unapproved.count], [0, 1])
        XCTAssertNil(known.allowed("markdown:n", at: nil))
        XCTAssertNil(known.path(of: "markdown:n"))
        XCTAssertEqual(try problem(known)?.0, .unapproved)
        func look(_ known: SourceLocations, _ project: Data) throws -> [String] {
            let search = SourceSearch(folder: book.realPath!.path, locations: known, store: try store()), source = try XCTUnwrap(FileSource.all(project: project, photos: Data("{}".utf8), known).first)
            XCTAssertEqual(search.stillThere([source], digests: ["markdown:n": [PictureHash.sha256(Data("a text".utf8))]]), [], "without the user nothing is approved by its path")
            XCTAssertEqual(search.look(for: [source], inChosen: [outside.path], digests: [:]).found, [])
            return search.look(for: [source], in: outside.path, digests: [:]).found.map(\.key)
        }
        XCTAssertEqual(try look(known, linkedText), names)
        XCTAssertEqual(try look(known, Data(##"{"texts":{"n":{"linked":{"name":"other.md"}}}}"##.utf8)), [], "it is another file by now")
        known.grant(start, to: "markdown:n")
        XCTAssertEqual(known.unapproved, [:])
        XCTAssertNil(try problem(known))
    }

    private let linkedText = Data(##"{"texts":{"n":{"linked":{"name":"n.md"}}}}"##.utf8)
    private func source(_ known: SourceLocations) throws -> FileSource { try XCTUnwrap(FileSource.all(project: linkedText, photos: Data("{}".utf8), known).first) }
    private func problem(_ known: SourceLocations) throws -> (PictureUnavailable, String)? {
        if case .failure(let problem) = try source(known).find(in: book.realPath!.path, known) { return (problem.state, problem.text) }
        return nil
    }

    /// In formats 1 to 7 only `true` links.
    func testAPathInTheBookIsNoLink() throws {
        let own = FileSource.all(project: Data(#"{"texts":{"n":{"path":"texts/a.md","dialect":"obsidian","linked":{}}}}"#.utf8), photos: Data("{}".utf8))
        XCTAssertEqual(own.map(\.isLinked), [false])
        XCTAssertEqual(own.map(\.path), ["texts/a.md"])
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
