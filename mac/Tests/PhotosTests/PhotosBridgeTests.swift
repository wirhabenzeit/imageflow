import XCTest
@testable import ImageFlowCanvas

/// The app's side of Apple Photos for the document service: the bridge answers the service's requests from a library
/// (the fake one here: PhotoKit is never touched), reports what changes, and a service that replaces a dead one is
/// greeted afresh.
@MainActor
final class PhotosBridgeTests: XCTestCase {
    /// An app's channel and a service's channel wired to each other, as the pipes of a real service are.
    private final class Link {
        let app: ServiceChannel
        let service: ServiceChannel
        private var appToService: ((Data) -> Void)?
        private var serviceToApp: ((Data) -> Void)?

        init() {
            // Placeholders until both exist.
            var toService: (Data) -> Void = { _ in }
            var toApp: (Data) -> Void = { _ in }
            app = ServiceChannel(write: { toService($0) }, log: { _ in })
            service = ServiceChannel(write: { toApp($0) }, log: { _ in })
            let app = app, service = service
            toService = { data in Task { @MainActor in service.receive(data.dropLast())?() } }
            toApp = { data in Task { @MainActor in app.receive(data.dropLast())?() } }
        }
    }

    private var temporary: [URL] = []

    override func tearDown() async throws {
        for url in temporary { try? FileManager.default.removeItem(at: url) }
        temporary = []
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-photos-tests-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporary.append(url)
        return url
    }

    private func library(status: String = "authorized", onRequest: String = "authorized", delayMs: Int = 0) -> FakePhotosLibrary {
        var first = FakePhotosLibrary.Asset(local: "L1", cloud: "C1", width: 2000, height: 1000, color: "#c0562f")
        first.created = 1_700_000_000_000
        first.offsetMinutes = 60
        first.caption = "A cove"
        first.keywords = ["sea"]
        first.favorite = true
        var second = FakePhotosLibrary.Asset(local: "L2", cloud: "C2", width: 600, height: 800, color: "#3a62b3")
        second.missing = true
        return FakePhotosLibrary(status: status, onRequest: onRequest, imageDelayMs: delayMs,
                                 assets: [first, FakePhotosLibrary.Asset(local: "L3", cloud: "C3", width: 640, height: 480, color: "#44aa66"), second])
    }

    /// Sends a request from the service and waits for its reply.
    private func ask<R: ServiceRequest>(_ link: Link, _ request: R) async -> Result<R.Reply, ServiceFailure> {
        await withCheckedContinuation { continuation in
            link.service.send(request) { continuation.resume(returning: $0) }
        }
    }

    private func until(_ message: String, _ condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened: " + message)
    }

    // MARK: Answers

    func testAnswersEachRequest() async throws {
        let link = Link(), fake = library()
        let bridge = PhotosBridge(library: fake, channel: link.app)
        _ = bridge

        let clouds = try await ask(link, PhotosCloudIdentifiersRequest(locals: ["L1", "nope"])).get()
        XCTAssertEqual(clouds.identifiers, ["C1", nil])
        let locals = try await ask(link, PhotosLocalIdentifiersRequest(clouds: ["C3", "C2", "x"])).get()
        XCTAssertEqual(locals.identifiers, ["L3", nil, nil])
        let facts = try await ask(link, PhotosFactsRequest(locals: ["L1", "L2", "gone"])).get().facts
        XCTAssertEqual(facts.count, 3)
        XCTAssertEqual(facts[0]?.width, 2000)
        XCTAssertEqual(facts[0]?.height, 1000)
        XCTAssertEqual(facts[0]?.created, 1_700_000_000_000)
        XCTAssertEqual(facts[0]?.offsetMinutes, 60)
        XCTAssertEqual(facts[0]?.caption, "A cove")
        XCTAssertEqual(facts[0]?.keywords, ["sea"])
        XCTAssertEqual(facts[0]?.favorite, true)
        XCTAssertNil(facts[1], "a photo the library lost has no facts")
        XCTAssertNil(facts[2])
        XCTAssertEqual(bridge.activity.answered["photosFacts"], 1)
    }

