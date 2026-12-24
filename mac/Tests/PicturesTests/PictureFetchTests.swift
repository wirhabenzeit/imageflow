import XCTest
@testable import ImageFlowPictures

/// A library in memory. A picture's content is its colour; `kept` is what the library shows from before an edit.
final class FakeLibrary: PictureProvider, @unchecked Sendable {
    struct Photo { var width = 3000, height = 2000; var content = 0; var title: String?; var kept: Data?; var keptSized = false; var problem: PictureProblem? }
    let kind = PictureProviderKind.lightroom
    private let lock = NSLock()
    private var _photos: [String: Photo] = [:]
    private var _made: [(String, PreviewRendering)] = []
    private var _observed: [Int] = []
    private var _status = PictureProviderStatus.ready
    private var reports: [UUID: @Sendable (PictureProviderEvent) -> Void] = [:]
    /// Called for each picture to make, before its revision is read.
    var starting: (@Sendable (String, PreviewRendering) async -> Void)?
    /// Why a picture cannot be made now, asked after `starting`.
    var refusal: (@Sendable () -> PictureProblem?)?
    /// Called once the pictures were read, before the answer.
    var observing: (@Sendable () async -> Void)?
    /// Called for each picture made, before its revision is read again.
    var during: (@Sendable (String) async -> Void)?
    /// What a render of this content looks like.
    var encode: @Sendable (Photo) -> Data = { testPicture(1500, 1500 * $0.height / $0.width, (Double($0.content % 10) / 10, 0.4, 0.6), quality: 0.95) }

    var photos: [String: Photo] { get { lock.withLock { _photos } } set { lock.withLock { _photos = newValue } } }
    var made: [(String, PreviewRendering)] { lock.withLock { _made } }
    var observed: [Int] { lock.withLock { _observed } }
    var status: PictureProviderStatus { lock.withLock { _status } }
    func setStatus(_ next: PictureProviderStatus) { lock.withLock { _status = next }; emit(.status(next)) }
    func emit(_ event: PictureProviderEvent) { for report in lock.withLock({ Array(reports.values) }) { report(event) } }
    func edit(_ id: String, _ change: (inout Photo) -> Void) { lock.withLock { change(&_photos[id]!) } }

    static func reference(_ id: String) -> PictureReference { PictureReference(id: id, locator: .lightroom(catalog: "C0FFEE00", uuid: "00000000-" + id)) }
    static func revisions(_ photo: Photo) -> PictureRevisions { .init(revision: "r\(photo.content)" + (photo.title ?? ""), contentRevision: "c\(photo.content)") }

    private func observe(_ id: String) -> PictureObservation {
        guard let photo = photos[id] else { return .failure(.init(state: .missing, text: "Gone.")) }
        if let problem = photo.problem { return .failure(problem) }
        var facts = PictureFacts(width: photo.width, height: photo.height)
        facts.provided["title"] = photo.title
        return .success(.init(revisions: Self.revisions(photo), facts: facts))
    }
    func observe(_ pictures: [PictureReference]) async -> [PictureObservation] {
        lock.withLock { _observed.append(pictures.count) }
        let answer = pictures.map { observe($0.id) }
        await observing?()
        return answer
    }
    func previews(of pictures: [PictureReference], rendering: PreviewRendering, staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await forEachPicture(pictures, atOnce: 4) { [self] picture in
            lock.withLock { _made.append((picture.id, rendering)) }
            await starting?(picture.id, rendering)
            if let problem = refusal?() { return await deliver(picture.id, .unavailable(problem)) }
            guard case .success(let before) = observe(picture.id), let photo = photos[picture.id] else { return await deliver(picture.id, .unavailable(.init(state: .missing, text: "Gone."))) }
            if rendering == .never, photo.kept == nil { return await deliver(picture.id, .deferred) }
            let kept = rendering == .always ? nil : photo.kept
            await during?(picture.id)
            if Task.isCancelled { return }
            let file = staging.appendingPathComponent(UUID().uuidString)
            try! (kept ?? encode(photo)).write(to: file)
            guard case .success(let after) = observe(picture.id) else { return await deliver(picture.id, .unavailable(photos[picture.id]?.problem ?? .init(state: .missing, text: "Gone."))) }
            await deliver(picture.id, .file(.init(file: file, before: before.revisions, after: after.revisions, kept: kept != nil, sized: photo.keptSized)))
        }
    }
    func originals(of pictures: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {}
    func watch(_ pictures: [PictureReference], report: @escaping @Sendable (PictureProviderEvent) -> Void) -> PictureWatch {
        let id = UUID()
        lock.withLock { reports[id] = report }
        return PictureWatch { [weak self] in self?.lock.withLock { self?.reports[id] = nil } }
    }
    func repairs(for state: PictureUnavailable) -> [PictureRepair] { [] }
}

actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
    func open() { isOpen = true; for own in waiting { own.resume() }; waiting = [] }
}

class LibraryTestCase: PicturesTestCase {
    let library = FakeLibrary()
    let facts = PictureFactMemory()
    var previews: PicturePreviewStore!
    var staging: URL { folder.appendingPathComponent("staging") }

    override func setUp() async throws { try await super.setUp(); previews = try store() }

