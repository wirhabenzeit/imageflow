import XCTest
@testable import ImageFlowCanvas
@testable import ImageFlowPictures

/// The full-size pictures of an export: made by their library once, and again only when the picture has changed.
final class PrintOriginalsTests: PicturesTestCase {
    private var user: URL { folder.appendingPathComponent("user") }
    private func open(_ library: FakePhotosLibrary) throws -> (libraries: PictureLibraries, book: OpenBookPictures) {
        let libraries = try PictureLibraries(.init(userData: user, staging: folder.appendingPathComponent("staging"), version: "test", looksUpPlaces: false), photos: PhotosLibrarySource(library))
        return (libraries, libraries.open(facts: nil) { _ in })
    }
    private func asset(_ n: Int, _ change: (inout FakePhotosLibrary.Asset) -> Void = { _ in }) -> FakePhotosLibrary.Asset {
        var asset = FakePhotosLibrary.Asset(local: "LOCAL-\(n)/L0/001", cloud: "CLOUD-000\(n):001:x", width: 1600, height: 1200, color: "#336699")
        change(&asset)
        return asset
    }
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [[Int]] = []
        func add(_ done: Int, _ total: Int) { lock.withLock { all.append([done, total]) } }
        func take() -> [[Int]] { lock.withLock { defer { all = [] }; return all } }
    }
    private let told = Told()
    /// Prints, as an export does: the folder is gone afterwards.
    private func print(_ book: OpenBookPictures, _ ids: Set<String>) async throws -> [String: PrintOriginal] {
        let staging = folder.appendingPathComponent("print-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let made = await book.printOriginals(of: ids, into: staging) { [told] in told.add($0, $1) }
        try FileManager.default.removeItem(at: staging)
        return made
    }

    func testARenderOfLightroomIsReusedUntilThePhotoChanges() async throws {
        let (libraries, book) = try open(FakePhotosLibrary(assets: [])), plugin = FakeLightroomPlugin(file: user.appendingPathComponent("lightroom-bridge.json"))
        await plugin.update { for n in 1...2 { $0.photos[FakeLightroomPlugin.uuid(n)] = .init(width: 900, height: 600) } }
        try await libraries.start()
        try await plugin.connect()
        await book.follow(photos: try JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: (1...2).map { ("l\($0)", ["lightroom": ["catalog": FakeLightroomPlugin.catalog, "uuid": FakeLightroomPlugin.uuid($0)]]) })))
        await eventually("the previews") { await book.reports().values.allSatisfy { $0.state == .available } }
        func renders() async -> Int { await plugin.types().filter { $0 == "render" }.count }
        let before = await renders(), first = try await print(book, ["l1", "l2"]), once = await renders()
        XCTAssertEqual(first.mapValues(\.width), ["l1": 900, "l2": 900])
        XCTAssertGreaterThan(once, before)
        XCTAssertEqual(told.take().last, [2, 2])

        let second = try await print(book, ["l1", "l2"]), still = await renders()
        XCTAssertEqual(still, once)
        XCTAssertEqual(told.take(), [], "nothing was waited for")
        // The same address: the renditions made of it for print serve again.
        XCTAssertEqual(second["l1"]?.source.key, first["l1"]?.source.key)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(second["l1"]).source.file.path))

        // A rating is another revision of the same pixels, a change in Develop is another picture.
        await plugin.update { $0.photos[FakeLightroomPlugin.uuid(1)]?.edits = 2 }
        _ = try await print(book, ["l1", "l2"])
        let rated = await renders()
        XCTAssertEqual(rated, once)
        await plugin.update { $0.photos[FakeLightroomPlugin.uuid(2)]?.edits = 2; $0.photos[FakeLightroomPlugin.uuid(2)]?.develop = 1 }
        let edited = try await print(book, ["l1", "l2"]), last = await renders()
        XCTAssertEqual(last, once + 1)
        XCTAssertEqual(edited["l1"]?.source.key, first["l1"]?.source.key)
        XCTAssertNotEqual(edited["l2"]?.source.key, first["l2"]?.source.key)
        await book.close()
        await plugin.quit()
        libraries.stop()
    }

    func testAPhotoThatChangesWhileItIsMadeIsAskedForAgain() async throws {
        let library = FakePhotosLibrary(imageDelayMs: 400, assets: [asset(1)]), (_, book) = try open(library)
        await book.follow(photos: Data(#"{"p1":{"photos":{"cloud":"CLOUD-0001:001:x"}}}"#.utf8))
        await eventually("the preview") { await book.reports().values.allSatisfy { $0.state == .available } }
        let before = library.imageRequests.count
        async let printed = print(book, ["p1"])
        await eventually("asked") { library.imageRequests.count > before }
        library.replaceAssets([asset(1) { $0.adjusted = 1_790_000_000_000; $0.width = 1000; $0.height = 800 }])
        let made = try await printed
        XCTAssertEqual(made["p1"]?.width, 1000)
        await book.close()
    }

    func testTheStoreKeepsWhatWasUsedLast() throws {
        let place = folder.appendingPathComponent("originals"), picture = testPicture(600, 400), older = try PictureOriginalStore(folder: place)
        func keep(_ n: Int, _ revision: String, in store: PictureOriginalStore) throws -> URL {
            let file = folder.appendingPathComponent(UUID().uuidString)
            try picture.write(to: file)
            return try XCTUnwrap(store.keep(file, of: .photos(cloud: "CLOUD-000\(n)"), .init(revision: revision))).file
        }
        func isThere(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
        let files = try (1...4).map { try keep($0, "1", in: older) }
        for (index, file) in files.enumerated() {
            var times = [timeval](repeating: timeval(tv_sec: 1_700_000_000 + index * 1000, tv_usec: 0), count: 2)
            XCTAssertEqual(utimes(file.path, &times), 0)
        }
        // Another start of the app, which has printed the first one again and a newer version of the last.
        let store = try PictureOriginalStore(folder: place)
        XCTAssertNotNil(store.original(of: .photos(cloud: "CLOUD-0001"), .init(revision: "1")))
        XCTAssertNil(store.original(of: .photos(cloud: "CLOUD-0001"), .init(revision: "2")))
        let newer = try keep(4, "2", in: store)
        try Data("other".utf8).write(to: place.appendingPathComponent("notes.txt"))
        store.prune()
        XCTAssertEqual(files.map(isThere) + [isThere(newer)], [true, true, true, false, true], "an older version of a photo goes")
        store.prune(maximumBytes: picture.count)
        XCTAssertEqual(files.map(isThere) + [isThere(newer)], [true, false, true, false, true], "then the one not used for longest, but none that this run uses")
        XCTAssertTrue(isThere(place.appendingPathComponent("notes.txt")))
        // Half a picture is none.
        let half = folder.appendingPathComponent("half.jpg")
        try picture.prefix(picture.count / 2).write(to: half)
        XCTAssertNil(store.keep(half, of: .photos(cloud: "CLOUD-0009"), .init(revision: "1")))
    }
}