    func testLeavesTheTrackingToTheAppWhereTheAppWatches() async throws {
        let link = Link(), fake = library()
        fake.track(["L1"])
        let bridge = PhotosBridge(library: fake, channel: link.app, isWatched: false)
        var heard: [String] = []
        link.service.answer(PhotosChangedRequest.self) { heard += $0.locals; return PhotosDone() }
        link.service.answer(PhotosStatusRequest.self) { heard.append($0.status); return PhotosDone() }
        _ = bridge.hello(protocolVersion: 1, hiddenPages: nil)
        bridge.helloAnswered()
        _ = try await ask(link, PhotosTrackRequest(locals: [], generation: 1)).get()
        fake.emitChange(["L1"])
        fake.setStatus("denied")
        await until("the status arrived") { !heard.isEmpty }
        XCTAssertEqual(heard, ["denied"], "a change is not for the service")
        bridge.stop()
        XCTAssertEqual(fake.trackedSets, [["L1"]])
    }

    func testImageIsWrittenToTheFileTheServiceNames() async throws {
        let link = Link(), fake = library()
        _ = PhotosBridge(library: fake, channel: link.app)
        let directory = folder()
        let preview = directory.appendingPathComponent("preview.jpg").path
        let full = directory.appendingPathComponent("full.jpg").path

        let small = try await ask(link, PhotosImageRequest(local: "L1", file: preview, full: false, id: 7)).get()
        XCTAssertEqual(small, PhotosImageResult(width: 1400, height: 700), "a preview is 1400 px on its long edge")
        let big = try await ask(link, PhotosImageRequest(local: "L1", file: full, full: true, id: 8)).get()
        XCTAssertEqual(big, PhotosImageResult(width: 2000, height: 1000))
        for path in [preview, full] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            XCTAssertEqual(Array(data.prefix(2)), [0xff, 0xd8], "\(path) is a JPEG")
            XCTAssertNotNil(NSImage(data: data))
        }
        XCTAssertEqual(fake.imageRequests, ["L1", "L1"])
        // A photo the library lost fails as one that vanished.
        let lost = await ask(link, PhotosImageRequest(local: "L2", file: directory.appendingPathComponent("x.jpg").path, full: false, id: 9))
        XCTAssertEqual(lost.failureCode, "PHPhotosErrorDomain:3201")
    }

    func testCancellingARequestFailsItAsCancelled() async throws {
        let link = Link(), fake = library(delayMs: 4000)
        let bridge = PhotosBridge(library: fake, channel: link.app)
        let file = folder().appendingPathComponent("slow.jpg").path
        var reply: Result<PhotosImageResult, ServiceFailure>?
        let id = link.service.send(PhotosImageRequest(local: "L1", file: file, full: false, id: 3)) { reply = $0 }
        await until("the picture was asked for") { fake.imageRequests == ["L1"] }
        link.service.cancel(id)
        await until("the request ended") { reply != nil }
        XCTAssertEqual(reply?.failureCode, "ImageFlowPhotos:3072")
        XCTAssertEqual(bridge.activity.cancelled, 1)
        XCTAssertEqual(fake.cancelledImages, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }

    func testProgressIsReportedByRequestID() async throws {
        let link = Link(), fake = library(delayMs: 80)
        _ = PhotosBridge(library: fake, channel: link.app)
        var heard: [(Int, Double)] = []
        link.service.answer(PhotosProgressRequest.self) { heard.append(($0.id, $0.fraction)); return PhotosDone() }
        _ = try await ask(link, PhotosImageRequest(local: "L1", file: folder().appendingPathComponent("p.jpg").path, full: false, id: 41)).get()
        await until("progress arrived") { heard.last?.1 == 1 }
        XCTAssertTrue(heard.allSatisfy { $0.0 == 41 })
        XCTAssertEqual(heard.map(\.1), heard.map(\.1).sorted())
    }

    func testWithoutAccessEveryRequestFailsWithTheNoAccessCode() async throws {
        let link = Link(), fake = library(status: "notDetermined", onRequest: "denied")
        _ = PhotosBridge(library: fake, channel: link.app)
        for result in [await ask(link, PhotosFactsRequest(locals: ["L1"])).failureCode,
                       await ask(link, PhotosCloudIdentifiersRequest(locals: ["L1"])).failureCode,
                       await ask(link, PhotosLocalIdentifiersRequest(clouds: ["C1"])).failureCode,
                       await ask(link, PhotosImageRequest(local: "L1", file: "/nowhere", full: false, id: 1)).failureCode] {
            XCTAssertEqual(result, "ImageFlowPhotos:3311")
        }
        let answered = try await ask(link, PhotosRequestAccessRequest()).get().status
        XCTAssertEqual(answered, "denied")
        XCTAssertEqual(fake.requestAccessCalls, 1)
        // Asked again, it does not ask the system again.
        let again = try await ask(link, PhotosRequestAccessRequest()).get().status
        XCTAssertEqual(again, "denied")
        XCTAssertEqual(fake.status, "denied")
    }

    // MARK: What the app reports

    func testStatusAndChangesAreReportedOnceTheServiceGreeted() async throws {
        let link = Link(), fake = library(status: "notDetermined", onRequest: "authorized")
        let bridge = PhotosBridge(library: fake, channel: link.app)
        var statuses: [String] = [], changes: [[String]] = []
        link.service.answer(PhotosStatusRequest.self) { statuses.append($0.status); return PhotosDone() }
        link.service.answer(PhotosChangedRequest.self) { changes.append($0.locals); return PhotosDone() }

        // Before the greeting nothing is said, and the greeting carries the status.
        fake.setStatus("denied")
        fake.emitChange(["early"])
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(statuses, [])
        let hello = bridge.hello(protocolVersion: ServiceProtocol.version, hiddenPages: true)
        XCTAssertEqual(hello.photos, "denied")
        XCTAssertEqual(hello.hiddenPages, true)
        bridge.helloAnswered()

        fake.setStatus("authorized")
        await until("the status was reported") { statuses == ["authorized"] }
        fake.setStatus("authorized")
        fake.emitChange(["L1", "L3"])
        fake.emitChange([])
        await until("the change was reported") { changes == [["L1", "L3"]] }
        XCTAssertEqual(bridge.activity.statusesSent, ["authorized"])
        XCTAssertEqual(statuses, ["authorized"], "a status that did not change is not reported")
    }

    func testAStatusThatMovedBetweenTheGreetingAndItsAnswerIsReported() async throws {
        let link = Link(), fake = library(status: "notDetermined")
        let bridge = PhotosBridge(library: fake, channel: link.app)
        var statuses: [String] = []
        link.service.answer(PhotosStatusRequest.self) { statuses.append($0.status); return PhotosDone() }
        _ = bridge.hello(protocolVersion: ServiceProtocol.version, hiddenPages: nil)
        fake.setStatus("authorized")
        bridge.helloAnswered()
        await until("the new status was reported") { statuses == ["authorized"] }
    }

    func testAnOlderTrackGenerationIsIgnored() async throws {
        let link = Link(), fake = library()
        let bridge = PhotosBridge(library: fake, channel: link.app)
        _ = try await ask(link, PhotosTrackRequest(locals: ["A"], generation: 1)).get()
        _ = try await ask(link, PhotosTrackRequest(locals: ["A", "B"], generation: 3)).get()
        _ = try await ask(link, PhotosTrackRequest(locals: ["C"], generation: 2)).get()
        XCTAssertEqual(fake.trackedSets, [["A"], ["A", "B"]])
        XCTAssertEqual(bridge.activity.tracked, ["A", "B"])
        XCTAssertEqual(bridge.activity.generation, 3)
    }

    // MARK: A service that replaces a dead one

    func testAReplacementServiceLearnsTheStatusAndCanAskForPictures() async throws {
        let fake = library(status: "notDetermined", onRequest: "authorized")

        let first = Link()
        let before = PhotosBridge(library: fake, channel: first.app)
        XCTAssertEqual(before.hello(protocolVersion: ServiceProtocol.version, hiddenPages: nil).photos, "notDetermined")
        before.helloAnswered()
        _ = try await ask(first, PhotosTrackRequest(locals: ["L1"], generation: 1)).get()
        var heardByDead: [String] = []
        first.service.answer(PhotosStatusRequest.self) { heardByDead.append($0.status); return PhotosDone() }

        // The service dies; the window stops its bridge and starts a new service, with a bridge of its own.
        before.stop()
        XCTAssertEqual(fake.trackedSets.last, [], "the dead service's photos are not tracked any more")
        _ = await fake.requestAccess()

        let second = Link()
        let after = PhotosBridge(library: fake, channel: second.app)
        XCTAssertEqual(after.hello(protocolVersion: ServiceProtocol.version, hiddenPages: nil).photos, "authorized",
                       "the new service is greeted with the status as it is now")
        after.helloAnswered()
        let file = folder().appendingPathComponent("again.jpg").path
        let picture = try await ask(second, PhotosImageRequest(local: "L3", file: file, full: false, id: 1)).get()
        XCTAssertEqual(picture, PhotosImageResult(width: 640, height: 480))
        _ = try await ask(second, PhotosTrackRequest(locals: ["L3"], generation: 1)).get()
        XCTAssertEqual(fake.trackedSets.last, ["L3"], "the new service's generations count from its own start")
        XCTAssertEqual(after.activity.generation, 1)
        XCTAssertEqual(heardByDead, [], "nothing is said to the dead service")
    }

    func testAStoppedBridgeSaysNothingMore() async throws {
        let link = Link(), fake = library()
        let bridge = PhotosBridge(library: fake, channel: link.app)
        var heard = 0
        link.service.answer(PhotosStatusRequest.self) { _ in heard += 1; return PhotosDone() }
        link.service.answer(PhotosChangedRequest.self) { _ in heard += 1; return PhotosDone() }
        _ = bridge.hello(protocolVersion: ServiceProtocol.version, hiddenPages: nil)
        bridge.helloAnswered()
        bridge.stop()
        fake.setStatus("denied")
        fake.emitChange(["L1"])
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(heard, 0)
    }

    // MARK: The library

    func testTheFakeIsChosenOnlyUnderTheTestControlWithAFixture() throws {
        let fixture = folder().appendingPathComponent("photos.json")
        try Data(#"{"status":"denied","assets":[{"local":"L","cloud":"C","width":10,"height":10}]}"#.utf8).write(to: fixture)
        let environment = ["IMAGEFLOW_TEST_CONTROL": "1", "IMAGEFLOW_FAKE_PHOTOS": fixture.path]
        let fake = PhotosLibraries.make(environment)
        XCTAssertTrue(fake is FakePhotosLibrary)
        XCTAssertEqual(fake.status, "denied")
        XCTAssertFalse(PhotosLibraries.make(["IMAGEFLOW_FAKE_PHOTOS": fixture.path]) is FakePhotosLibrary)
        XCTAssertFalse(PhotosLibraries.make(["IMAGEFLOW_TEST_CONTROL": "1"]) is FakePhotosLibrary)
        // A fixture that cannot be read never means the user's library.
        XCTAssertEqual((PhotosLibraries.make(["IMAGEFLOW_TEST_CONTROL": "1", "IMAGEFLOW_FAKE_PHOTOS": fixture.path + ".gone"]) as? FakePhotosLibrary)?.status, "unsupported-build")
    }

    func testExifOffsetsAreReadAsPhotoKitsAddonReadsThem() {
        XCTAssertEqual(CaptureOffsets.exifOffsetMinutes("+06:00"), 360)
        XCTAssertEqual(CaptureOffsets.exifOffsetMinutes(" -03:30 "), -210)
        XCTAssertEqual(CaptureOffsets.exifOffsetMinutes("+14:00"), 840)
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("+15:00"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("-13:00"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("+05:60"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("+6:00"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("0600"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes("+0٦:00"))
        XCTAssertNil(CaptureOffsets.exifOffsetMinutes(nil))
    }

    func testAFailureCarriesItsCodeAndTheNetworkErrorUnderneath() {
        let network = NSError(domain: NSURLErrorDomain, code: -1009, userInfo: [NSLocalizedDescriptionKey: "offline"])
        let middle = NSError(domain: "CloudPhotoLibraryErrorDomain", code: 7, userInfo: [NSUnderlyingErrorKey: network])
        let outer = NSError(domain: "PHPhotosErrorDomain", code: 3169, userInfo: [NSLocalizedDescriptionKey: "Network error", NSUnderlyingErrorKey: middle])
        let failure = PhotoKitLibrary.failure(outer)
        XCTAssertEqual(failure.code, "PHPhotosErrorDomain:3169")
        XCTAssertEqual(failure.underlying, "NSURLErrorDomain:-1009")
        XCTAssertEqual(failure.message, "Network error")
        XCTAssertNil(PhotoKitLibrary.failure(NSError(domain: "PHPhotosErrorDomain", code: 3201)).underlying)
    }
}

private extension Result where Failure == ServiceFailure {
    var failureCode: String? {
        if case .failure(let failure) = self { return failure.code }
        return nil
    }
}