    /// Looks at the pictures and fetches what is wanted, as a load followed by its background fetch does.
    @discardableResult
    func refresh(_ ids: [String], again: Bool = false) async -> [String: PictureState] {
        let fetch = PictureFetch(store: previews, facts: facts, staging: staging)
        let pictures = ids.map(FakeLibrary.reference)
        let (states, wanted) = fetch.look(pictures, await library.observe(pictures), again: again)
        return states.merging(await fetch.fetch(wanted, from: library)) { $1 }
    }
    func shown(_ state: PictureState?, file: StaticString = #filePath, line: UInt = #line) throws -> PictureState.Shown {
        guard case .shown(let shown)? = state else { XCTFail("not shown: \(String(describing: state))", file: file, line: line); throw XCTSkip() }
        return shown
    }
}

/// Issue #587: what a digest in a book means, whoever encoded the preview.
final class PictureDigestTests: LibraryTestCase {
    /// A fact and a preview as the Electron app left them: mozjpeg's bytes, under their own digest.
    private func fromElectron(_ id: String, _ content: Int = 1) throws -> PictureFact {
        library.photos[id] = .init(width: 480, height: 320, content: content)
        let digest = try XCTUnwrap(golden()["store"]?["landscape"]?.string)
        try previews.put(digest, fixture("store/\(digest)-preview-v1.jpg"))
        let fact = PictureFact(digest: digest, facts: .init(width: 480, height: 320), revisions: FakeLibrary.revisions(library.photos[id]!), verified: "2026-01-01T00:00:00.000Z")
        facts.record(fact, for: id)
        return fact
    }

    func testANewPreviewIsNamedByItsBytes() async throws {
        library.photos["a"] = .init()
        let state = try shown(await refresh(["a"])["a"])
        XCTAssertEqual(state.change, .content)
        XCTAssertEqual(facts.fact("a"), state.fact)
        XCTAssertEqual(state.fact.digest, PictureHash.sha256(try XCTUnwrap(previews.bytes(state.fact.digest))))
    }

    func testElectronsPreviewIsKeptAsItIs() async throws {
        let fact = try fromElectron("a"), bytes = previews.bytes(fact.digest)
        do { let next = try shown(await refresh(["a"])["a"]); XCTAssertEqual(next.change, .none) }
        // Nor does a new title touch it.
        library.edit("a") { $0.title = "T" }
        do { let next = try shown(await refresh(["a"])["a"]); XCTAssertEqual(next.change, .metadata) }
        XCTAssertEqual(facts.fact("a")?.digest, fact.digest)
        XCTAssertEqual(previews.bytes(fact.digest), bytes)
        XCTAssertTrue(library.made.isEmpty)
    }

    func testALostPreviewComesBackUnderItsDigest() async throws {
        let fact = try fromElectron("a")
        unlink(try XCTUnwrap(previews.path(fact.digest)).path)
        let state = try shown(await refresh(["a"])["a"])
        // The same picture from another encoder: the book does not change, so nothing is committed or synced for it.
        XCTAssertEqual(state.change, .none)
        XCTAssertEqual(facts.fact("a"), fact)
        XCTAssertNotEqual(PictureHash.sha256(try XCTUnwrap(previews.bytes(fact.digest))), fact.digest)
        // And stays so.
        do { let next = try shown(await refresh(["a"])["a"]); XCTAssertEqual(next.change, .none) }
        XCTAssertEqual(library.made.count, 1)
    }

    func testALostPreviewKeepsItsDigestThroughASecondRender() async throws {
        let fact = try fromElectron("a")
        unlink(try XCTUnwrap(previews.path(fact.digest)).path)
        library.edit("a") { $0.width = 3000; $0.height = 2000; $0.kept = testPicture(480, 320) }
        do { let next = try shown(await refresh(["a"])["a"]); XCTAssertEqual(next.fact.digest, fact.digest) }
        XCTAssertEqual(library.made.map(\.1), [.fallback, .always])
        XCTAssertEqual(PicturePreview.pixelSize(try XCTUnwrap(previews.bytes(fact.digest)))?.width, 1400)
    }

    func testAPreviewASyncBroughtMeanwhileIsKept() async throws {
        let fact = try fromElectron("a"), bytes = try XCTUnwrap(previews.bytes(fact.digest)), store = previews!
        unlink(try XCTUnwrap(previews.path(fact.digest)).path)
        library.during = { _ in _ = try? store.put(fact.digest, bytes) }
        await refresh(["a"])
        XCTAssertEqual(previews.bytes(fact.digest), bytes)
    }

    func testAnEditAndARefreshMintADigest() async throws {
        let fact = try fromElectron("a")
        library.edit("a") { $0.content = 2; $0.kept = testPicture(1440, 960, (0.9, 0.1, 0.1)) }
        let edited = try shown(await refresh(["a"])["a"])
        XCTAssertEqual(edited.change, .content)
        XCTAssertNotEqual(edited.fact.digest, fact.digest)
        // The older preview stays: undo and history may want it.
        XCTAssertNotNil(previews.path(fact.digest))
        library.encode = { _ in testPicture(1500, 1000, (0.1, 0.9, 0.1)) }
        let refreshed = try shown(await refresh(["a"], again: true)["a"])
        XCTAssertEqual(refreshed.change, .content)
        XCTAssertEqual(refreshed.fact.digest, PictureHash.sha256(try XCTUnwrap(previews.bytes(refreshed.fact.digest))))
    }

