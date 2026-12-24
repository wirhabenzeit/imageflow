import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

func jpeg(_ text: String) -> Data { Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data(text.utf8) + Data([0xFF, 0xD9]) }
extension TestPictures { func set(cover: Data?) { known.cover = cover } }

/// A Mac that has no book, only the remote.
final class BookDownloadTests: EngineTestCase {
    private var place: URL { work.appendingPathComponent("Third/Coast.imageflow", isDirectory: true) }
    private var locations: BookLocations { BookLocations(books: work.appendingPathComponent("Third/state")) }
    private var staging: URL { work.appendingPathComponent("Third/downloads", isDirectory: true) }
    private func remoteBook() async throws -> Mac {
        let one = try await first()
        try FileManager.default.createDirectory(at: work.appendingPathComponent("Third"), withIntermediateDirectories: true)
        _ = try await one.export("segla", "the original")
        try await inSync(one.engine.start())
        clock.wait(60)
        return one
    }
    private func download(over store: (any SyncStore)? = nil, previews: TestPictures? = nil) async throws {
        try await BookDownload(from: SyncRemote(store ?? self.store), locations: locations, staging: staging).download(Self.bookID, to: place, previews: previews)
    }
    private func fails(line: UInt = #line, _ check: (any Error) -> Bool, _ call: () async throws -> Void) async {
        do { try await call(); XCTFail("no error", line: line) } catch { XCTAssertTrue(check(error), "\(error)", line: line) }
    }
    /// What lies beside the place of the book, and the state of books.
    private func leftovers() throws -> [String] {
        let beside = try files(in: place.deletingLastPathComponent()).filter { !["downloads", "state"].contains($0) }
        return beside + ((try? files(in: locations.books)) ?? []).filter { $0 != "claims.lock" }
    }

    func testABookOfTheListBecomesASyncedBook() async throws {
        let one = try await remoteBook()
        await one.pictures.set(cover: jpeg("the cover"))
        try await one.title("The coast")
        try await inSync(one.engine.sync())
        let remote = SyncRemote(store), listing = try await XCTUnwrapped(remote.library().first)
        XCTAssertEqual(listing.title, "The coast")
        let (cover, sender) = (try await remote.cover(of: listing), try await remote.mac(of: listing))
        XCTAssertEqual(cover, jpeg("the cover"))
        XCTAssertNil(sender, "this version has no new original, so nobody knows")

        let previews = TestPictures(), seen = Locked<[SyncProgress]>([])
        try await BookDownload(from: remote, locations: locations, staging: staging)
            .download(listing.book.bookID, to: place, previews: previews) { progress in seen.change { $0.append(progress) } }
        XCTAssertEqual(seen.value.first?.done, 0)
        XCTAssertEqual(seen.value.last.map { $0.done == $0.total }, true)
        let preview = await previews.preview(of: SyncDigest.of(Data("the original".utf8)))
        XCTAssertNotNil(preview)
        XCTAssertEqual(try files(in: staging), [])
        XCTAssertEqual(try leftovers(), ["Coast.imageflow", Self.bookID])

        let third = try await mac("Third", place), question = await third.session.question
        XCTAssertNil(question)
        let quiet = try await inSync(third.engine.sync())
        XCTAssertEqual(quiet.pulled + quiet.pushed, [])
        try await assertSame(one, third)
        let fetched = try await third.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
        try await third.look()

        // An edit goes back, and one comes.
        try await third.caption("segla", "From the third Mac")
        let sent = try await inSync(third.engine.sync())
        XCTAssertEqual(sent.pushed.count, 1)
        let taken = try await inSync(one.engine.sync())
        XCTAssertEqual(taken.pulled, sent.pushed)
        XCTAssertEqual(try one.caption("segla"), "From the third Mac")
        try await assertSame(one, third)
    }

    func testTheMacThatSentANewOriginalIsNamed() async throws {
        _ = try await remoteBook()
        let remote = SyncRemote(store), listing = try await XCTUnwrapped(remote.library().first), sender = try await remote.mac(of: listing)
        XCTAssertEqual(sender, "Studio")
    }

    /// Cut off at each request: no book, no trace of one.
    func testALostNetworkLeavesNoBook() async throws {
        _ = try await remoteBook()
        let watched = WatchedStore(store)
        var cuts = 0
        while cuts < 60 {
            let left = Locked(cuts)
            watched.step = { now, _ in
                guard now == .before else { return }
                if left.change({ $0 -= 1; return $0 }) < 0 { throw SyncStoreError(.offline) }
            }
            do { try await download(over: watched); break } catch { XCTAssertEqual((error as? SyncStoreError)?.kind, .offline, "\(error)") }
            XCTAssertEqual(try leftovers(), [], "\(cuts)")
            cuts += 1
        }
        XCTAssertGreaterThan(cuts, 5)
        XCTAssertLessThan(cuts, 60)
        let third = try await mac("Third", place), quiet = try await inSync(third.engine.sync())
        XCTAssertEqual(quiet.pulled + quiet.pushed, [])
    }

