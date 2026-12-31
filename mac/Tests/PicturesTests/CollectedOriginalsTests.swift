import XCTest
import ImageFlowLocations
@testable import ImageFlowPhotosFake
@testable import ImageFlowPhotosLibrary
@testable import ImageFlowPictures

/// What “Include all files” of Duplicate takes into the copy.
final class CollectedOriginalsTests: PicturesTestCase {
    func testAllThatIsElsewhereOrNothing() async throws {
        let root = folder.realPath!, book = root.appendingPathComponent("Book.imageflow"), outside = root.appendingPathComponent("outside"), staging = root.appendingPathComponent("staging")
        for own in [book.appendingPathComponent("photos"), outside, staging] { try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true) }
        func away(_ name: String) -> String { outside.appendingPathComponent(name).path }
        let original = testPicture(300, 200)
        for file in [book.appendingPathComponent("photos/own.jpg").path, away("linked.jpg")] { try original.write(to: URL(fileURLWithPath: file)) }
        try Data("Day one".utf8).write(to: URL(fileURLWithPath: away("day.md")))
        try Data("a,b".utf8).write(to: URL(fileURLWithPath: away("track.csv")))
        let photos = Data(#"{"own":{"path":"photos/own.jpg"},"out":{"path":"\#(away("linked.jpg"))","linked":true},"p1":{"photos":{"cloud":"CLOUD-0001:001:x","local":"LOCAL-1/L0/001"}}}"#.utf8)
        let project = Data(#"{"texts":{"day":{"path":"\#(away("day.md"))","linked":true}},"files":{"track":{"path":"\#(away("track.csv"))","linked":true}}}"#.utf8)
        let grants = ["photo:out": away("linked.jpg"), "markdown:day": away("day.md"), "file:track": away("track.csv")].mapValues { PictureJSON.object(["path": .string($0), "accept": .array([.string(".csv")])]) }
        let place = PicturesPlace(folder: book, locations: try SourceLocations(nil, approvals: try PictureJSON.object(grants).data()), state: nil)
        let library = FakePhotosLibrary(status: "authorized", assets: [.init(local: "LOCAL-1/L0/001", cloud: "CLOUD-0001:001:x", width: 1600, height: 1200, color: "#336699")])
        let libraries = try PictureLibraries(.init(userData: root.appendingPathComponent("user"), staging: staging, version: "test", looksUpPlaces: false), photos: PhotosLibrarySource(library))
        let pictures = libraries.open(facts: nil, record: { _ in })
        await pictures.follow(photos: photos, project: project, at: place)
        await eventually("all are there") { await pictures.reports().values.allSatisfy { $0.state == .available } }
        await eventually("the text and the file are read") { await pictures.linked().values.filter { $0.state == .available }.count == 2 }

        let found = try await pictures.collect(into: staging, mirrored: { _ in nil }, progress: { _, _ in })
        XCTAssertEqual(found.map(\.id).sorted(), ["day", "out", "p1", "track"], "what is in the book is copied with it")
        let all = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        XCTAssertEqual(try all["out"]?.file.map { try Data(contentsOf: $0) }, original)
        XCTAssertEqual(all["day"]?.contents, Data("Day one".utf8))
        XCTAssertEqual(try all["track"]?.file.map { try Data(contentsOf: $0) }, Data("a,b".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(all["p1"]?.file).path))
        for (id, start, end) in [("out", "photos/out-", "/linked.jpg"), ("day", "texts/day-", "/day.md"), ("track", "files/track-", "/track.csv")] {
            let path = try XCTUnwrap(all[id]?.path)
            XCTAssertTrue(path.hasPrefix(start) && path.hasSuffix(end), path)
        }

        // The book's own copy of a text stands in for it; there is none of a photo.
        try FileManager.default.removeItem(atPath: away("day.md"))
        await eventually("the text is gone") { await pictures.linked()["markdown:day"]?.state != .available }
        let mirrored = try await pictures.collect(into: staging, mirrored: { $0 == "markdown:day" ? Data("Mirrored".utf8) : nil }, progress: { _, _ in })
        XCTAssertEqual(mirrored.first { $0.id == "day" }?.contents, Data("Mirrored".utf8))
        try FileManager.default.removeItem(atPath: away("linked.jpg"))
        await eventually("the photo is gone") { await pictures.reports()["out"]?.state == .missing }
        do {
            _ = try await pictures.collect(into: staging, mirrored: { _ in nil }, progress: { _, _ in })
            XCTFail("half of the files")
        } catch { XCTAssertEqual((error as? UncollectedOriginals)?.names.sorted(), ["day.md", "linked.jpg"]) }

        // Copy into Book knows the same before it asks, and what it can copy without them.
        func unreachable(_ keys: Set<String>? = nil, mirrored: Bool = false) async -> [UnreachableOriginal] {
            await pictures.unreachable(of: keys, project: project, photos: photos, place: place, mirrored: { mirrored && $0 == "markdown:day" ? Data("Mirrored".utf8) : nil })
        }
        let gone = await unreachable(), mirroredToo = await unreachable(mirrored: true), others = await unreachable(["file:track", "photo:p1"])
        XCTAssertEqual(gone.map(\.key), ["markdown:day", "photo:out"])
        XCTAssertEqual(gone.map(\.place), [.folder(outside.path), .folder(outside.path)])
        XCTAssertEqual(mirroredToo.map(\.key), ["photo:out"], "the book has its own copy of the text")
        XCTAssertEqual(others, [])
        let copied = await pictures.copies(of: nil, project: project, photos: photos, place: place, mirrored: { _ in nil }, into: staging, progress: { _, _ in })
        XCTAssertEqual(copied.missing, gone, "and the copying says the same")
        await pictures.close()
    }
}