    func testTwoMacsAgreeByContentNotByDigest() throws {
        func fact(_ digest: String, _ content: String?) -> PictureFact {
            PictureFact(digest: String(repeating: digest, count: 64), facts: .init(width: 3, height: 2), revisions: content.map { .init(revision: "r" + digest, contentRevision: $0) }, verified: "")
        }
        XCTAssertTrue(PictureDigest.sameContent(fact("a", "c1"), fact("b", "c1")))
        XCTAssertFalse(PictureDigest.sameContent(fact("a", "c1"), fact("b", "c2")))
        // A file photo's digest is its content.
        XCTAssertTrue(PictureDigest.sameContent(fact("a", nil), fact("a", nil)))
        XCTAssertFalse(PictureDigest.sameContent(fact("a", nil), fact("b", nil)))
    }
}

final class PictureFetchTests: LibraryTestCase {
    func testAPictureWithoutAPreviewLaysOutAtOnce() async {
        library.photos["a"] = .init()
        let fetch = PictureFetch(store: previews, facts: facts, staging: staging), picture = [FakeLibrary.reference("a")]
        let (states, wanted) = fetch.look(picture, await library.observe(picture))
        guard case .pending(let fact)? = states["a"] else { return XCTFail() }
        XCTAssertEqual(fact.facts.width, 3000)
        XCTAssertEqual(wanted.count, 1)
        XCTAssertNil(facts.fact("a"))
    }

    func testAnEditWithoutANewPreviewShowsTheOldOneOutOfDate() async throws {
        library.photos["a"] = .init()
        let before = try shown(await refresh(["a"])["a"]).fact
        library.edit("a") { $0.content = 2; $0.width = 2000; $0.title = "T" }
        let state = try shown(await refresh(["a"])["a"])
        XCTAssertTrue(state.isOutOfDate)
        XCTAssertNotNil(state.problem)
        XCTAssertEqual(state.fact.digest, before.digest)
        // The size is that of the picture shown, the title the new one; the content is not claimed.
        XCTAssertEqual(state.fact.facts.width, 3000)
        XCTAssertEqual(state.fact.facts.provided["title"], "T")
        XCTAssertNil(state.fact.revisions?.contentRevision)
        XCTAssertEqual(state.fact.verified, before.verified)
        // Once Lightroom has one, it comes.
        library.edit("a") { $0.kept = testPicture(1440, 1440, (0.8, 0.4, 0.6)) }
        let after = try shown(await refresh(["a"])["a"])
        XCTAssertFalse(after.isOutOfDate)
        XCTAssertEqual(after.fact.facts.width, 2000)
    }

    func testAKeptPreviewFromBeforeTheEditIsRenderedAgain() async throws {
        library.photos["a"] = .init(content: 1)
        await refresh(["a"])
        // Lightroom answers with the older picture, compressed by itself: other bytes, the same look.
        library.edit("a") { $0.content = 2; $0.kept = testPicture(1440, 960, (0.1, 0.4, 0.6), quality: 0.6) }
        let state = try shown(await refresh(["a"])["a"])
        XCTAssertFalse(state.isOutOfDate)
        XCTAssertEqual(library.made.map(\.1), [.fallback, .never, .always])
        XCTAssertEqual(Double(colorAt(0.9, 0.9, of: try XCTUnwrap(previews.bytes(state.fact.digest))).0), 51, accuracy: 6)
    }

    func testAProvisionalPictureIsNeverStored() async throws {
        library.photos["a"] = .init(kept: testPicture(3000, 2000, (0.9, 0.9, 0.1)))
        let state = try shown(await refresh(["a"])["a"])
        XCTAssertEqual(library.made.map(\.1), [.fallback, .always])
        XCTAssertLessThan(colorAt(0.9, 0.9, of: try XCTUnwrap(previews.bytes(state.fact.digest))).0, 30)
        XCTAssertEqual(names(previews.folder).count, 1)
    }

    func testAPictureThatChangesMeanwhileIsAskedForOnceMore() async throws {
        library.photos["a"] = .init()
        library.photos["b"] = .init()
        let library = library
        library.during = { id in if id == "b" || library.made.filter({ $0.0 == "a" }).count == 1 { library.edit(id) { $0.content += 1 } } }
        let states = await refresh(["a", "b"])
        XCTAssertEqual(try shown(states["a"]).fact.revisions?.contentRevision, "c1")
        // One that never comes to rest is given up.
        guard case .unavailable(let problem, nil)? = states["b"] else { return XCTFail() }
        XCTAssertEqual(problem.text, "Preview unavailable: The photo changed while its preview was made.")
        XCTAssertEqual(library.made.filter { $0.0 == "b" }.count, 2)
        XCTAssertEqual(names(staging), [])
    }

    func testABrokenPictureLeavesTheOthers() async throws {
        library.photos = ["a": .init(), "b": .init(kept: Data("broken".utf8)), "c": .init(width: 0)]
        let states = await refresh(["a", "b", "c", "d"])
        XCTAssertTrue(states["a"]!.isAvailable)
        XCTAssertEqual(states["b"]?.problem?.state, .unreadable)
        XCTAssertEqual(states["c"]?.problem?.state, .unreadable)
        XCTAssertEqual(states["d"]?.problem?.state, .missing)
        XCTAssertNil(facts.fact("b"))
    }

