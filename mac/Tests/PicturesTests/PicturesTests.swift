import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ImageFlowPictures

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
}

final class PicturePreviewStoreTests: PicturesTestCase {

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
