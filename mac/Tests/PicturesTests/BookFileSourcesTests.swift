import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ImageFlowPictures

/// The photos, texts and parameter files of a book that are files, with real files in a temporary folder.
final class BookFileSourcesTests: PicturesTestCase {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var _readings: [LinkedReading] = [], _linked: Set<String>?, _events: [PictureEvent] = []
        var readings: [LinkedReading] { lock.withLock { _readings } }
        var linked: Set<String>? { lock.withLock { _linked } }
        var changed: Set<String> { lock.withLock { _events.reduce(into: []) { if case .changed(let own) = $1 { $0.formUnion(own.pictures) } } } }
        var linkedChanges: Set<String> { lock.withLock { _events.reduce(into: []) { if case .linked(let own) = $1 { $0.formUnion(own) } } } }
        func forget() { lock.withLock { (_events, _readings) = ([], []) } }
        func add(_ event: PictureEvent) { lock.withLock { _events.append(event) } }
        @Sendable func mirror(_ readings: [LinkedReading], _ linked: Set<String>) async { lock.withLock { _readings += readings; _linked = linked } }
    }
    private var book: URL { folder.appendingPathComponent("Book.imageflow") }
    private var outside: URL { folder.appendingPathComponent("outside") }
    private var state: URL { folder.appendingPathComponent("state") }

    override func setUp() async throws {
        try await super.setUp()
        for own in [book.appendingPathComponent("photos"), outside, state] { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true) }
    }

    private struct Open { let files: BookFileSources; let store: PicturePreviewStore; let facts: PictureFactMemory; let heard: Heard; let listening: Task<Void, Never> }
    private func open(facts: PictureFactMemory = .init(), poll: Duration = .milliseconds(100)) throws -> Open {
        let store = try store(), mailbox = PictureMailbox(), heard = Heard()
        let files = BookFileSources(store: store, facts: facts, mailbox: mailbox, pace: .init(quiet: 0.05, poll: poll, half: .milliseconds(50)), mirror: heard.mirror)
        return Open(files: files, store: store, facts: facts, heard: heard, listening: Task { while let event = await mailbox.next() { heard.add(event) } })
    }
    private func write(_ data: Data, _ url: URL) throws { try data.write(to: url, options: .atomic) }
    private func linked(_ name: String) -> String { outside.realPath!.appendingPathComponent(name).path }
    private func place(allowing keys: [String: String] = [:], accept: [String] = [".csv"]) throws -> PicturesPlace {
        let grants = keys.mapValues { PictureJSON.object(["path": .string($0), "accept": .array(accept.map(PictureJSON.string))]) }
        return PicturesPlace(folder: book, approvals: try PictureJSON.object(grants).data(), state: state)
    }
    private func photo(_ id: String, _ path: String, isLinked: Bool = false) -> FileSource { FileSource(.photo, id, path: path, isLinked: isLinked) }

    func testWhatTheBookSaysOfItsFiles() {
        let photos = Data(#"{"a":{"path":"photos/a.jpg"},"b":{"path":"/x/b.jpg","linked":true},"l":{"lightroom":{"catalog":"12345678","uuid":"12345678"}}}"#.utf8)
        let project = Data(#"{"texts":{"t":"texts/t.md","u":{"path":"/x/u.md","linked":true},"o":{"path":"texts/o.md","dialect":"obsidian"}},"files":{"f":{"path":"/x/f.csv","linked":true}}}"#.utf8)
        XCTAssertEqual(FileSource.all(project: project, photos: photos).map { "\($0.key) \($0.path) \($0.isLinked)" },
                       ["file:f /x/f.csv true", "markdown:o texts/o.md false", "markdown:t texts/t.md false", "markdown:u /x/u.md true", "photo:a photos/a.jpg false", "photo:b /x/b.jpg true"])
    }

    func testFilesAreReadOnceAndNotAgainAtTheNextOpening() async throws {
        let bytes = testPicture(1800, 1200)
        try write(bytes, book.appendingPathComponent("photos/a.jpg"))
        try write(testPicture(300, 200, (0.7, 0.1, 0.1)), outside.appendingPathComponent("b.jpg"))
        let sources = [photo("a", "photos/a.jpg"), photo("b", linked("b.jpg"), isLinked: true)], place = try place(allowing: ["photo:b": linked("b.jpg")])
        let first = try open()
        await first.files.open(sources, at: place)
        // Laid out at once.
        let before = await first.files.report("a")
        let size = before?.fact.flatMap { try? PictureJSON(parsing: $0) }
        XCTAssertEqual(size?["width"]?.integer, 1800)
        await eventually("both are read") { await first.files.states.values.allSatisfy(\.isAvailable) }
        let fact = try XCTUnwrap(first.facts.fact("a"))
        // As of every file: the name is of its own bytes, and there is no revision.
        XCTAssertEqual(fact.digest, PictureHash.sha256(bytes))
        XCTAssertNil(fact.revisions)
        let preview = try XCTUnwrap(first.store.bytes(fact.digest))
        XCTAssertEqual(PicturePreview.pixelSize(preview)?.width, 1400)
        let modified = await first.files.report("a")?.modified
        XCTAssertNotNil(modified)
        await first.files.close()

        let stored = names(first.store.folder), stamps = stored.map { FileStamp(first.store.folder.appendingPathComponent($0))?.inode }
        let second = try open(facts: first.facts)
        await second.files.open(sources, at: place)
        let reads = await second.files.reads, all = await second.files.states.values.allSatisfy(\.isAvailable)
        XCTAssertEqual(reads, 0)
        XCTAssertTrue(all)
        XCTAssertEqual(stored.map { FileStamp(first.store.folder.appendingPathComponent($0))?.inode }, stamps)
        await second.files.close()
        // Without its preview it is read once more, and has the same name.
        for name in stored { unlink(first.store.folder.appendingPathComponent(name).path) }
        let third = try open(facts: first.facts)
        await third.files.open(sources, at: place)
        let pending = await third.files.report("a")?.state
        XCTAssertEqual(pending, .pending)
        await eventually("they are back") { await third.files.states.values.allSatisfy(\.isAvailable) }
        XCTAssertEqual(third.facts.fact("a"), fact)
        await third.files.close()
    }

    func testAChangedFileIsReadAgainAndAMissingOneComesBack() async throws {
        let file = outside.appendingPathComponent("b.jpg")
        try write(testPicture(300, 200), file)
        let own = try open()
        await own.files.open([photo("b", linked("b.jpg"), isLinked: true)], at: try place(allowing: ["photo:b": linked("b.jpg")]))
        await eventually("it is read") { await own.files.states["b"]?.isAvailable == true }
        let first = own.facts.fact("b")?.digest
        own.heard.forget()
        try write(testPicture(200, 300, (0.9, 0.2, 0.2)), file)
        await eventually("the other one is read") { own.facts.fact("b").map { $0.digest != first } == true }
        XCTAssertEqual(own.facts.fact("b")?.facts.height, 300)
        await eventually("told") { own.heard.changed == ["b"] }

        let away = outside.appendingPathComponent("away.jpg"), reads = await own.files.reads
        try FileManager.default.moveItem(at: file, to: away)
        await eventually("missed") { await own.files.report("b")?.state == .missing }
        let missing = await own.files.report("b")
        XCTAssertEqual(missing?.problem, "Original missing: " + linked("b.jpg"))
        XCTAssertNotNil(missing?.fact, "the last preview stands in")
        try FileManager.default.moveItem(at: away, to: file)
        await eventually("back") { await own.files.report("b")?.state == .available }
        let after = await own.files.reads
        // The rename changes the stamp of the file, so it is looked into again, but shown at once.
        XCTAssertLessThanOrEqual(after, reads + 1)
        await own.files.close()
    }

    func testAFolderThatIsAwayAndComesBack() async throws {
        let disk = outside.appendingPathComponent("disk"), away = outside.appendingPathComponent("away")
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        for n in 1...3 { try write(testPicture(300, 200, (Double(n) / 4, 0.3, 0.3)), away.appendingPathComponent("\(n).jpg")) }
        let own = try open(), paths = (1...3).map { linked("disk/\($0).jpg") }
        await own.files.open(paths.enumerated().map { photo("p\($0.offset)", $0.element, isLinked: true) },
                             at: try place(allowing: Dictionary(uniqueKeysWithValues: paths.enumerated().map { ("photo:p\($0.offset)", $0.element) })))
        let states = await own.files.states.values.map(\.problem?.state)
        XCTAssertEqual(states, [.missing, .missing, .missing])
        try FileManager.default.moveItem(at: away, to: disk)
        await eventually("all are there") { await own.files.states.values.allSatisfy(\.isAvailable) }
        await own.files.close()
    }

    func testNothingIsReadThatTheUserDidNotAllow() async throws {
        try write(testPicture(300, 200), outside.appendingPathComponent("b.jpg"))
        try write(Data("# Secret".utf8), outside.appendingPathComponent("t.md"))
        try write(Data("a,b".utf8), outside.appendingPathComponent("f.csv"))
        symlink(outside.path, folder.appendingPathComponent("link").path)
        symlink(outside.appendingPathComponent("b.jpg").path, book.appendingPathComponent("photos/out.jpg").path)
        let through = folder.realPath!.appendingPathComponent("link/b.jpg").path
        let own = try open()
        let sources = [photo("none", linked("b.jpg"), isLinked: true), photo("other", linked("b.jpg"), isLinked: true), photo("link", through, isLinked: true),
                       photo("out", "photos/out.jpg"), photo("up", "photos/../../outside/b.jpg"), FileSource(.markdown, "t", path: linked("t.md"), isLinked: true),
                       FileSource(.file, "f", path: linked("f.csv"), isLinked: true)]
        // Another path than the approved one, a folder that has become a link, and an extension the parameter does not take.
        await own.files.open(sources, at: try place(allowing: ["photo:other": linked("c.jpg"), "photo:link": through, "file:f": linked("f.csv")], accept: [".gpx"]))
        let states = await own.files.states.mapValues { $0.problem?.state }
        XCTAssertEqual(states, ["none": .unapproved, "other": .unapproved, "link": .unapproved, "out": .unreadable, "up": .unreadable])
        let documents = await own.files.documents
        XCTAssertEqual(documents.mapValues(\.state), ["markdown:t": .unapproved, "file:f": .unapproved])
        XCTAssertNil(documents["markdown:t"]?.contents)
        let reads = await own.files.reads
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(names(own.store.folder), [])
        // Allowed now.
        await own.files.open(sources, at: try place(allowing: ["photo:none": linked("b.jpg"), "markdown:t": linked("t.md"), "file:f": linked("f.csv")]))
        await eventually("it is read") { await own.files.states["none"]?.isAvailable == true }
        let text = await own.files.documents["markdown:t"]?.contents
        XCTAssertEqual(text, Data("# Secret".utf8))
        await own.files.close()
    }

    func testLinkedTextsAndFilesAreHandedToTheMirror() async throws {
        let text = outside.appendingPathComponent("t.md")
        try write(Data("One".utf8), text)
        try write(Data("a,b".utf8), outside.appendingPathComponent("f.csv"))
        let own = try open(), sources = [FileSource(.markdown, "t", path: linked("t.md"), isLinked: true), FileSource(.file, "f", path: linked("f.csv"), isLinked: true),
                                         FileSource(.markdown, "mine", path: "texts/mine.md", isLinked: false)]
        let place = try place(allowing: ["markdown:t": linked("t.md"), "file:f": linked("f.csv")])
        await own.files.open(sources, at: place)
        await own.files.flush()
        XCTAssertEqual(own.heard.linked, ["markdown:t", "file:f"])
        XCTAssertEqual(own.heard.readings, [LinkedReading(key: "file:f", path: linked("f.csv"), contents: Data("a,b".utf8)), LinkedReading(key: "markdown:t", path: linked("t.md"), contents: Data("One".utf8))])
        own.heard.forget()
        try write(Data("Two".utf8), text)
        await eventually("the change is told") { own.heard.linkedChanges == ["markdown:t"] }
        await own.files.flush()
        XCTAssertEqual(own.heard.readings.map(\.contents), [Data("Two".utf8)])
        own.heard.forget()
        // Written again as it was: nothing to tell.
        try write(Data("Two".utf8), text)
        try unlinkFile("f.csv")
        await eventually("the other is gone") { own.heard.linkedChanges == ["file:f"] }
        let problem = await own.files.documents["file:f"]?.problem
        XCTAssertEqual(problem, "Original missing: " + linked("f.csv"))
        let asked = ["markdown:t": linked("t.md"), "file:f": linked("f.csv")], unreadable = await own.files.unreadable(asked)
        XCTAssertEqual(unreadable, ["file:f"])
        // At another place, or in no book that is followed, nobody has looked.
        let unknown = await own.files.unreadable(["file:f": linked("g.csv"), "file:g": linked("g.csv")], within: .milliseconds(50))
        XCTAssertEqual(unknown, [])
        // Its copy stays, as long as it is linked.
        XCTAssertEqual(own.heard.linked, ["markdown:t", "file:f"])
        await own.files.open([sources[0]], at: place)
        await own.files.flush()
        XCTAssertEqual(own.heard.linked, ["markdown:t"])
        await own.files.close()
    }
    /// A page may be drawn before the files were looked for: it has the text as missing then, and has to hear that it is there.
    func testATextThatIsFoundAfterItWasAskedForIsTold() async throws {
        try write(Data("One".utf8), outside.appendingPathComponent("t.md"))
        try write(Data("Two".utf8), outside.appendingPathComponent("u.md"))
        let own = try open(), sources = ["t", "u"].map { FileSource(.markdown, $0, path: linked($0 + ".md"), isLinked: true) }
        let place = try place(allowing: ["markdown:t": linked("t.md"), "markdown:u": linked("u.md")])
        await own.files.open([sources[0]], at: place)
        let early = await own.files.linked()
        XCTAssertEqual([early["markdown:t"]?.state, early["markdown:u"]?.state], [.available, nil])
        XCTAssertEqual(own.heard.linkedChanges, [], "nobody had drawn it")
        await own.files.open(sources, at: place)
        await eventually("the new text is told") { own.heard.linkedChanges == ["markdown:u"] }
        await own.files.close()
    }
    private func unlinkFile(_ name: String) throws { try FileManager.default.removeItem(at: outside.appendingPathComponent(name)) }

    func testWhatIsNoPictureSaysSoAndIsNotReadAgainAndAgain() async throws {
        let file = book.appendingPathComponent("photos/a.jpg")
        try write(Data("no picture".utf8), file)
        let whole = testPicture(600, 400)
        try write(whole.prefix(whole.count / 2), book.appendingPathComponent("photos/half.jpg"))
        let own = try open(), sources = [photo("a", "photos/a.jpg"), photo("half", "photos/half.jpg"), photo("gone", "photos/gone.jpg")]
        await own.files.open(sources, at: try place())
        let states = await own.files.states.mapValues { $0.problem?.text }
        XCTAssertEqual(states["a"], PhotoFile.unsupported.text)
        XCTAssertEqual(states["gone"], "Missing book file: photos/gone.jpg")
        // Drawn as far as it goes, as it always was.
        await eventually("the half one") { await own.files.states["half"]?.isAvailable == true }
        let reads = await own.files.reads
        try? await Task.sleep(for: .milliseconds(400))
        let later = await own.files.reads
        XCTAssertEqual(reads, later)
        try write(whole, file)
        await eventually("mended") { await own.files.states["a"]?.isAvailable == true }
        await own.files.close()
    }

    func testChangesWaitWhileTheUserEdits() async throws {
        let file = book.appendingPathComponent("photos/a.jpg")
        try write(testPicture(300, 200), file)
        let own = try open()
        await own.files.open([photo("a", "photos/a.jpg")], at: try place())
        await eventually("read") { await own.files.states["a"]?.isAvailable == true }
        await eventually("told") { own.heard.changed == ["a"] }
        own.heard.forget()
        await own.files.setEditing(true)
        let first = own.facts.fact("a")?.digest
        try write(testPicture(300, 200, (0.9, 0.2, 0.2)), file)
        await eventually("read") { own.facts.fact("a")?.digest != first }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(own.heard.changed, [])
        await own.files.setEditing(false)
        await eventually("told") { own.heard.changed == ["a"] }
        await own.files.close()
    }

    func testWhatAPhotoSaysOfItself() throws {
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(testPicture(600, 400) as CFData, nil)!, 0, nil)!
        func written(_ properties: [CFString: Any], _ type: UTType = .jpeg) throws -> PictureFacts {
            let file = folder.appendingPathComponent(UUID().uuidString + ".jpg"), to = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(to, image, properties as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(to))
            return try XCTUnwrap(PhotoFile.facts(of: file))
        }
        for type in [UTType.jpeg, .heic] {
            let facts = try written([kCGImagePropertyOrientation: 6,
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:05:04 09:08:07", kCGImagePropertyExifOffsetTimeOriginal: "+02:00"],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "NIKON ", kCGImagePropertyTIFFModel: "Z 6"],
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 44.5, kCGImagePropertyGPSLatitudeRef: "S", kCGImagePropertyGPSLongitude: 7.25, kCGImagePropertyGPSLongitudeRef: "E"]], type)
            XCTAssertEqual([facts.width, facts.height], [400, 600], type.identifier)
            XCTAssertEqual(facts.captured, PictureCapture(dateTime: "2026-05-04T09:08:07", offset: "+02:00"))
            XCTAssertEqual([facts.cameraMake, facts.cameraModel], ["NIKON", "Z 6"])
            XCTAssertEqual(try XCTUnwrap(facts.latitude), -44.5, accuracy: 1e-6)
            XCTAssertEqual(try XCTUnwrap(facts.longitude), 7.25, accuracy: 1e-6)
        }
        XCTAssertNil(try written([:]).captured)
        XCTAssertEqual(["0000:00:00 00:00:00", "2026:02:29 10:00:00", "2024:02:29 10:00:00", "2024:02:29 24:00:00", ""].map(PhotoFile.dateTime), [nil, nil, "2024-02-29T10:00:00", nil, nil])
        XCTAssertEqual(["+14:00", "+14:30", "-12:00", "-13:00", "-00:00", "02:00"].map(PhotoFile.offset), ["+14:00", nil, "-12:00", nil, "+00:00", nil])
    }
}