    /// A place is looked up anew with each launch, and the look does not wait for it.
    func testAnOffsetFoundBeforeStaysWhileItsPlaceIsLookedUp() async throws {
        library.photos["a"] = .init()
        await refresh(["a"])
        var known = facts.fact("a")!
        known.facts.captured = .init(dateTime: "2026-06-01T09:30:00", offset: "+02:00")
        (known.facts.latitude, known.facts.longitude) = (47, 8)
        facts.record(known, for: "a")
        var bare = known.facts
        bare.captured?.offset = nil
        let fetch = PictureFetch(store: previews, facts: facts, staging: staging)
        _ = fetch.look([FakeLibrary.reference("a")], [.success(.init(revisions: known.revisions!, facts: bare))])
        XCTAssertEqual(facts.fact("a"), known)
        bare.latitude = 40
        _ = fetch.look([FakeLibrary.reference("a")], [.success(.init(revisions: known.revisions!, facts: bare))])
        XCTAssertEqual(facts.fact("a")?.facts.captured, bare.captured)
    }

    func testARealCaptureOffsetIsNotLostToAGuess() async throws {
        library.photos["a"] = .init()
        await refresh(["a"])
        var known = facts.fact("a")!
        known.facts.captured = .init(dateTime: "2026-06-01T09:30:00", offset: "+02:00")
        facts.record(known, for: "a")
        var guessed = known.facts
        guessed.captured = .init(dateTime: "2026-06-01T08:30:00", offset: "+01:00")
        guessed.extra = ["offsetGuessed": .bool(true)]
        let fetch = PictureFetch(store: previews, facts: facts, staging: staging)
        _ = fetch.look([FakeLibrary.reference("a")], [.success(.init(revisions: known.revisions!, facts: guessed))])
        XCTAssertEqual(facts.fact("a")?.facts.captured?.offset, "+02:00")
        guessed.captured?.dateTime = "2026-06-01T08:31:00"
        _ = fetch.look([FakeLibrary.reference("a")], [.success(.init(revisions: known.revisions!, facts: guessed))])
        XCTAssertEqual(facts.fact("a")?.facts.captured?.offset, "+01:00")
    }
}

