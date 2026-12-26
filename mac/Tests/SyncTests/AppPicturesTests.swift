import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowPictures
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule

/// A Photos library of one photo.
private final class OnePhoto: PhotosSource {
    let status = "authorized"
    func requestAccess() async -> String { status }
    func cloudIdentifiers(_ locals: [String]) async throws -> [String?] { locals.map { _ in "CLOUD-0001:001:x" } }
    func localIdentifiers(_ clouds: [String]) async throws -> [String?] { clouds.map { _ in "LOCAL-1/L0/001" } }
    func rows(_ locals: [String]) async throws -> [PhotosRow?] { locals.map { _ in PhotosRow(width: 30, height: 20, favorite: true) } }
    func image(local: String, file: URL, full: Bool, progress: @escaping @Sendable () -> Void) async throws { try picture(30, 20).write(to: file) }
    func track(_ locals: [String]) {}
    func subscribe(_ listener: @escaping @Sendable (PhotosSourceChange) -> Void) -> PictureWatch { PictureWatch {} }
}
private func picture(_ width: Int, _ height: Int) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(target))
    return bytes as Data
}

/// The engine with the picture code of the app.
final class AppPicturesTests: EngineTestCase {
    private func libraries(_ mac: Mac) throws -> PictureLibraries {
        let place = work.appendingPathComponent(mac.name + "/user")
        return try PictureLibraries(.init(userData: place, staging: place.appendingPathComponent("staging"), version: "test", looksUpPlaces: false), photos: OnePhoto())
    }

