import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ImageFlowPictures

/// The nightly run (`npm run test:mac:headless`) sets it: the tests then leave nothing out (mac/README.md).
let isFullRun = ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] == "1"

/// Folders and pictures for one test, and the fixtures the Electron app's code wrote (Fixtures/make.mjs).
class PicturesTestCase: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    private(set) var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func fixture(_ name: String) throws -> Data { try Data(contentsOf: Self.fixtures.appendingPathComponent(name)) }
    func golden() throws -> PictureJSON { try PictureJSON(parsing: fixture("golden.json")) }
    func store(_ name: String = "proxies") throws -> PicturePreviewStore { try PicturePreviewStore(folder: folder.appendingPathComponent(name)) }
    func names(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// Waits for something another thread does. The limit only ends a test that hangs, so it is far longer than a busy Mac needs.
    func eventually(_ what: String, within seconds: Double = 60, file: StaticString = #filePath, line: UInt = #line, _ condition: () async -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
        XCTFail("Not in time: " + what, file: file, line: line)
    }
}

/// Time that stands still until the test moves it, for a book's pauses.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private lazy var time = start
    private var sleepers: [UUID: (until: ContinuousClock.Instant, wake: CheckedContinuation<Void, Never>)] = [:]
    var clock: PictureClock { PictureClock(now: { self.now }, sleep: { try await self.sleep($0) }) }
    var now: ContinuousClock.Instant { lock.withLock { time } }
    /// Whether somebody waits for a later time: what it does next depends on the time alone.
    var isAwaited: Bool { lock.withLock { !sleepers.isEmpty } }
    /// The same time for what counts in dates.
    var date: Date { Date(timeIntervalSinceReferenceDate: Double(start.duration(to: now).components.seconds)) }

    func advance(_ step: Duration) {
        let woken: [CheckedContinuation<Void, Never>] = lock.withLock {
            time += step
            let due = sleepers.filter { $0.value.until <= time }
            for id in due.keys { sleepers[id] = nil }
            return due.values.map(\.wake)
        }
        for own in woken { own.resume() }
    }
    private func sleep(_ until: ContinuousClock.Instant) async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let isOver: Bool = lock.withLock {
                    // Cancelled before: the handler has run already, or it waits for the lock.
                    if until <= time || Task.isCancelled { return true }
                    sleepers[id] = (until, continuation)
                    return false
                }
                if isOver { continuation.resume() }
            }
        } onCancel: { lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume() }
        try Task.checkCancellation()
    }
}

/// A frame in `color` with texture, so that it compresses as a photo does and turns show.
func testPicture(_ width: Int, _ height: Int, _ color: (Double, Double, Double) = (0.2, 0.4, 0.6), as type: UTType = .jpeg, quality: Double = 0.9, alpha: Bool = false) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    if !alpha { context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
    context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha ? 0.5 : 1))
    // The top left quarter.
    context.fill(CGRect(x: 0, y: height / 2, width: width / 4, height: height / 2))
    let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
}

/// The colour in the middle of one of the picture's four corners' cells, as fractions of its size from the top left.
func colorAt(_ x: Double, _ y: Double, of data: Data) -> (Int, Int, Int) {
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil)!
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let width = Double(image.width), height = Double(image.height)
    context.draw(image, in: CGRect(x: -(x * width).rounded(.down), y: -((1 - y) * height).rounded(.down), width: width, height: height))
    return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
}