final class BookPicturesTests: LibraryTestCase {
    private func book(_ facts: PictureFactStore? = nil, clock: PictureClock = PictureClock()) -> BookPictures {
        BookPictures(providers: [library], store: previews, facts: facts ?? self.facts, staging: staging, pace: .init(quiet: .milliseconds(60), most: .milliseconds(400), events: .milliseconds(30)), clock: clock)
    }
    /// The events of a book as they come.
    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PictureEvent] = []
        var all: [PictureEvent] { lock.withLock { events } }
        var changes: [PictureChanges] { all.compactMap { if case .changed(let own) = $0 { return own }; return nil } }
        /// All changes as one.
        var changed: PictureChanges { changes.reduce(into: PictureChanges()) { $0.add($1) } }
        var progress: [PictureProgress?] { all.compactMap { if case .progress(let own) = $0 { return .some(own) }; return nil } }
        func clear() { lock.withLock { events = [] } }
        init(_ book: BookPictures) { Task { [weak self] in for await event in book.events { self?.add(event) } } }
        private func add(_ event: PictureEvent) { lock.withLock { events.append(event) } }
    }

    /// A picture's change is told in an event of its own time, up to `Pace.events` after `settle` returned: an open book is
    /// quiet only once every picture was told.
    private func opened(_ ids: Set<String>, _ heard: Heard, _ time: ManualClock) async {
        await eventually("opened") { time.advance(.milliseconds(30)); return heard.changed.redrawn == ids && heard.progress.last == .some(nil) }
        heard.clear()
    }

    /// Waits for `settle`, but not for ever: where a look is never due, a clock that stands still would hold it.
    private func settle(_ book: BookPictures, file: StaticString = #filePath, line: UInt = #line) async {
        let isSettled = Flag()
        Task { await book.settle(); await isSettled.set() }
        await eventually("settled", file: file, line: line) { await isSettled.isSet }
    }
    private actor Flag { private(set) var isSet = false; func set() { isSet = true } }
    private func title(_ id: String, _ book: BookPictures) async -> String? { await book.states[id]?.fact?.facts.provided["title"] }

    func testOpensAtOnceAndFetchesInTheBackground() async throws {
        let ids = (0..<30).map { String(format: "%03d", $0) }
        for id in ids { library.photos[id] = .init(content: Int(id)!) }
        let start = Gate(), middle = Gate(), time = ManualClock()
        library.during = { id in await start.wait(); if id >= "015" { await middle.wait() } }
        let book = book(clock: time.clock), heard = Heard(book)
        let states = await book.open(ids.map(FakeLibrary.reference))
        XCTAssertTrue(states.values.allSatisfy { if case .pending = $0 { return true }; return false })
        await eventually("begun") { heard.progress == [PictureProgress(done: 0, total: 30)] }
        await start.open()
        await eventually("half told") { time.advance(.milliseconds(30)); return heard.progress.last == PictureProgress(done: 15, total: 30) && heard.changed.redrawn.count == 15 }
        // Fifteen previews at one time: an event at once, and one when the next is due.
        let half = heard.changes.count
        await middle.open()
        await book.settle()
        let after = await book.states
        XCTAssertTrue(after.values.allSatisfy(\.isAvailable))
        time.advance(.milliseconds(30))
        await eventually("all told") { heard.changed.redrawn == Set(ids) && heard.progress.last == .some(nil) }
        XCTAssertLessThanOrEqual(heard.changes.count - half, 2)
        XCTAssertTrue(zip(heard.progress.compactMap { $0?.done }, heard.progress.compactMap { $0?.done }.dropFirst()).allSatisfy { $0 <= $1 })

        // The next launch asks for nothing.
        let made = library.made.count, again = self.book()
        let reopened = await again.open(ids.map(FakeLibrary.reference))
        XCTAssertTrue(reopened.values.allSatisfy(\.isAvailable))
        await again.settle()
        XCTAssertEqual(library.made.count, made)
        await book.close(); await again.close()
    }

    func testALookBetweenASmallPreviewAndItsReplacementLosesNeither() async throws {
        library.photos["a"] = .init(kept: testPicture(480, 320))
        let library = library, facts = facts
        library.during = { _ in
            guard library.made.last?.1 == .always else { return }
            // Looks follow one another: when the second begins, the first is done.
            for _ in 0..<2 {
                let looks = library.observed.count
                library.emit(.changed(["a"]))
                let end = Date().addingTimeInterval(60)
                while library.observed.count == looks, !Task.isCancelled, Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
            }
        }
        let book = book()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        XCTAssertEqual(library.made.map(\.1), [.fallback, .always])
        let state = await book.states["a"]
        XCTAssertEqual(state?.fact, facts.fact("a"))
        XCTAssertEqual(PicturePreview.pixelSize(try XCTUnwrap(previews.bytes(facts.fact("a")!.digest)))?.width, 1400)
        await book.close()
    }

    /// A preview replaced under the digest it had: neither digest nor facts say so.
    func testABetterPreviewUnderAKeptDigestIsTold() async throws {
        library.photos["a"] = .init()
        let fact = try shown(await refresh(["a"])["a"]).fact
        unlink(try XCTUnwrap(previews.path(fact.digest)).path)
        library.edit("a") { $0.kept = testPicture(480, 320, (0.9, 0.9, 0.1)) }
        let library = library, gate = Gate(), before = library.made.count
        library.during = { _ in if library.made.last?.1 == .always { await gate.wait() } }
        let book = book(), heard = Heard(book)
        await book.open(["a", "b"].map(FakeLibrary.reference))
        await eventually("the small one told") { heard.changes.contains { $0.redrawn == ["a"] } }
        let renditions = try PictureRenditions(folder: folder.appendingPathComponent("renditions"))
        let source = try XCTUnwrap(PictureRenditions.Source(preview: fact.digest, in: previews)), small = try await renditions.rendition(source, .thumb)
        await eventually("rendering") { library.made.count == before + 2 }
        heard.clear()
        await gate.open()
        await book.settle()
        await eventually("the full one told") { heard.changes == [PictureChanges(pictures: ["a"], redrawn: ["a"])] }
        XCTAssertEqual(facts.fact("a"), fact)
        let full = try await renditions.rendition(source, .thumb)
        XCTAssertNotEqual(full, small)
        XCTAssertLessThan(colorAt(0.9, 0.9, of: try Data(contentsOf: full)).0, 40)
        // Told once: a look that finds nothing new says nothing.
        heard.clear()
        await book.retry()
        library.photos["b"] = .init(problem: PictureProblem(state: .offline, text: "Away."))
        await book.retry(["b"])
        await eventually("the next change told") { heard.changed.pictures.contains("b") }
        XCTAssertEqual(heard.changed, PictureChanges(pictures: ["b"]))
        await book.close()
    }

    func testALookLeavesARefreshInTheQueue() async throws {
        library.photos = ["a": .init(), "b": .init(), "c": .init()]
        await refresh(["a", "c"])
        let library = library, gate = Gate(), looks = library.made.count
        library.during = { id in if id == "b" { await gate.wait() } }
        let book = book(), pictures = ["a", "b", "c"].map(FakeLibrary.reference)
        await book.open(pictures)
        await eventually("busy") { library.made.count == looks + 1 }
        await book.refresh(["a", "c"])
        // Each kind of look in between, and new content for one of them.
        await book.open(pictures)
        library.edit("c") { $0.content = 5; $0.kept = testPicture(1440, 960, (0.5, 0.4, 0.6)) }
        let seen = library.observed.count
        library.emit(.changed(["a", "c"]))
        await eventually("looked") { library.observed.count > seen }
        await book.retry()
        await gate.open()
        await book.settle()
        XCTAssertEqual(library.made[(looks + 1)...].filter { $0.0 != "b" }.map { "\($0.0) \($0.1)" }.sorted(), ["a always", "c always"])
        // Done, it is forgotten.
        await book.open(pictures)
        await book.settle()
        XCTAssertEqual(library.made.count, looks + 3)
        await book.close()
    }

    func testChangesAreCoalesced() async throws {
        for id in ["a", "b", "c"] { library.photos[id] = .init(kept: testPicture(1440, 960)) }
        let time = ManualClock(), book = book(clock: time.clock), heard = Heard(book)
        await book.open(["a", "b", "c"].map(FakeLibrary.reference))
        await book.settle()
        await opened(["a", "b", "c"], heard, time)
        let looks = library.observed.count
        library.edit("a") { $0.title = "T" }
        library.edit("b") { $0.content = 3; $0.width = 2000; $0.kept = testPicture(1440, 1440, (0.9, 0.1, 0.1)) }
        for _ in 0..<20 { library.emit(.changed(["a"])); library.emit(.changed(["b", "c"])) }
        time.advance(.milliseconds(60))
        await settle(book)
        // Forty reports, one look.
        XCTAssertEqual(library.observed[looks...], [3])
        await eventually("told") { time.advance(.milliseconds(30)); return heard.changed.redrawn.contains("b") }
        XCTAssertEqual(heard.changed, PictureChanges(pictures: ["a", "b"], redrawn: ["b"], reshaped: ["b"]))
        XCTAssertLessThanOrEqual(heard.changes.count, 2)
        await book.close()
    }

    func testAStreamOfReportsIsNotWaitedForForEver() async throws {
        library.photos["a"] = .init()
        let time = ManualClock(), book = book(clock: time.clock)
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        library.edit("a") { $0.title = "T" }
        let looks = library.observed.count
        // Never quiet for 60 ms.
        for _ in 0..<40 {
            library.emit(.changed(["a"]))
            // Time moves only while the book waits for it: a book that read the time before a step and acts after
            // several would have seen a quiet library.
            await eventually("waiting") { time.isAwaited }
            XCTAssertEqual(library.observed.count, looks)
            time.advance(.milliseconds(10))
        }
        // The book may have heard the first report late, when the Mac is busy: then its longest wait ends later than this
        // loop. Time and the reports go on until it has looked.
        await eventually("seen") {
            self.library.emit(.changed(["a"]))
            time.advance(.milliseconds(10))
            return await self.title("a", book) == "T"
        }
        await book.close()
    }

    /// `settle` waits for what was reported before it, however busy the book is.
    func testSettlingIncludesAReportMadeJustBefore() async throws {
        library.photos["a"] = .init()
        let book = book()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        for round in 0..<5 {
            library.edit("a") { $0.title = "\(round)" }
            library.emit(.changed(["a"]))
            await book.settle()
            let found = await title("a", book)
            XCTAssertEqual(found, "\(round)")
        }
        await book.close()
    }

    /// And for a look that another task began.
    func testSettlingIncludesALookUnderWay() async throws {
        library.photos["a"] = .init()
        let book = book(), gate = Gate(), library = library
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        library.observing = { await gate.wait() }
        library.edit("a") { $0.title = "T" }
        let looks = library.observed.count
        let retry = Task { await book.retry() }
        await eventually("looking") { library.observed.count > looks }
        let settling = Task { await book.settle(); return await self.title("a", book) }
        // Long enough for a `settle` that does not wait: it must not return before the gate opens.
        try await Task.sleep(for: .milliseconds(50))
        await gate.open()
        let found = await settling.value
        XCTAssertEqual(found, "T")
        await retry.value
        await book.close()
    }

    /// The title changes after the look that asked for the preview, and is looked at before the preview is recorded.
    func testATitleThatChangesWhileThePreviewIsMadeIsKept() async throws { try await changeTheTitle(during: .fallback) }
    /// The same while a larger preview is made in place of a small one.
    func testATitleThatChangesWhileALargerPreviewIsMadeIsKept() async throws { try await changeTheTitle(during: .always) }

    private func changeTheTitle(during held: PreviewRendering, line: UInt = #line) async throws {
        let library = library, gate = Gate()
        library.photos["a"] = .init(kept: testPicture(480, 320))
        library.starting = { _, rendering in if rendering == held { await gate.wait() } }
        let book = book()
        await book.open([FakeLibrary.reference("a")])
        await eventually("begun", line: line) { library.made.last?.1 == held }
        library.edit("a") { $0.title = "T" }
        library.emit(.changed(["a"]))
        await eventually("seen", line: line) { await self.title("a", book) == "T" }
        await gate.open()
        await book.settle()
        let state = await book.states["a"]
        XCTAssertEqual(state?.isAvailable, true, line: line)
        XCTAssertEqual(state?.fact?.facts.provided["title"], "T", line: line)
        XCTAssertEqual(facts.fact("a"), state?.fact, line: line)
        XCTAssertEqual(library.made.map(\.1), [.fallback, .always], line: line)
        await book.close()
    }

    /// As above, for pictures that wait behind another: a first preview, and a refresh.
    func testATitleThatChangesWhileThePreviewWaitsIsKept() async throws {
        library.photos = ["a": .init(), "new": .init(), "old": .init()]
        await refresh(["old"])
        let library = library, gate = Gate(), before = library.made.count
        library.starting = { id, _ in if id == "a" { await gate.wait() } }
        let book = book()
        await book.open(["a", "old"].map(FakeLibrary.reference))
        await eventually("busy") { library.made.count == before + 1 }
        await book.open(["a", "old", "new"].map(FakeLibrary.reference))
        await book.refresh(["old"])
        for id in ["old", "new"] { library.edit(id) { $0.title = "T" } }
        library.emit(.changed(["old", "new"]))
        for id in ["old", "new"] { await eventually("seen") { await self.title(id, book) == "T" } }
        await gate.open()
        await book.settle()
        for id in ["old", "new"] {
            let found = await title(id, book)
            XCTAssertEqual(found, "T", id)
            XCTAssertEqual(facts.fact(id)?.facts.provided["title"], "T", id)
        }
        XCTAssertEqual(library.made[before...].map { "\($0.0) \($0.1)" }.sorted(), ["a fallback", "new fallback", "old always"])
        await book.close()
    }

    /// A look whose library answers late says nothing about what a later look found.
    func testALateObservationDoesNotReplaceANewerOne() async throws {
        let made = try await answerLate { await $0.retry() }
        XCTAssertEqual(made, [])
    }
    /// And a refresh that was overtaken so is made all the same.
    func testARefreshThatALaterLookOvertookIsMade() async throws {
        let made = try await answerLate { await $0.refresh(["a"]) }
        XCTAssertEqual(made, [.always])
    }

    /// Holds back what the library answers to `look` while a later look finds a new title; returns the previews made since.
    private func answerLate(to look: @escaping @Sendable (BookPictures) async -> Void) async throws -> [PreviewRendering] {
        library.photos["a"] = .init()
        let library = library, book = book(), gate = Gate(), first = Flag()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        library.observing = {
            if await first.isSet { return }
            await first.set()
            await gate.wait()
        }
        let before = library.made.count
        let late = Task { await look(book) }
        await eventually("held back") { await first.isSet }
        library.edit("a") { $0.title = "T" }
        library.emit(.changed(["a"]))
        await eventually("seen") { await self.title("a", book) == "T" }
        await gate.open()
        await late.value
        await book.settle()
        let state = await book.states["a"]
        XCTAssertEqual(state?.fact?.facts.provided["title"], "T")
        XCTAssertEqual(state?.fact, facts.fact("a"))
        await book.close()
        return library.made[before...].map(\.1)
    }

    private static let unreadable = PictureProblem(state: .unreadable, text: "It took too long.")

    /// The look that a refresh overtook is left out, so the refresh keeps the title both found, though no preview comes.
    func testARefreshThatFailsKeepsTheTitleItFound() async throws {
        library.photos["a"] = .init()
        let library = library, book = book(), gate = Gate(), first = Flag()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        library.observing = {
            if await first.isSet { return }
            await first.set()
            await gate.wait()
        }
        library.refusal = { Self.unreadable }
        library.edit("a") { $0.title = "T" }
        library.emit(.changed(["a"]))
        await eventually("held back") { await first.isSet }
        await book.refresh(["a"])
        await gate.open()
        await book.settle()
        try await assertTitled(book)
        await book.close()
    }

    /// The first refresh records the title from before, while a second one waits that fails.
    func testARefreshBehindAnotherKeepsTheTitleFoundMeanwhile() async throws {
        library.photos["a"] = .init()
        let library = library, book = book(), gate = Gate()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        let before = library.made.count
        library.starting = { _, _ in await gate.wait() }
        library.refusal = { library.made.count > before + 1 ? Self.unreadable : nil }
        await book.refresh(["a"])
        await eventually("begun") { library.made.count == before + 1 }
        library.edit("a") { $0.title = "T" }
        library.emit(.changed(["a"]))
        await eventually("seen") { await self.title("a", book) == "T" }
        await book.refresh(["a"])
        await gate.open()
        await book.settle()
        XCTAssertEqual(library.made.count, before + 2)
        try await assertTitled(book)
        await book.close()
    }

    /// Shown by its older preview, with the title and the revision of the library, in the book and in its facts.
    private func assertTitled(_ book: BookPictures, line: UInt = #line) async throws {
        let state = try shown(await book.states["a"], line: line)
        XCTAssertEqual(state.problem, Self.unreadable.text, line: line)
        XCTAssertEqual(state.fact.facts.provided["title"], "T", line: line)
        XCTAssertEqual(state.fact.revisions?.revision, "r0T", line: line)
        XCTAssertEqual(facts.fact("a"), state.fact, line: line)
    }

    /// A later look that could not read a picture does not hide an earlier one that did.
    func testAPassingFailureDoesNotHideAnEarlierAnswer() async throws {
        let isAvailable = try await failLater(Self.unreadable)
        XCTAssertTrue(isAvailable)
    }
    /// One that found the library away does.
    func testALibraryThatWentAwayHidesAnEarlierAnswer() async throws {
        let isAvailable = try await failLater(PictureProblem(state: .offline, text: "Away."))
        XCTAssertFalse(isAvailable)
    }

    /// Holds back a look that reads the picture until a later one has failed; returns whether the picture is there then.
    private func failLater(_ problem: PictureProblem) async throws -> Bool {
        library.photos["a"] = .init()
        let library = library, book = book(), gate = Gate(), first = Flag()
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        library.observing = {
            if await first.isSet { return }
            await first.set()
            await gate.wait()
        }
        let early = Task { await book.retry() }
        await eventually("held back") { await first.isSet }
        library.edit("a") { $0.problem = problem }
        library.emit(.changed(["a"]))
        await eventually("failed") { await book.states["a"]?.problem == problem }
        await gate.open()
        await early.value
        await book.settle()
        let isAvailable = await book.states["a"]?.isAvailable == true
        await book.close()
        return isAvailable
    }

    /// Facts that stop the fetch once it has recorded a preview, before the book hears of it.
    private final class StoppingFacts: PictureFactStore, @unchecked Sendable {
        private let memory = PictureFactMemory(), lock = NSLock()
        private var stop: (@Sendable () -> Void)?
        init(_ stop: @escaping @Sendable () -> Void) { self.stop = stop }
        func fact(_ id: String) -> PictureFact? { memory.fact(id) }
        func record(_ fact: PictureFact, for id: String) {
            memory.record(fact, for: id)
            let once: (@Sendable () -> Void)? = lock.withLock { defer { stop = nil }; return stop }
            once?()
        }
    }

    func testAPreviewALookFindsBeforeItsFetchIsHeardIsToldOnce() async throws {
        library.photos["a"] = .init(kept: testPicture(1440, 960))
        let library = library, gate = DispatchSemaphore(value: 0)
        let own = StoppingFacts { library.emit(.changed(["a"])); gate.wait() }
        let book = book(own), heard = Heard(book)
        await book.open([FakeLibrary.reference("a")])
        await eventually("the look told") { !heard.changes.isEmpty }
        XCTAssertEqual(heard.changes, [PictureChanges(pictures: ["a"], redrawn: ["a"])])
        heard.clear()
        gate.signal()
        await book.settle()
        // Whatever the fetch told comes before this or with it.
        library.edit("a") { $0.title = "T" }
        await book.retry()
        await eventually("the title told") { !heard.changes.isEmpty && heard.changed.pictures == ["a"] }
        XCTAssertEqual(heard.changes, [PictureChanges(pictures: ["a"])])
        await book.close()
    }

    func testNothingIsToldWhileTheUserEdits() async throws {
        library.photos = ["a": .init(), "b": .init()]
        let time = ManualClock(), book = book(clock: time.clock), heard = Heard(book)
        await book.open(["a", "b"].map(FakeLibrary.reference))
        await book.settle()
        await opened(["a", "b"], heard, time)
        await book.setEditing(true)
        // One after the other: told during the edit, they would be two events.
        for id in ["a", "b"] {
            library.edit(id) { $0.title = "T" }
            library.emit(.changed([id]))
            time.advance(.milliseconds(60))
            await settle(book)
            let found = await title(id, book)
            XCTAssertEqual(found, "T")
        }
        XCTAssertEqual(heard.changes, [])
        await book.setEditing(false)
        await eventually("told") { !heard.changes.isEmpty }
        XCTAssertEqual(heard.changes, [PictureChanges(pictures: ["a", "b"])])
        await book.close()
    }

    func testAPreviewThatCannotBeHadIsNotAskedForForEver() async throws {
        library.photos["a"] = .init(kept: Data("broken".utf8))
        let book = book(), picture = [FakeLibrary.reference("a")]
        await book.open(picture)
        await book.settle()
        let states = await book.open(picture)
        await book.settle()
        XCTAssertEqual(states["a"]?.problem?.state, .unreadable)
        XCTAssertEqual(library.made.count, 1)
        library.edit("a") { $0.kept = nil }
        await book.retry()
        await book.settle()
        let after = await book.states["a"]
        XCTAssertEqual(after?.isAvailable, true)
        await book.close()
    }

    func testGoingAwayAndComingBack() async throws {
        library.photos["a"] = .init()
        let book = book(), heard = Heard(book)
        await book.open([FakeLibrary.reference("a")])
        await book.settle()
        let digest = await book.states["a"]?.fact?.digest
        let away = PictureProblem(state: .offline, text: "Away.")
        library.edit("a") { $0.problem = away }
        library.setStatus(.offline("Away."))
        library.emit(.changed(["a"]))
        // Its last preview still draws it.
        await eventually("away") { if case .unavailable(away, let fact?)? = await book.states["a"] { return fact.digest == digest }; return false }
        library.edit("a") { $0.problem = nil }
        library.setStatus(.ready)
        library.emit(.changed(["a"]))
        await eventually("back") { await book.states["a"]?.isAvailable == true }
        await eventually("told") { heard.all.contains(.status(.lightroom, .ready)) }
        XCTAssertEqual(library.made.count, 1)
        await book.close()
    }

    func testClosingStopsAtOnceAndTheRestComesNextTime() async throws {
        let ids = (0..<40).map { String(format: "%03d", $0) }
        for id in ids { library.photos[id] = .init(content: Int(id)!) }
        // The later ones take a minute, unless they are cancelled.
        library.during = { id in if id >= "010" { try? await Task.sleep(for: .seconds(60)) } }
        let book = book()
        await book.open(ids.map(FakeLibrary.reference))
        await eventually("some") { self.names(self.previews.folder).filter { $0.contains("-preview-v1.") }.count == 10 }
        let started = Date()
        await book.close()
        XCTAssertLessThan(Date().timeIntervalSince(started), 30)
        XCTAssertLessThan(library.made.count, 15)
        XCTAssertEqual(names(staging), [])
        library.during = nil
        let next = self.book()
        await next.open(ids.map(FakeLibrary.reference))
        await next.settle()
        let states = await next.states
        XCTAssertTrue(states.values.allSatisfy(\.isAvailable))
        await next.close()
    }

    func testABusyConsumerGetsOneEventForMany() async {
        let mailbox = PictureMailbox()
        for id in ["a", "b", "c"] { mailbox.put(.changed(PictureChanges(pictures: [id]))); mailbox.put(.progress(.init(done: 1, total: 3))) }
        mailbox.put(.status(.photos, .ready)); mailbox.put(.status(.photos, .needsPermission(canAsk: false)))
        mailbox.close()
        var events: [PictureEvent] = []
        while let event = await mailbox.next() { events.append(event) }
        XCTAssertEqual(events, [.status(.photos, .needsPermission(canAsk: false)), .changed(PictureChanges(pictures: ["a", "b", "c"])), .progress(.init(done: 1, total: 3))])
    }
}