    /// What an earlier try has downloaded is used, if it is whole.
    func testADownloadGoesOnWithWhatIsThere() async throws {
        let one = try await remoteBook(), own = staging.appendingPathComponent(Self.bookID), watched = WatchedStore(store)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let (whole, half) = (try Data(contentsOf: one.folder.appendingPathComponent("texts/arrival.md")), try Data(contentsOf: one.folder.appendingPathComponent("template/Style.css")))
        try whole.write(to: own.appendingPathComponent(SyncDigest.of(whole)))
        try half.prefix(5).write(to: own.appendingPathComponent(SyncDigest.of(half)))
        try await download(over: watched)
        let asked = watched.requests().filter { $0.hasPrefix("download") }
        XCTAssertFalse(asked.contains { $0.hasSuffix(SyncDigest.of(whole)) })
        XCTAssertTrue(asked.contains { $0.hasSuffix(SyncDigest.of(half)) })
        XCTAssertEqual(try Data(contentsOf: place.appendingPathComponent("template/Style.css")), half)
    }

    func testACrashLeavesNoBookOrAWholeOne() async throws {
        let one = try await remoteBook()
        for moment in DownloadedBook.Moment.allCases {
            await fails({ $0 is DownloadedBook.Abandoned }) {
                try await DownloadedBook.$probe.withValue({ if $0 == moment { throw DownloadedBook.Abandoned() } }) { try await download() }
            }
            XCTAssertEqual(FileManager.default.fileExists(atPath: place.path), moment == .named, "\(moment)")
        }
        // The state still says that the book is being made, as the crash came right after it got its name.
        let third = try await mac("Third", place), question = await third.session.question
        XCTAssertNil(question)
        let quiet = try await inSync(third.engine.sync())
        XCTAssertEqual(quiet.pulled + quiet.pushed, [])
        XCTAssertEqual(try leftovers(), ["Coast.imageflow", Self.bookID], "each try has cleared away what the last left")
        try await third.title("Goes on")
        try await inSync(third.engine.sync())
        try await inSync(one.engine.sync())
        try await assertSame(one, third)
    }

    func testDamageAndWhatHasNotArrived() async throws {
        let one = try await remoteBook(), tip = try await XCTUnwrapped(tips().last)
        for damaged in [false, true] {
            for digest in [SyncDigest.of(try Data(contentsOf: one.folder.appendingPathComponent("texts/arrival.md"))), tip.stateDigest] {
                let key = "books/\(Self.bookID)/content/\(digest)", bytes = try await XCTUnwrapped(store.get(key))
                try await store.delete([key])
                if damaged { try await store.putIfAbsent(key, .bytes(Data("damaged".utf8))) }
                await fails({ $0 as? BookDownload.Failure == .arriving }) { try await download() }
                XCTAssertEqual(try leftovers(), [])
                try await store.delete([key])
                try await store.putIfAbsent(key, .bytes(bytes))
            }
        }
        // A file that was damaged on this disk since it was downloaded.
        let own = staging.appendingPathComponent(Self.bookID)
        for name in try files(in: own) { try Data("damaged".utf8).write(to: own.appendingPathComponent(name)) }
        try await download()
        let third = try await mac("Third", place)
        try await inSync(third.engine.sync())
        try await assertSame(one, third)
    }

