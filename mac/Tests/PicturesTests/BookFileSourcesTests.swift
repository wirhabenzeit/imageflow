import ImageIO
import UniformTypeIdentifiers
import XCTest
import ImageFlowLocations
@testable import ImageFlowPictures

/// The photos, texts and parameter files of a book that are files, with real files in a temporary folder.
final class BookFileSourcesTests: PicturesTestCase {
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var _readings: [LinkedReading] = [], _linked: Set<String>?, _events: [PictureEvent] = []
        var readings: [LinkedReading] { lock.withLock { _readings } }
        var linked: Set<String>? { lock.withLock { _linked } }
        var changed: Set<String> { lock.withLock { _events.reduce(into: []) { if case .changed(let own) = $1 { $0.formUnion(own.pictures) } } } }
        var renamed: [FoundOriginal] { lock.withLock { _events.flatMap { event in if case .renamed(let own) = event { return own }; return [] } } }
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
    private func open(facts: PictureFactMemory = .init(), quiet: TimeInterval = 0.05, poll: Duration = .milliseconds(100)) throws -> Open {
        let store = try store(), mailbox = PictureMailbox(), heard = Heard()
        let files = BookFileSources(store: store, facts: facts, mailbox: mailbox, pace: .init(quiet: quiet, poll: poll, half: .milliseconds(50)), mirror: heard.mirror)
        return Open(files: files, store: store, facts: facts, heard: heard, listening: Task { while let event = await mailbox.next() { heard.add(event) } })
    }
    private func write(_ data: Data, _ url: URL) throws { try data.write(to: url, options: .atomic) }
    private func linked(_ name: String) -> String { outside.realPath!.appendingPathComponent(name).path }
    private func place(allowing keys: [String: String] = [:], accept: [String] = [".csv"]) throws -> PicturesPlace {
        let grants = keys.mapValues { PictureJSON.object(["path": .string($0), "accept": .array(accept.map(PictureJSON.string))]) }
        return PicturesPlace(folder: book, locations: try SourceLocations(nil, approvals: try PictureJSON.object(grants).data()), state: state)
    }
    private func photo(_ id: String, _ path: String, isLinked: Bool = false) -> FileSource { FileSource(.photo, id, path: path, isLinked: isLinked) }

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

    /// Every import by a link tells where one more file is, while the photos of the import before are still read.
    func testAPhotoIsReadAlsoWhenTheLocationsChangeMeanwhile() async throws {
        let sources = (0..<4).map { photo("p\($0)", "photos/\($0).jpg") }
        for number in 0..<4 { try write(testPicture(3000, 2000, (Double(number) / 4, 0.1, 0.1)), book.appendingPathComponent("photos/\(number).jpg")) }
        let own = try open()
        await own.files.open(sources, at: try place())
        await eventually("one is being read") { await own.files.reads > 0 }
        await own.files.open(sources, at: try place(allowing: ["photo:other": linked("other.jpg")]))
        await eventually("all are read", within: 10) { await own.files.states.values.allSatisfy(\.isAvailable) }
        for source in sources { XCTAssertNotNil(own.facts.fact(source.id)) }
        await own.files.close()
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
    /// Before the system has told of it: an export begins as soon as a text is saved.
    func testALinkedTextIsKnownAsItWasJustWrittenToWhoeverAsks() async throws {
        let text = outside.appendingPathComponent("t.md")
        try write(Data("One".utf8), text)
        let own = try open(quiet: 600, poll: .seconds(600))
        await own.files.open([FileSource(.markdown, "t", path: linked("t.md"), isLinked: true)], at: try place(allowing: ["markdown:t": linked("t.md")]))
        try write(Data("Two".utf8), text)
        let before = await own.files.linked()["markdown:t"]?.contents
        XCTAssertEqual(before, Data("One".utf8))
        await own.files.readLinked()
        let after = await own.files.linked()["markdown:t"]?.contents
        XCTAssertEqual(after, Data("Two".utf8))
        await eventually("the book is told too") { own.heard.linkedChanges == ["markdown:t"] }
        await own.files.close()
    }

    /// What it held before is not what it holds: whoever asks is told that nobody can say. One that is away is known to be so, as the book has its own copy.
    func testALinkedTextThatCannotBeReadIsNotGivenAsItWas() async throws {
        let text = outside.appendingPathComponent("t.md"), own = try open(quiet: 600, poll: .seconds(600))
        func now() async -> LinkedDocument? { await own.files.linked()["markdown:t"] }
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: text.path) }
        try write(Data("One".utf8), text)
        await own.files.open([FileSource(.markdown, "t", path: linked("t.md"), isLinked: true)], at: try place(allowing: ["markdown:t": linked("t.md")]))
        var unread = await own.files.readLinked()
        XCTAssertEqual(unread, [])