final class PictureModelTests: PicturesTestCase {
    func testLocatorsOfEntries() throws {
        func locator(_ text: String) throws -> PictureLocator? { PictureLocator(entry: try PictureJSON(parsing: Data(text.utf8))) }
        XCTAssertEqual(try locator(#"{"photos":{"cloud":"ABCDEFGH:001:x","local":"ABCDEFGH/L0/001","name":"a.heic"}}"#), .photos(cloud: "ABCDEFGH:001:x", local: "ABCDEFGH/L0/001", name: "a.heic"))
        XCTAssertEqual(try locator(#"{"lightroom":{"catalog":"C0FFEE00-1","uuid":"6A0D2D52-2","name":"a/b"}}"#), .lightroom(catalog: "C0FFEE00-1", uuid: "6A0D2D52-2"))
        XCTAssertNil(try locator(#"{"lightroom":{"catalog":"C0FFEE00-1","uuid":"../../etc/passwd"}}"#))
        XCTAssertNil(try locator(#"{"file":"photos/a.jpg"}"#))
    }

    func testAFactKeepsWhatItDoesNotKnow() throws {
        let text = #"{"camera":{"make":"SONY"},"captured":{"dateTime":"2026-06-01T09:30:00","offset":null},"digest":"\#(String(repeating: "a", count: 64))","extra":{"rating":3,"x":[1,true]},"height":4000,"location":{"latitude":1.5,"longitude":-2},"later":{"n":1.25},"provided":{"title":"T"},"revisions":{"contentRevision":"c","revision":"r"},"verified":"2026-01-02T03:04:05.678Z","width":6000}"#
        let json = try PictureJSON(parsing: Data(text.utf8)), fact = try XCTUnwrap(PictureFact(json: json))
        XCTAssertEqual(fact.json, json)
        XCTAssertEqual(fact.revisions?.contentKey, "c")
        XCTAssertNotNil(PictureFact.now().range(of: #"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$"#, options: .regularExpression))
    }

    /// A revision that came out differently from Electron's would fetch every preview of every book again.
    func testPhotosRevisionsAndFactsAreElectrons() throws {
        for item in try XCTUnwrap(golden()["photos"]?.array) {
            let row = try JSONDecoder().decode(PhotosRow.self, from: XCTUnwrap(item["row"]).data())
            let revisions = PhotosProvider.revisions(row)
            XCTAssertEqual(revisions.revision, item["revisions"]?["revision"]?.string)
            XCTAssertEqual(revisions.contentRevision, item["revisions"]?["contentRevision"]?.string)
            try assertFacts(PhotosProvider.facts(row), item["facts"])
        }
        for item in try XCTUnwrap(golden()["failures"]?.array) {
            let parts = try XCTUnwrap(item["code"]?.string).split(separator: ":")
            let problem = PhotosProvider.problem(PhotosSourceFailure(message: "Message", code: String(parts[0]) + ":" + String(Int(parts[1])!)))
            XCTAssertEqual(problem.state.rawValue, item["state"]?.string)
            XCTAssertEqual(problem.text, item["problem"]?.string)
        }
    }

    func assertFacts(_ facts: PictureFacts, _ expected: PictureJSON?, file: StaticString = #filePath, line: UInt = #line) throws {
        var json = try XCTUnwrap(PictureFact(digest: "", facts: facts, revisions: nil, verified: "").json.object)
        json["digest"] = nil; json["verified"] = nil
        XCTAssertEqual(.object(json), expected, file: file, line: line)
    }
}

final class PicturePreviewStoreTests: PicturesTestCase {
    func testReadsAStoreElectronWrote() throws {
        let copy = folder.appendingPathComponent("proxies")
        try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent("store"), to: copy)
        let store = try PicturePreviewStore(folder: copy), digests = try XCTUnwrap(golden()["store"])
        let landscape = try XCTUnwrap(digests["landscape"]?.string), clear = try XCTUnwrap(digests["clear"]?.string), original = try XCTUnwrap(digests["original"]?.string)
        XCTAssertEqual(PicturePreview.pixelSize(try XCTUnwrap(store.bytes(landscape)))?.width, 480)
        XCTAssertEqual(store.path(clear)?.pathExtension, "png")
        // The digest of a provider picture is its bytes'; that of a file photo's proxy is the original's.
        XCTAssertEqual(PictureHash.sha256(store.bytes(landscape)!), landscape)
        XCTAssertNotEqual(PictureHash.sha256(store.bytes(original)!), original)
        for digest in [landscape, clear, original] { XCTAssertTrue(PicturePreview.isWhole(store.bytes(digest)!)) }
        XCTAssertNil(store.path(String(repeating: "0", count: 64)))
    }

    /// The other way: the Electron app's own code reads what Swift wrote, and shares its renditions.
    func testElectronReadsAStoreSwiftWrote() async throws {
        let root = Self.fixtures.appendingPathComponent("../../../..").standardizedFileURL
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { $0 + "/node" }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules/sharp").path), let program = node.first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("Needs node and the repository's node_modules.")
        }
        let store = try store(), jpeg = try PicturePreview.compact(testPicture(2000, 1000)), png = try PicturePreview.compact(testPicture(300, 200, as: .png, alpha: true))
        try store.put(PictureHash.sha256(jpeg), jpeg)
        try store.put(PictureHash.sha256(png), png)
        let original = folder.appendingPathComponent("original.jpg")
        try testPicture(900, 600).write(to: original)
        let renditions = try PictureRenditions(folder: folder.appendingPathComponent("renditions"))

        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = [Self.fixtures.appendingPathComponent("make.mjs").path, "check", store.folder.path, original.path, renditions.folder.path]
        process.standardOutput = pipe
        try process.run()
        let answer = try PictureJSON(parsing: pipe.fileHandleForReading.readDataToEndOfFile())
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(answer["read"]?[PictureHash.sha256(jpeg)], .object(["name": .string(PictureHash.sha256(jpeg) + "-preview-v1.jpg"), "width": .number(1400), "height": .number(700), "format": .string("jpeg")]))
        XCTAssertEqual(answer["read"]?[PictureHash.sha256(png)]?["format"], .string("png"))
        // The thumbnail it made is the one Swift looks for.
        let source = try XCTUnwrap(PictureRenditions.Source(original: original))
        XCTAssertEqual(source.key, answer["key"]?.string)
        XCTAssertEqual(renditions.stored(source, .thumb)?.lastPathComponent, answer["thumb"]?.string)
    }

    func testStoresOnePreviewOfADigestAtomically() throws {
        let store = try store(), digest = String(repeating: "a", count: 64), jpeg = testPicture(200, 100), png = testPicture(200, 100, as: .png)
        try store.put(digest, jpeg)
        XCTAssertEqual(store.bytes(digest), jpeg)
        try store.put(digest, png)
        XCTAssertEqual(names(store.folder), [digest + "-preview-v1.png"])
    }

    func testRefusesWhatIsNoWholePicture() throws {
        let store = try store(), digest = String(repeating: "a", count: 64), jpeg = testPicture(400, 300), png = testPicture(400, 300, as: .png)
        for bytes in [Data(), Data("GIF89a".utf8), jpeg.prefix(jpeg.count / 2), png.prefix(png.count / 2), jpeg.prefix(jpeg.count - 2)] {
            XCTAssertThrowsError(try store.put(digest, Data(bytes)))
        }
        XCTAssertThrowsError(try store.put("../" + digest, jpeg))
        XCTAssertThrowsError(try store.put(digest, jpeg + Data(count: PicturePreviewStore.maximumPreviewBytes)))
        XCTAssertEqual(names(store.folder), [])
    }

    func testNeverFollowsASymbolicLink() throws {
        let store = try store(), digest = String(repeating: "b", count: 64), file = folder.appendingPathComponent("elsewhere.jpg")
        try testPicture(20, 20).write(to: file)
        try FileManager.default.createSymbolicLink(at: store.folder.appendingPathComponent(digest + "-preview-v1.jpg"), withDestinationURL: file)
        XCTAssertNil(store.path(digest))
    }

    func testPrunesWhatWasUsedLongestAgo() throws {
        let store = try store(), bytes = testPicture(300, 200), digests = ["a", "b", "c"].map { String(repeating: $0, count: 64) }
        func age(_ name: String, days: Double) { 
            var times = [timespec(tv_sec: Int(Date().timeIntervalSince1970 - days * 86_400), tv_nsec: 0), timespec(tv_sec: Int(Date().timeIntervalSince1970 - days * 86_400), tv_nsec: 0)]
            XCTAssertEqual(utimensat(AT_FDCWD, store.folder.appendingPathComponent(name).path, &times, 0), 0)
        }
        for (index, digest) in digests.enumerated() { try store.put(digest, bytes); age(digest + "-preview-v1.jpg", days: Double(9 - index)) }
        // The oldest is looked at, which keeps it.
        XCTAssertNotNil(store.path(digests[0]))
        for name in [".proxy-old.tmp", ".proxy-new.tmp", "notes.txt"] { try Data(count: 10_000_000).write(to: store.folder.appendingPathComponent(name)) }
        age(".proxy-old.tmp", days: 2)
        store.prune(maximumBytes: bytes.count * 2)
        XCTAssertEqual(names(store.folder), [".proxy-new.tmp", digests[0] + "-preview-v1.jpg", digests[2] + "-preview-v1.jpg", "notes.txt"])
        store.prune()
        XCTAssertEqual(names(store.folder).count, 4)
    }
}

final class PicturePreviewTests: PicturesTestCase {
    func testStripsWhatElectronStrips() throws {
        let landscape = try fixture("landscape.jpg"), stripped = try PicturePreview.stripped(landscape)
        XCTAssertLessThan(stripped.count, landscape.count)
        XCTAssertEqual(PictureHash.sha256(stripped), try golden()["stripped"]?.string)
        XCTAssertEqual(try PicturePreview.stripped(stripped), stripped)
        XCTAssertThrowsError(try PicturePreview.stripped(Data("text".utf8)))
    }

    func testCompactsToAPreview() throws {
        let compact = try PicturePreview.compact(testPicture(3000, 2000, quality: 1))
        XCTAssertEqual(PicturePreview.pixelSize(compact)?.width, 1400)
        XCTAssertEqual(PicturePreview.type(of: compact), .jpeg)
        XCTAssertEqual(try PicturePreview.stripped(compact), compact)
        // A transparent one stays a PNG, and one that would not get smaller stays as it is.
        XCTAssertEqual(PicturePreview.type(of: try PicturePreview.compact(testPicture(300, 200, as: .png, alpha: true))), .png)
        let small = try PicturePreview.stripped(testPicture(300, 200, quality: 0.1))
        XCTAssertEqual(try PicturePreview.compact(small), small)
    }

    func testKnowsAPictureFromAnotherEncoder() throws {
        let one = testPicture(1200, 800, quality: 0.95), again = testPicture(1200, 800, quality: 0.5)
        XCTAssertNotEqual(one, again)
        XCTAssertTrue(PicturePreview.looksSame(one, again))
        XCTAssertFalse(PicturePreview.looksSame(one, testPicture(1200, 800, (0.24, 0.4, 0.6), quality: 0.95)))
        XCTAssertFalse(PicturePreview.looksSame(one, testPicture(800, 1200, quality: 0.95)))
    }
}

final class PictureRenditionsTests: PicturesTestCase {
    private func renditions(atOnce: Int = 4) throws -> PictureRenditions { try PictureRenditions(folder: folder.appendingPathComponent("renditions"), atOnce: atOnce) }

    private func collect(_ stream: AsyncStream<(id: String, file: Result<URL, Error>)>) async -> [String: Result<URL, Error>] {
        var files: [String: Result<URL, Error>] = [:]
        for await (id, file) in stream { files[id] = file }
        return files
    }

    func testThumbnailsStayForTheNextLaunch() async throws {
        let store = try store()
        var sources: [(id: String, source: PictureRenditions.Source)] = []
        for index in 0..<12 {
            let bytes = testPicture(1400, 900, (Double(index) / 12, 0.4, 0.6)), digest = PictureHash.sha256(bytes)
            try store.put(digest, bytes)
            sources.append(("p\(index)", try XCTUnwrap(PictureRenditions.Source(preview: digest, in: store))))
        }
        let first = await collect(try renditions().thumbnails(sources))
        XCTAssertEqual(first.count, 12)
        let made = try XCTUnwrap(first["p3"]).get()
        XCTAssertEqual(made.lastPathComponent, sources[3].source.key + "-thumb.jpg")
        XCTAssertEqual(PicturePreview.pixelSize(try Data(contentsOf: made))?.width, 240)
        let inodes = try first.mapValues { try XCTUnwrap(FileStamp($0.get())).inode }

        // Another launch, which looks its previews up again: nothing is made anew.
        let next = try renditions()
        let again = sources.compactMap { item in PictureRenditions.Source(preview: String(item.source.file.lastPathComponent.prefix(64)), in: store).map { (id: item.id, source: $0) } }
        XCTAssertTrue(again.allSatisfy { next.stored($0.source, .thumb) != nil })
        let second = await collect(next.thumbnails(again))
        XCTAssertEqual(try second.mapValues { try XCTUnwrap(FileStamp($0.get())).inode }, inodes)
    }

    /// Another key would make every thumbnail of every user anew.
    func testKeysAreElectrons() throws {
        let keys = try XCTUnwrap(golden()["keys"]), stamp = try XCTUnwrap(keys["stamp"]?.string), digest = try XCTUnwrap(keys["digest"]?.string)
        XCTAssertEqual(PictureRenditions.Source.key(preview: digest, identity: stamp.split(separator: ":").prefix(2).joined(separator: ":")), keys["preview"]?.string)
        XCTAssertEqual(PictureRenditions.Source.key(original: try XCTUnwrap(keys["path"]?.string), stamp: stamp), keys["original"]?.string)
        XCTAssertEqual(PictureRenditions.Source.key(stored: digest), keys["stored"]?.string)
        // And sources use them, with what the file system says.
        let store = try store(), file = try store.put(digest, testPicture(30, 20)), info = try XCTUnwrap(FileStamp(file))
        XCTAssertEqual(PictureRenditions.Source(original: file)?.key, PictureRenditions.Source.key(original: file.path, stamp: "\(info.inode):\(info.size):\(info.modified):\(info.changed)"))
        XCTAssertEqual(PictureRenditions.Source(stored: digest, at: file)?.key, PictureRenditions.Source.key(stored: digest))
        // Last, as looking a preview up touches its times.
        XCTAssertEqual(PictureRenditions.Source(preview: digest, in: store)?.key, PictureRenditions.Source.key(preview: digest, identity: "\(info.inode):\(info.size)"))
    }

    func testAReplacedPreviewIsFollowed() async throws {
        let store = try store(), renditions = try renditions(), digest = String(repeating: "a", count: 64)
        try store.put(digest, testPicture(300, 200, (0.1, 0.1, 0.1)))
        let source = try XCTUnwrap(PictureRenditions.Source(preview: digest, in: store)), small = try await renditions.rendition(source, .thumb)
        try store.put(digest, testPicture(1400, 900, (0.9, 0.1, 0.1)))
        // The thumbnail of the old bytes is still on disk, and no longer handed out.
        XCTAssertNil(renditions.stored(source, .thumb))
        for await (_, file) in renditions.thumbnails([("a", source)]) {
            XCTAssertNotEqual(try file.get(), small)
            XCTAssertGreaterThan(colorAt(0.9, 0.9, of: try Data(contentsOf: file.get())).0, 200)
        }
        // Also one in the other format.
        try store.put(digest, testPicture(500, 300, as: .png, alpha: true))
        let png = try await renditions.rendition(source, .preview)
        XCTAssertEqual(png.pathExtension, "png")
    }

    func testAChangedFileGetsAnotherRendition() async throws {
        let file = folder.appendingPathComponent("a.jpg"), renditions = try renditions()
        try testPicture(600, 400).write(to: file)
        let before = try XCTUnwrap(PictureRenditions.Source(original: file)), one = try await renditions.rendition(before, .thumb)
        try testPicture(600, 400, (0.9, 0.1, 0.1)).write(to: file)
        let after = try XCTUnwrap(PictureRenditions.Source(original: file)), two = try await renditions.rendition(after, .thumb)
        XCTAssertNotEqual(one, two)
        // The old source describes a file that is no more.
        do { _ = try await renditions.rendition(before, .preview); XCTFail("made from another file") } catch {}
        XCTAssertEqual(names(renditions.folder).count, 2)
    }

    func testTurnsAndMirrors() async throws {
        let file = folder.appendingPathComponent("a.jpg"), renditions = try renditions()
        try testPicture(400, 200, (0, 0, 0)).write(to: file)
        let source = try XCTUnwrap(PictureRenditions.Source(original: file))
        // Where the white quarter at the top left ends up: mirrored first, then turned clockwise.
        let corners: [(PictureRenditions.Turn, String, (Double, Double))] = [
            (.init(), "", (0.1, 0.25)), (.init(rotation: 90), "-t90", (0.75, 0.1)), (.init(rotation: 180), "-t180", (0.9, 0.75)), (.init(rotation: 270), "-t270", (0.25, 0.9)),
            (.init(mirror: true), "-t0m", (0.9, 0.25)), (.init(rotation: 90, mirror: true), "-t90m", (0.75, 0.9)),
        ]
        for (turn, suffix, (x, y)) in corners {
            let made = try await renditions.rendition(source, .preview, turn: turn), data = try Data(contentsOf: made)
            XCTAssertEqual(made.lastPathComponent, source.key + "-preview" + suffix + ".jpg")
            XCTAssertEqual(PicturePreview.pixelSize(data)?.width, turn.rotation % 180 == 0 ? 400 : 200)
            XCTAssertGreaterThan(colorAt(x, y, of: data).0, 200, suffix)
            XCTAssertLessThan(colorAt(1 - x, 1 - y, of: data).0, 60, suffix)
        }
    }

    func testKeepsTransparencyAndReportsWhatCannotBeRead() async throws {
        let clear = folder.appendingPathComponent("clear.png"), broken = folder.appendingPathComponent("broken.jpg"), renditions = try renditions()
        try testPicture(500, 300, as: .png, alpha: true).write(to: clear)
        try Data("no picture".utf8).write(to: broken)
        let files = await collect(renditions.thumbnails([("clear", try XCTUnwrap(.init(original: clear))), ("broken", try XCTUnwrap(.init(original: broken)))]))
        XCTAssertEqual(try files["clear"]?.get().pathExtension, "png")
        XCTAssertThrowsError(try XCTUnwrap(files["broken"]).get())
        XCTAssertEqual(names(renditions.folder).count, 1)
    }

    func testWhatIsAskedForTwiceIsMadeOnce() async throws {
        let file = folder.appendingPathComponent("a.jpg"), renditions = try renditions()
        try testPicture(3000, 2000).write(to: file)
        let source = try XCTUnwrap(PictureRenditions.Source(original: file))
        let files = try await withThrowingTaskGroup(of: UInt64.self) { group in
            for _ in 0..<8 { group.addTask { FileStamp(try await renditions.rendition(source, .preview))!.inode } }
            return try await group.reduce(into: Set<UInt64>()) { $0.insert($1) }
        }
        XCTAssertEqual(files.count, 1)
    }

    func testPrunesOnlyRenditions() async throws {
        let file = folder.appendingPathComponent("a.jpg"), renditions = try renditions()
        try testPicture(600, 400).write(to: file)
        _ = try await renditions.rendition(try XCTUnwrap(.init(original: file)), .thumb)
        try Data("x".utf8).write(to: renditions.folder.appendingPathComponent("notes.txt"))
        renditions.prune()
        XCTAssertEqual(names(renditions.folder).count, 2)
        renditions.prune(maximumBytes: 0)
        XCTAssertEqual(names(renditions.folder), ["notes.txt"])
    }

    func testTheMostUrgentWorkComesFirstAndNoMoreThanAllowedAtOnce() async throws {
        let queue = PictureWorkQueue(atOnce: 1), lock = NSLock(), gate = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var order: [String] = []
        @Sendable func note(_ name: String) { lock.withLock { order.append(name) } }
        let blocker = Task { try await queue.run { note("blocker"); gate.wait() } }
        await eventually("started") { lock.withLock { order } == ["blocker"] }
        let raised = queue.newID()
        let tasks = [("low", 2, nil), ("raised", 2, raised), ("high", 0, nil), ("cancelled", 0, nil)].map { name, priority, id in Task { try await queue.run(id: id, priority: priority) { note(name) } } }
        await eventually("queued") { queue.waitingCount == 4 }
        queue.raise(raised, to: 1)
        tasks[3].cancel()
        gate.signal()
        try await blocker.value
        for task in tasks.prefix(3) { try await task.value }
        XCTAssertEqual(order, ["blocker", "high", "raised", "low"])
    }
}