    func testWhatIsHereIsNotReplaced() async throws {
        let one = try await remoteBook()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        await fails({ $0 as? BookDownload.Failure == .nameTaken(place) }) { try await download() }
        try FileManager.default.removeItem(at: place)
        await fails({ $0 as? BookDownload.Failure == .notThere }) {
            try await BookDownload(from: SyncRemote(store), locations: locations, staging: staging).download("99999999-2222-4333-8444-555555555555", to: place)
        }
        try await download()
        // The book is here: also where it was moved.
        let moved = work.appendingPathComponent("Third/Moved.imageflow", isDirectory: true), other = work.appendingPathComponent("Third/Other.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: place, to: moved)
        await fails({ if case .stillThere(let there)? = $0 as? BookError { return there.lastPathComponent == "Moved.imageflow" }; return false }) { try await download() }
        // One that was removed can be had again. What is known of it is set aside.
        try FileManager.default.moveItem(at: moved, to: other)
        try FileManager.default.removeItem(at: other)
        try await download()
        XCTAssertEqual(try leftovers().filter { $0.contains("-set-aside-") }.count, 1)
        let third = try await mac("Third", place), question = await third.session.question
        XCTAssertNil(question)
        try await inSync(third.engine.sync())

        try await one.engine.stop()
        try await SyncRemote(store).deleteBook(Self.bookID)
        let elsewhere = BookDownload(from: SyncRemote(store), locations: BookLocations(books: work.appendingPathComponent("Fourth")), staging: staging)
        await fails({ $0 as? SyncRemoteError == .bookDeleted }) { try await elsewhere.download(Self.bookID, to: other) }
        let states = try await SyncRemote(store).library().map(\.book.state)
        guard case .deleted? = states.first else { return XCTFail("\(states)") }
    }

    func testABookOfElectrons() async throws {
        let shared = work.appendingPathComponent("Shared", isDirectory: true)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/electron-book/remote")
        try FileManager.default.copyItem(at: fixture, to: shared)
        try FileManager.default.createDirectory(at: work.appendingPathComponent("Third"), withIntermediateDirectories: true)
        store = FolderStore(root: shared)
        let listing = try await XCTUnwrapped(SyncRemote(store).library().first)
        try await BookDownload(from: SyncRemote(store), locations: locations, staging: staging).download(listing.book.bookID, to: place)
        let third = try await mac("Third", place), quiet = try await inSync(third.engine.sync())
        XCTAssertEqual(quiet.pulled + quiet.pushed, [])
        XCTAssertEqual(try third.title(), "From Electron, later")
    }

    func testNames() {
        for (title, name) in [("Coast", "Coast"), ("a/b:c\\d\n", "a-b-c-d-"), (" ..-Hidden", "Hidden"), ("", "Untitled"), ("///", "Untitled"), ("Senja 🌊", "Senja 🌊")] {
            XCTAssertEqual(BookDownload.name(for: title), name + ".imageflow")
        }
        XCTAssertLessThan(BookDownload.name(for: String(repeating: "🌊", count: 300)).utf8.count, 230)
    }

    // MARK: - Covers

    /// The cover is made in the background, after the push of the edit it shows. It follows in a commit of its own, from one Mac only.
    func testACoverFollowsItsVersion() async throws {
        let (one, other) = try await pair()
        func cover() async throws -> Data? {
            let remote = SyncRemote(store)
            return try await remote.cover(of: XCTUnwrapped(remote.library().first))
        }
        await one.pictures.set(cover: jpeg("first"))
        let first = try await inSync(one.engine.sync())
        XCTAssertEqual(first.pushed.count, 1)
        var shown = try await cover()
        XCTAssertEqual(shown, jpeg("first"))
        // The other Mac draws it a little differently.
        await other.pictures.set(cover: jpeg("first, drawn elsewhere"))
        let taken = try await inSync(other.engine.sync())
        XCTAssertEqual([taken.pulled.count, taken.pushed.count], [1, 0])
        clock.wait(60)

        await one.pictures.set(cover: nil)
        try await one.title("Edited")
        try await inSync(one.engine.sync())
        shown = try await cover()
        XCTAssertEqual(shown, jpeg("first"), "the last one goes on")
        let without = try await inSync(one.engine.sync())
        XCTAssertEqual(without.pushed, [])
        clock.wait(60)
        await one.pictures.set(cover: jpeg("second"))
        let second = try await inSync(one.engine.sync())
        XCTAssertEqual(second.pushed.count, 1)
        shown = try await cover()
        XCTAssertEqual(shown, jpeg("second"))
        for mac in [one, other, one] {
            let quiet = try await inSync(mac.engine.sync())
            XCTAssertEqual(quiet.pushed, [])
        }
        try await assertSame(one, other)
    }

    func testACoverNeverStopsAPush() async throws {
        let one = try await first()
        await one.pictures.set(cover: jpeg("the cover"))
        one.store.step = { now, request in if now == .before, request.hasPrefix("put"), request.contains("/covers/") { throw SyncStoreError(.full) } }
        let outcome = try await inSync(one.engine.start())
        XCTAssertEqual(outcome.pushed.count, 1)
        var tip = try await XCTUnwrapped(tips().last)
        XCTAssertNil(tip.coverDigest)
        let still = try await inSync(one.engine.sync())
        XCTAssertEqual(still.pushed, [], "no commit without it")
        one.store.step = { _, _ in }
        clock.wait(60)
        for bad in [Data("no picture".utf8), jpeg(String(repeating: "x", count: 240_000))] {
            await one.pictures.set(cover: bad)
            let refused = try await inSync(one.engine.sync())
            XCTAssertEqual(refused.pushed, [])
        }
        await one.pictures.set(cover: jpeg("the cover"))
        try await inSync(one.engine.sync())
        tip = try await XCTUnwrapped(tips().last)
        XCTAssertEqual(tip.coverDigest, SyncDigest.of(jpeg("the cover")))
    }
}
