import XCTest
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary
@testable import ImageFlowPictures

/// Apple Photos over the fake library: PhotoKit is never touched.
final class PhotosProviderTests: PicturesTestCase {
    private func asset(_ n: Int, _ change: (inout FakePhotosLibrary.Asset) -> Void = { _ in }) -> FakePhotosLibrary.Asset {
        var asset = FakePhotosLibrary.Asset(local: "LOCAL-\(n)/L0/001", cloud: "CLOUD-000\(n):001:x", width: 1600, height: 1200, color: "#336699")
        change(&asset)
        return asset
    }
    private func reference(_ n: Int, local: Bool = true) -> PictureReference { .init(id: "p\(n)", locator: .photos(cloud: "CLOUD-000\(n):001:x", local: local ? "LOCAL-\(n)/L0/001" : nil)) }
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PictureProviderEvent] = []
        var all: [PictureProviderEvent] { lock.withLock { events } }
        @Sendable func add(_ event: PictureProviderEvent) { lock.withLock { events.append(event) } }
    }
    private func problem(_ observation: PictureObservation) -> PictureProblem? { if case .failure(let problem) = observation { return problem }; return nil }

    func testAccessIsAskedForAndTold() async throws {
        let library = FakePhotosLibrary(status: "notDetermined", assets: [asset(1)]), provider = PhotosProvider(library: PhotosLibrarySource(library)), events = Events()
        XCTAssertEqual(provider.status, .needsPermission(canAsk: true))
        let watch = provider.watch([reference(1)], report: events.add)
        let before = await provider.observe([reference(1)])
        XCTAssertEqual(problem(before[0]), PhotosProvider.denied)
        XCTAssertEqual(provider.repairs(for: .denied), [.allowAccess])
        XCTAssertEqual(library.requestAccessCalls, 0)
        let answer = await provider.requestAccess()
        XCTAssertEqual(answer, .ready)
        XCTAssertEqual(events.all, [.status(.ready), .changed(["p1"])])
        // What was not to be found without access is tracked now.
        await eventually("tracked") { library.trackedSets.last == ["LOCAL-1/L0/001"] }
        library.setStatus("denied")
        XCTAssertEqual(provider.status, .needsPermission(canAsk: false))
        XCTAssertEqual(events.all.suffix(2), [.status(.needsPermission(canAsk: false)), .changed(["p1"])])
        watch.cancel()
        for (name, status) in [("unsupported-build", PictureProviderStatus.unsupported("This build of ImageFlow cannot read the Photos library.")), ("restricted", .needsPermission(canAsk: false))] {
            library.setStatus(name)
            XCTAssertEqual(provider.status, status)
        }
        XCTAssertEqual(events.all.count, 4)
    }

    func testMakesPreviewsAFewAtATimeAndStopsWhenCancelled() async throws {
        let library = FakePhotosLibrary(assets: (1...9).map { asset($0) }), provider = PhotosProvider(library: PhotosLibrarySource(library))
        let made = Made()
        await provider.previews(of: (1...9).map { reference($0) } + [reference(0)], rendering: .fallback, staging: folder) { await made.add($0, $1) }
        let all = await made.all
        XCTAssertEqual(all.count, 10)
        guard case .file(let file)? = all["p1"] else { return XCTFail() }
        XCTAssertEqual(PicturePreview.pixelSize(try Data(contentsOf: file.file))?.width, 1400)
        XCTAssertEqual(file.before, file.after)
        XCTAssertEqual(all["p0"], .unavailable(PhotosProvider.gone))

        library.imageDelay = .seconds(120)
        let staging = folder!, references = (1...9).map { reference($0) }, task = Task { await provider.previews(of: references, rendering: .fallback, staging: staging) { _, _ in } }
        await eventually("started") { library.imageRequests.count == 9 + PhotosProvider.previewsAtOnce }
        task.cancel()
        await task.value
        XCTAssertEqual(library.cancelledImages, PhotosProvider.previewsAtOnce)
        XCTAssertEqual(library.imageRequests.count, 9 + PhotosProvider.previewsAtOnce)
    }

    func testReportsChangesOfWatchedPhotosAndOnesThatCome() async throws {
        let library = FakePhotosLibrary(assets: [asset(1)]), provider = PhotosProvider(library: PhotosLibrarySource(library), recheck: .milliseconds(20)), events = Events()
        let watch = provider.watch([reference(1), reference(2, local: false)], report: events.add)
        await eventually("tracked") { library.trackedSets.last == ["LOCAL-1/L0/001"] }
        library.emitChange(["LOCAL-1/L0/001", "LOCAL-9/L0/001"])
        XCTAssertEqual(events.all, [.changed(["p1"])])
        library.replaceAssets([asset(1), asset(2)])
        await eventually("came") { events.all.last == .changed(["p2"]) }
        XCTAssertEqual(library.trackedSets.last, ["LOCAL-1/L0/001", "LOCAL-2/L0/001"])
        library.emitChange(["*"])
        XCTAssertEqual(events.all.last, .changed(["p1", "p2"]))
        watch.cancel()
        XCTAssertEqual(library.trackedSets.last, [])
        let count = events.all.count
        library.emitChange(["*"])
        XCTAssertEqual(events.all.count, count)
    }

    /// A book from the fake library to the store: an edit fetches a preview, a favourite does not.
    func testABookOfPhotos() async throws {
        let library = FakePhotosLibrary(assets: [asset(1), asset(2)]), provider = PhotosProvider(library: PhotosLibrarySource(library)), facts = PictureFactMemory(), store = try store()
        let book = BookPictures(providers: [provider], store: store, facts: facts, staging: folder.appendingPathComponent("staging"), pace: .init(quiet: .milliseconds(20), most: .milliseconds(100), events: .milliseconds(10)))
        await book.open([reference(1), reference(2)])
        await book.settle()
        let digests = [facts.fact("p1")?.digest, facts.fact("p2")?.digest]
        await eventually("tracked") { library.trackedSets.last?.count == 2 }
        library.replaceAssets([asset(1) { $0.adjusted = 5; $0.color = "#cc3300" }, asset(2) { $0.favorite = true }])
        library.emitChange(["LOCAL-1/L0/001", "LOCAL-2/L0/001"])
        await eventually("edited") { facts.fact("p1")?.revisions?.contentRevision == "5:1600x1200:compressed" }
        await book.settle()
        XCTAssertNotEqual(facts.fact("p1")?.digest, digests[0])
        XCTAssertEqual(facts.fact("p2")?.digest, digests[1])
        XCTAssertEqual(facts.fact("p2")?.facts.extra?["favorite"], .bool(true))
        XCTAssertEqual(library.imageRequests.count, 3)
        await book.close()
    }

    private func droneFacts(_ dateTime: String) -> PictureFacts {
        var facts = PictureFacts(width: 3, height: 2)
        facts.captured = .init(dateTime: dateTime, offset: nil)
        (facts.latitude, facts.longitude) = (47.37, 8.54)
        return facts
    }

    func testAPlaceTellsAMissingOffset() async throws {
        let calls = Counter()
        let zones = PlaceZones(lookup: { _, _ in await calls.add(); return .zone(TimeZone(identifier: "Europe/Zurich")!) })
        let winter = droneFacts("2026-01-05T12:00:00"), summer = droneFacts("2026-07-05T12:00:00")
        let isUnknown = await zones.placed(winter).isUnknown
        XCTAssertTrue(isUnknown)
        // Two books at once ask once.
        async let one = zones.look([("w", winter)])
        async let two = zones.look([("s", summer), ("x", PictureFacts(width: 1, height: 1))])
        let found = await [one, two]
        XCTAssertEqual(found, [["w"], ["s"]])
        let placed = await [zones.placed(winter), zones.placed(summer)]
        XCTAssertEqual(placed.map(\.facts.captured?.offset), ["+01:00", "+02:00"])
        let count = await calls.count
        XCTAssertEqual(count, 1)
    }

    /// Lightroom's pictures and those of Apple Photos ask the same zones.
    func testAPlaceIsAskedOnceForAllWhoWait() async throws {
        let calls = Counter(), (answers, answer) = AsyncStream<PlaceZones.Answer>.makeStream(), zurich = PlaceZones.Answer.zone(TimeZone(identifier: "Europe/Zurich")!)
        let zones = PlaceZones { _, _ in
            await calls.add()
            return await answers.first { _ in true } ?? .unknown
        }
        let first = Task { await zones.zone(latitude: 47.37, longitude: 8.54) }
        await eventually("asked") { await calls.count == 1 }
        // In the same cell. This one does not wait on, and the question is still that of the other.
        let given = Task { await zones.zone(latitude: 47.41, longitude: 8.53) }
        await eventually("both wait") { await zones.waiting(latitude: 47.4, longitude: 8.5) == 2 }
        given.cancel()
        let none = await given.value
        XCTAssertEqual(none, .unknown)
        answer.yield(zurich)
        let told = await first.value, known = await zones.zone(latitude: 47.4, longitude: 8.5), count = await calls.count
        XCTAssertEqual([told, known], [zurich, zurich])
        XCTAssertEqual(count, 1)
    }

    func testAQuestionEndsWithTheLastWhoWaits() async throws {
        let calls = Counter(), ended = Counter()
        let zones = PlaceZones { _, _ in
            await calls.add()
            if await calls.count > 1 { return .none }
            try? await Task.sleep(for: .seconds(600))
            await ended.add()
            return .none
        }
        let asked = Task { await zones.zone(latitude: 0, longitude: 0) }
        await eventually("asked") { await calls.count == 1 }
        asked.cancel()
        let given = await asked.value
        XCTAssertEqual(given, .unknown)
        await eventually("the lookup is cancelled") { await ended.count == 1 }
        // What it said then is not kept: the next one asks anew.
        let sea = await zones.zone(latitude: 0, longitude: 0), count = await calls.count
        XCTAssertEqual(sea, PlaceZones.Answer.none)
        XCTAssertEqual(count, 2)
    }

    func testAFailedLookupIsNotKept() async throws {
        let calls = Counter(), facts = droneFacts("2026-01-05T12:00:00")
        let zones = PlaceZones(timeout: .milliseconds(20)) { _, _ in
            await calls.add()
            // The first is over only when its time is.
            if await calls.count == 1 { try? await Task.sleep(for: .seconds(600)) }
            return await calls.count < 3 ? .unknown : .none
        }
        var found = [await zones.zone(latitude: 47.37, longitude: 8.54)]
        _ = await zones.look([("a", facts)])
        // For a while now `look` asks nothing, but whoever asks for the zone does.
        _ = await zones.look([("a", facts)])
        var count = await calls.count
        XCTAssertEqual(count, 2)
        found.append(await zones.zone(latitude: 47.37, longitude: 8.54))
        XCTAssertEqual(found, [.unknown, .none])
        count = await calls.count
        XCTAssertEqual(count, 3)
    }
}
actor Counter { private(set) var count = 0; func add() { count += 1 } }
actor Made {
    private(set) var all: [String: PictureMade] = [:]
    func add(_ id: String, _ made: PictureMade) { all[id] = made }
}