        try write(Data("Two".utf8), text)
        try allow(0o000)
        for _ in 0..<2 {
            unread = await own.files.readLinked()
            XCTAssertEqual(unread.map(\.name), ["t.md"])
            XCTAssertNotNil(unread.first?.problem)
            let document = await now()
            XCTAssertEqual(document?.state, .unreadable)
            XCTAssertNil(document?.contents)
            XCTAssertNil(document?.digest)
        }
        try allow(0o600)
        unread = await own.files.readLinked()
        var document = await now()
        XCTAssertEqual(unread, [])
        XCTAssertEqual(document?.contents, Data("Two".utf8))

        try unlinkFile("t.md")
        unread = await own.files.readLinked()
        document = await now()
        XCTAssertEqual(unread, [])
        XCTAssertEqual(document?.state, .missing)
        await own.files.close()
        unread = await own.files.readLinked()
        XCTAssertEqual(unread.map(\.name), ["t.md"], "Nobody looks any more")
    }

    /// Found without being read: too large, or not to be looked at. Only what is away is known to be so.
    func testALinkedFileThatIsThereAndIsNotReadIsNotKnown() async throws {
        let text = outside.appendingPathComponent("t.md"), file = outside.appendingPathComponent("f.csv"), own = try open(quiet: 600, poll: .seconds(600))
        func states() async -> [PictureReport.State?] { let linked = await own.files.linked(); return ["markdown:t", "file:f"].map { linked[$0]?.state } }
        func allow(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: outside.path) }
        try write(Data("One".utf8), text)
        try write(Data("1,2".utf8), file)
        let places = ["markdown:t": linked("t.md"), "file:f": linked("f.csv")]
        await own.files.open([FileSource(.markdown, "t", path: linked("t.md"), isLinked: true), FileSource(.file, "f", path: linked("f.csv"), isLinked: true)], at: try place(allowing: places))
        var unread = await own.files.readLinked(), now = await states()
        XCTAssertEqual(unread, [])
        XCTAssertEqual(now, [.available, .available])

        // As large as they may be, and a byte more.
        try write(Data(repeating: 65, count: 5 << 20), text)
        try write(Data(repeating: 65, count: 20 << 20), file)
        unread = await own.files.readLinked()
        XCTAssertEqual(unread, [])
        try write(Data(repeating: 65, count: 5 << 20 + 1), text)
        try write(Data(repeating: 65, count: 20 << 20 + 1), file)
        for _ in 0..<2 {
            unread = await own.files.readLinked()
            now = await states()
            XCTAssertEqual(unread.map(\.name), ["f.csv", "t.md"])
            XCTAssertEqual(unread.last?.errorDescription, "“t.md” cannot be read as it is now. It is larger than 5 MB, the most that such a file may have. Try again when it can be read, or locate another file for it.")
            XCTAssertEqual(now, [.unreadable, .unreadable])
        }

        try write(Data("Two".utf8), text)
        try write(Data("3,4".utf8), file)
        let (place, path) = (outside.path, linked("t.md"))
        try allow(0o000)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: place) }
        unread = await own.files.readLinked()
        now = await states()
        XCTAssertEqual(unread.map(\.problem), ["Access denied", "Access denied"])
        XCTAssertEqual(now, [.denied, .denied])
        try allow(0o755)
        unread = await own.files.readLinked()
        XCTAssertEqual(unread, [])

        // A folder in the place of one, and the other gone.
        try unlinkFile("t.md")
        try unlinkFile("f.csv")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        unread = await own.files.readLinked()
        now = await states()
        XCTAssertEqual(unread.map(\.name), ["t.md"])
        XCTAssertEqual(now, [.unreadable, .missing])
        await own.files.close()
    }

    func testATextThatIsRenamedInItsFolderIsTold() async throws {
        let text = linked("note.md"), source = FileSource(.markdown, "n", path: text, isLinked: true), place = try place(allowing: ["markdown:n": text])
        try write(Data("N".utf8), URL(fileURLWithPath: text))
        let first = try open()
        await first.files.open([source], at: place)
        try write(Data("Newer".utf8), URL(fileURLWithPath: text))
        await eventually("read again") { await first.files.linked()["markdown:n"]?.contents == Data("Newer".utf8) }
        XCTAssertEqual(first.heard.renamed, [])
        try FileManager.default.moveItem(atPath: text, toPath: linked("Title.md"))
        await eventually("told") { !first.heard.renamed.isEmpty }
        XCTAssertEqual(first.heard.renamed.first, FoundOriginal(kind: .markdown, id: "n", path: linked("Title.md"), accept: [".csv"], from: text))
        await first.files.close()

        try FileManager.default.moveItem(atPath: linked("Title.md"), toPath: linked("Third.md"))
        let second = try open()
        await second.files.open([source], at: place)
        await eventually("told") { second.heard.renamed.map(\.path) == [self.linked("Third.md")] }
        await second.files.close()
        // Another file with its number, as some volumes give it again: created at another time, or, where that is not known, of another size or date.
        let third = URL(fileURLWithPath: linked("Third.md")), now = try XCTUnwrap(FileStamp(third)), renamed = linked("Third.md")
        XCTAssertGreaterThan(now.created, 0)
        XCTAssertEqual(source.renamed(now.text, created: now.created), renamed)
        XCTAssertEqual(source.renamed("\(now.inode):1:1:1", created: now.created), renamed)
        XCTAssertNil(source.renamed(now.text, created: now.created - 1))
        XCTAssertEqual(source.renamed(now.text, created: 0), renamed)
        XCTAssertNil(source.renamed("\(now.inode):\(now.size):1:1", created: 0))
        // One that is not allowed is not looked for.
        let last = try open()
        await last.files.open([source], at: try self.place())
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(last.heard.renamed, [])
        await last.files.close()
    }

    private func unlinkFile(_ name: String) throws { try FileManager.default.removeItem(at: outside.appendingPathComponent(name)) }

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
        // A location out of range or of a void fix is none, never a guessed one.
        let fix: [CFString: Any] = [kCGImagePropertyGPSLatitude: 44.5, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 7.25, kCGImagePropertyGPSLongitudeRef: "E"]
        for gps in [fix.merging([kCGImagePropertyGPSLatitude: 95.0]) { _, new in new }, fix.merging([kCGImagePropertyGPSStatus: "V"]) { _, new in new }] {
            XCTAssertNil(try written([kCGImagePropertyGPSDictionary: gps]).latitude, "\(gps)")
        }
        XCTAssertEqual(["0000:00:00 00:00:00", "2026:02:29 10:00:00", "2024:02:29 10:00:00", "2024:02:29 24:00:00", ""].map(PhotoFile.dateTime), [nil, nil, "2024-02-29T10:00:00", nil, nil])
        XCTAssertEqual(["+14:00", "+14:30", "-12:00", "-13:00", "-00:00", "02:00"].map(PhotoFile.offset), ["+14:00", nil, "-12:00", nil, "+00:00", nil])
    }

    func testNothingGoesOnOnceItIsClosed() async throws {
        let ids = (0..<150).map { "t\($0)" }
        for id in ids { try write(Data(id.utf8), outside.appendingPathComponent(id + ".md")) }
        let own = try open(poll: .milliseconds(5)), place = try place(allowing: Dictionary(uniqueKeysWithValues: ids.map { ("markdown:" + $0, linked($0 + ".md")) }))
        let sources = ids.map { FileSource(.markdown, $0, path: linked($0 + ".md"), isLinked: true) }
        let opening = Task { await own.files.open(sources, at: place) }
        await eventually("it looks for them") { await !own.files.documents.isEmpty }
        await own.files.close()
        // The look that `open` had begun has come to its end, with what it gave to the mirror.
        let (found, readings) = (await own.files.documents.count, own.heard.readings.count)
        XCTAssertEqual(found, ids.count)
        XCTAssertEqual(readings, ids.count)
        await opening.value
        let polls = await own.files.polls
        XCTAssertFalse(polls)
    }
}