    func testThePicturesOfABookGoWithIt() async throws {
        let (one, other) = try await pair(), libraries = try libraries(one), original = try picture(300, 200), digest = SyncDigest.of(original)
        _ = try await one.session.replaceResources { folder in
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("photos"), withIntermediateDirectories: true)
            try original.write(to: folder.appendingPathComponent("photos/segla.jpg"))
        }
        // One photo of the library in place of a file.
        try await one.edit(#"{"photos": {"shore": {"photos": {"cloud": "CLOUD-0001:001:x", "local": "LOCAL-1/L0/001"}}}}"#)
        try await one.session.save()
        let session = one.session!, open = libraries.open(facts: nil) { await session.record(pictureFacts: $0) }
        let photos = try Data(contentsOf: one.folder.appendingPathComponent("photos.json")), state = await session.stateFolder
        await open.follow(photos: photos, at: PicturesPlace(folder: one.folder, approvals: nil, state: state))
        await eventually("both are there") { await open.reports(["segla", "shore"]).values.allSatisfy { $0.state == .available } }

        let pictures = AppPictures(open) { jpeg("the cover") }, here = await pictures.here()
        XCTAssertEqual(here.files["segla"]?.digest, digest)
        XCTAssertNotNil(here.keys["shore"])
        XCTAssertEqual(here.marks["shore"]?.digest, SyncDigest.of(Data(#"{"photos:favorite":{"kind":"heart"}}"#.utf8)))
        XCTAssertNil(here.marks["segla"])
        let sent = try await inSync(SyncEngine(session, one.remote, pictures: pictures).sync())
        XCTAssertEqual([sent.pushed.count, sent.originalsLeft], [1, 0])
        let again = try await inSync(SyncEngine(session, one.remote, pictures: pictures).sync())
        XCTAssertEqual(again.pushed, [], "nothing of it looks like a change")

        let previews = AppPreviews(try self.libraries(other).previews)
        try await inSync(SyncEngine(other.session, other.remote, pictures: previews).sync())
        let without = await previews.withoutPreview([digest, "none"])
        XCTAssertEqual(without, ["none"])
        let facts = try XCTUnwrap(JSONParser.parse(Data(contentsOf: other.folder.appendingPathComponent("assets-meta.json"))).object?.object("assets"))
        XCTAssertNotNil(facts.object("shore")?.object("extra")?["favorite"])
        let (mine, theirs) = (await pictures.preview(of: digest), await previews.preview(of: digest))
        XCTAssertNotNil(mine)
        XCTAssertEqual(theirs, mine)
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
        await open.close()
    }

    /// The pictures of an open book are read once, when it is opened. What a synced version brings of them is told, and taken.
    func testThePicturesLearnWhatAPullBrought() async throws {
        let (one, other) = try await pair(), original = try picture(300, 200), digest = SyncDigest.of(original), mine = try libraries(one), theirs = try libraries(other)
        let session = other.session!, open = theirs.open(facts: nil) { await session.record(pictureFacts: $0) }
        let photos = try Data(contentsOf: other.folder.appendingPathComponent("photos.json")), state = await session.stateFolder
        await open.follow(photos: photos, at: PicturesPlace(folder: other.folder, approvals: nil, state: state))
        var report = await open.reports(["segla"])["segla"]
        XCTAssertNil(report?.fact)

        _ = try await one.session.replaceResources { folder in
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("photos"), withIntermediateDirectories: true)
            try original.write(to: folder.appendingPathComponent("photos/segla.jpg"))
        }
        let own = one.session!, sender = mine.open(facts: nil) { await own.record(pictureFacts: $0) }, place = await own.stateFolder
        await sender.follow(photos: photos, at: PicturesPlace(folder: one.folder, approvals: nil, state: place))
        await eventually("it is read") { await sender.reports(["segla"])["segla"]?.state == .available }
        try await one.title("With a picture")
        try await inSync(SyncEngine(own, one.remote, pictures: AppPictures(sender)).sync())

        let told = Task { for await event in session.events where event == .pictureFacts { return true }; return false }
        try await inSync(SyncEngine(session, other.remote, pictures: AppPictures(open)).sync())
        let isTold = await told.value
        XCTAssertTrue(isTold)
        let file = try Data(contentsOf: other.folder.appendingPathComponent("assets-meta.json")), changed = await open.take(facts: file), again = await open.take(facts: file)
        XCTAssertEqual([changed, again], [["segla"], []])
        report = await open.reports(["segla"])["segla"]
        let fact = try XCTUnwrap(JSONParser.parse(XCTUnwrap(report?.fact)).object)
        XCTAssertEqual(fact.string("digest"), digest)
        await sender.close()
        await open.close()
    }

    /// A book without a window takes versions in, and goes on with its pictures in the same sync. They end with the session.
    func testThePicturesOfAClosedBookOutliveAPull() async throws {
        let (one, other) = try await pair(), session = other.session!, folder = other.folder
        let pictures = await AppPictures.following(session, in: try libraries(other), facts: { try? Data(contentsOf: folder.appendingPathComponent("assets-meta.json")) }) { session in
            await PicturesPlace(folder: folder, approvals: nil, state: session.stateFolder)
        }
        try await one.title("Theirs")
        try await inSync(one.engine.sync())
        try await inSync(SyncEngine(session, other.remote, pictures: pictures).sync())
        XCTAssertEqual(try other.title(), "Theirs")
        try await other.edit(#"{"photos": {"shore": {"photos": {"cloud": "CLOUD-0001:001:x", "local": "LOCAL-1/L0/001"}}}}"#)
        await eventually("a picture that came after it is read", within: 20) { await pictures.here().keys["shore"] != nil }
        let result = await session.close()
        XCTAssertEqual(result, .closed)
    }

    /// The copy of a linked text that another Mac has read later is taken only where this Mac has looked for the original and cannot read it. What it reads itself after that would count
    /// as the latest.
    func testACopyIsTakenOnlyWhereTheOriginalWasLookedFor() async throws {
        let one = try await first(), original = try XCTUnwrap(work.realPath).appendingPathComponent("far.md"), key = "markdown:far"
        try Data("Mine.\n".utf8).write(to: original)
        try await one.edit(#"{"project": {"texts.far": {"path": "\#(original.path)", "linked": true}}}"#)
        func read(_ mac: Mac, _ text: String) async {
            try? await Task.sleep(for: .milliseconds(5))
            await mac.session.record(mirror: [MirrorReading(key: key, path: original.path, contents: Data(text.utf8))], linked: [key])
        }
        await read(one, "Mine.\n")
        try await inSync(one.engine.start())
        let other = try await second("Laptop", of: one), session = other.session!
        await read(one, "Theirs.\n")
        try await inSync(one.engine.sync())
        func copy(_ mac: Mac) -> String? { BookMirror.copy(of: key, in: mac.folder).map { String(decoding: $0.contents, as: UTF8.self) } }
        XCTAssertEqual(copy(other), "Mine.\n")

        let open = try libraries(other).open(facts: nil, mirror: { readings, linked in
            await session.record(mirror: readings.map { MirrorReading(key: $0.key, path: $0.path, contents: $0.contents) }, linked: linked)
        }) { await session.record(pictureFacts: $0) }
        let engine = SyncEngine(session, other.remote, pictures: AppPictures(open))
        // The book has just been opened.
        try await inSync(engine.sync())
        XCTAssertEqual(copy(other), "Mine.\n", "nobody has looked for the original yet")
        let photos = try Data(contentsOf: other.folder.appendingPathComponent("photos.json")), project = try Data(contentsOf: other.folder.appendingPathComponent("project.json"))
        let allowed = try JSONSerialization.data(withJSONObject: [key: ["path": original.path]]), state = await session.stateFolder
        await open.follow(photos: photos, project: project, at: PicturesPlace(folder: other.folder, approvals: allowed, state: state))
        let quiet = try await inSync(engine.sync())
        XCTAssertEqual(copy(other), "Mine.\n", "it is here")
        XCTAssertEqual(quiet.pushed, [])

        try FileManager.default.removeItem(at: original)
        await eventually("it is gone") { await open.linked()[key]?.state == .missing }
        try await inSync(engine.sync())
        XCTAssertEqual(copy(other), "Theirs.\n")
        await open.close()
    }

    func testTheSchedulerIsFreeOfTheMac() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/SyncSchedule").standardizedFileURL
        let allowed = ["Foundation", "ImageFlowBook", "ImageFlowBookCore", "ImageFlowPictures", "ImageFlowSync"].map { "import " + $0 }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 3)
        for file in files {
            let imports = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init).filter { $0.hasPrefix("import ") || $0.hasPrefix("@") }
            XCTAssertTrue(imports.allSatisfy(allowed.contains), "\(file.lastPathComponent): \(imports)")
        }
    }
}
