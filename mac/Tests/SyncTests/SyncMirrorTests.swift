import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

extension TestPictures { func set(linked: Set<String>) { known.linked = linked } }

/// The copies of texts and files that a book links and only one Mac can read (`mirror/`).
final class SyncMirrorTests: EngineTestCase {
    private let far = "markdown:far", track = "file:track"

    /// The Mac reads its originals, now.
    private func read(_ mac: Mac, _ texts: [String: (path: String, text: String)]) async {
        // The time of a reading is that of the Mac, to the millisecond.
        try? await Task.sleep(for: .milliseconds(5))
        await mac.pictures.set(linked: Set(texts.keys))
        await mac.session.record(mirror: texts.map { MirrorReading(key: $0.key, path: $0.value.path, contents: Data($0.value.text.utf8)) }, linked: [far, track])
    }
    private func copy(_ key: String, _ mac: Mac) -> String? { copy(key, in: mac.folder) }
    private func copy(_ key: String, in folder: URL) -> String? { BookMirror.copy(of: key, in: folder).map { String(decoding: $0.contents, as: UTF8.self) } }
    private func link(_ mac: Mac) async throws {
        try await mac.edit(#"{"project": {"texts.far": {"path": "/Users/one/far.md", "linked": true}, "files.track": {"path": "/Users/one/track.gpx", "linked": true}}}"#)
    }
    /// Nothing goes up, and no copy comes, whoever asks.
    private func assertAtRest(_ macs: Mac..., line: UInt = #line) async throws {
        for mac in macs {
            _ = mac.store.requests()
            let quiet = try await inSync(mac.engine.sync())
            XCTAssertEqual(quiet.pulled + quiet.pushed, [], line: line)
            XCTAssertEqual(mac.store.requests().filter { $0.contains("/content/") }, [], mac.name, line: line)
        }
    }

    func testCopiesOfAnotherMacAreTakenIn() async throws {
        let (one, other) = try await pair()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "Far.\n"), track: ("/Users/one/track.gpx", "<gpx/>")])
        try await inSync(one.engine.sync())
        let told = Locked<Set<String>>([]), events = other.session.events
        let listening = Task { for await event in events { if case .mirror(let keys) = event { told.change { $0.formUnion(keys) } } } }
        try await inSync(other.engine.sync())
        XCTAssertEqual(copy(far, other), "Far.\n")
        XCTAssertEqual(copy(track, other), "<gpx/>")
        XCTAssertEqual(try other.json("mirror.json"), try one.json("mirror.json"), "it says when the other Mac read them")
        let (state, revision) = (await other.session.current, try await XCTUnwrapped(other.record.lastSynced).bookStateRevision)
        XCTAssertFalse(state.hasUnsavedEdits)
        XCTAssertNil(state.history.undo)
        let saved = try await other.session.savedBook(ownedFiles: LocalBook.ownedFiles)
        XCTAssertEqual(revision, try LocalBook.state(saved).revision)
        try await assertAtRest(one, other)

        // Without an edit of the book: only what is in the original is new.
        await read(one, [far: ("/Users/one/far.md", "Farther.\n")])
        let sent = try await inSync(one.engine.sync())
        XCTAssertEqual(sent.pushed.count, 1)
        try await inSync(other.engine.sync())
        XCTAssertEqual(copy(far, other), "Farther.\n")
        XCTAssertEqual(copy(track, other), "<gpx/>")
        try await assertAtRest(one, other)
        listening.cancel()
        XCTAssertEqual(told.value, [far, track])

        // One that goes from the book takes its copy along, on the Mac that never read it, too.
        try await one.edit(#"{"project": {"texts.far": null}}"#)
        try await one.session.save()
        await one.session.record(mirror: [], linked: [track])
        XCTAssertNil(copy(far, one))
    }

    /// The Mac has the original, or has read it later.
    func testWhatThisMacReadsItselfStays() async throws {
        let (one, other) = try await pair()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "Far.\n")])
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())

        // It can read its own, whatever another has read since.
        await read(other, [far: ("/Users/one/far.md", "Mine.\n")])
        try await inSync(other.engine.sync())
        await read(one, [far: ("/Users/one/far.md", "Theirs.\n")])
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        XCTAssertEqual(copy(far, other), "Mine.\n")
        try await assertAtRest(other)
        // Once it cannot, the later reading counts.
        await other.pictures.set(linked: [])
        try await inSync(other.engine.sync())
        XCTAssertEqual(copy(far, other), "Theirs.\n")
        try await assertAtRest(one, other)
    }

    /// Whoever follows the files still has the book of before the pull, and says what it links.
    func testANewLinkKeepsTheCopyThatCameWithIt() async throws {
        let (one, other) = try await pair()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "Far.\n")])
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        await other.session.record(mirror: [], linked: [])
        XCTAssertEqual(copy(far, other), "Far.\n")
    }

    /// The bytes have not arrived, or are damaged: the book syncs all the same, and the next sync gets them.
    func testACopyThatHasNotArrived() async throws {
        let (one, other) = try await pair()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "Far.\n"), track: ("/Users/one/track.gpx", "<gpx/>")])
        try await inSync(one.engine.sync())
        let key = "books/\(Self.bookID)/content/" + SyncDigest.of(Data("Far.\n".utf8))
        try await store.delete([key])
        let without = try await inSync(other.engine.sync())
        XCTAssertEqual(without.copiesLeft, 1)
        XCTAssertNil(copy(far, other))
        XCTAssertEqual(copy(track, other), "<gpx/>")
        try await store.putIfAbsent(key, .bytes(Data("damaged".utf8)))
        let damaged = try await inSync(other.engine.sync())
        XCTAssertEqual(damaged.copiesLeft, 1)
        XCTAssertNil(copy(far, other))
        try await store.delete([key])
        try await store.putIfAbsent(key, .bytes(Data("Far.\n".utf8)))
        let whole = try await inSync(other.engine.sync())
        XCTAssertEqual(whole.copiesLeft, 0)
        XCTAssertEqual(copy(far, other), "Far.\n")
    }

    /// A crash at each step: there is the old copy, the new one or none, and never one that is said to be the other. The next sync has it.
    func testCutOffWhileACopyIsPutInPlace() async throws {
        let (one, other) = try await pair()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "0\n"), track: ("/Users/one/track.csv", "0")])
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        for (n, moment) in BookMirror.Moment.allCases.enumerated() {
            // The file gets another name, too.
            await read(one, [far: ("/Users/one/far.md", "\(n + 1)\n"), track: ("/Users/one/track.\(n)", "\(n + 1)")])
            try await inSync(one.engine.sync())
            let cut = try await BookMirror.$probe.withValue({ if $0 == moment { throw Cut() } }) { try await inSync(other.engine.sync()) }
            XCTAssertEqual(cut.copiesLeft, 2, "\(moment)")
            // One whose file keeps its name is without a copy; beside the other the old one still lies.
            XCTAssertEqual(copy(far, other), moment == .replaced ? nil : "\(n + 1)\n", "\(moment)")
            XCTAssertEqual(copy(track, other), moment == .replaced ? "0" : "\(n + 1)", "\(moment)")
            try await other.open()
            try await inSync(other.engine.sync())
            XCTAssertEqual(copy(far, other), "\(n + 1)\n")
            XCTAssertEqual(copy(track, other), "\(n + 1)")
            try await assertAtRest(one, other)
        }
    }

    /// The copy of another Mac's version that a conflict leaves does not sync, so it gets them at once.
    func testAConflictCopyHasTheCopies() async throws {
        let (one, other) = try await pair()
        try await link(one)
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        try await one.edit(#"{"project": {"template.id": "another"}}"#)
        await read(other, [far: ("/Users/one/far.md", "Theirs.\n")])
        try await other.title("Theirs")
        try await fork(one, other)
        clock.wait(60)
        let divergence = try diverged(await one.engine.sync()), own = try await XCTUnwrapped(one.record.lastSynced).commitId
        let kept = try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: own)), beside = try XCTUnwrap(kept.conflictCopies.first)
        XCTAssertEqual(try one.title(in: beside), "Theirs")
        XCTAssertEqual(copy(far, in: beside), "Theirs.\n")
    }

    func testADownloadedBookHasTheCopies() async throws {
        let one = try await first()
        try await link(one)
        await read(one, [far: ("/Users/one/far.md", "Far.\n"), track: ("/Users/one/track.gpx", "<gpx/>")])
        try await inSync(one.engine.start())
        let place = work.appendingPathComponent("Third/Coast.imageflow", isDirectory: true), key = "books/\(Self.bookID)/content/" + SyncDigest.of(Data("<gpx/>".utf8))
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await store.delete([key])
        try await BookDownload(from: SyncRemote(store), locations: BookLocations(books: work.appendingPathComponent("Third/state")), staging: work.appendingPathComponent("Third/downloads"))
            .download(Self.bookID, to: place)
        XCTAssertEqual(copy(far, in: place), "Far.\n", "before the book was ever opened or synced here")
        XCTAssertNil(copy(track, in: place))
        // What had not arrived holds up no download, and comes with the first sync.
        try await store.putIfAbsent(key, .bytes(Data("<gpx/>".utf8)))
        let third = try await mac("Third", place)
        try await inSync(third.engine.sync())
        XCTAssertEqual(copy(track, third), "<gpx/>")
        try await assertAtRest(one, third)
    }
}
