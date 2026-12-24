import XCTest
@testable import ImageFlowCanvas
@testable import ImageFlowPictures

/// The module as the app uses it: one set of libraries, with a stand-in for the plugin and for Photos, and books opened from it.
final class PictureLibrariesTests: PicturesTestCase {
    private final class Book: @unchecked Sendable {
        private let lock = NSLock()
        private var assets: [String: Data] = [:]
        private(set) var writes = 0
        @Sendable func record(_ facts: [String: Data?]) async { lock.withLock { for (id, fact) in facts { assets[id] = fact }; writes += 1 } }
        var ids: Set<String> { lock.withLock { Set(assets.keys) } }
        /// As the session writes it.
        var file: Data {
            let entries = lock.withLock { assets }.mapValues { try! PictureJSON(parsing: $0) }
            return try! PictureJSON.object(["version": .number(1), "assets": .object(entries)]).data()
        }
    }
    private var user: URL { folder.appendingPathComponent("user") }
    private var bridge: URL { user.appendingPathComponent("lightroom-bridge.json") }

    private func libraries(_ library: FakePhotosLibrary = FakePhotosLibrary(status: "authorized", assets: [])) throws -> PictureLibraries {
        try PictureLibraries(.init(userData: user, staging: folder.appendingPathComponent("staging"), version: "test", looksUpPlaces: false), photos: PhotosLibrarySource(library))
    }
    private func photos(lightroom: ClosedRange<Int> = 1...3, uuid: (Int) -> String = FakeLightroomPlugin.uuid) -> Data {
        var entries = Dictionary(uniqueKeysWithValues: lightroom.map { ("l\($0)", ["lightroom": ["catalog": FakeLightroomPlugin.catalog, "uuid": uuid($0)]] as [String: Any]) })
        entries["p1"] = ["photos": ["cloud": "CLOUD-0001:001:x", "local": "LOCAL-1/L0/001"]]
        entries["file"] = ["path": "photos/a.jpg"]
        return try! JSONSerialization.data(withJSONObject: entries, options: .sortedKeys)
    }
    private var library: FakePhotosLibrary { FakePhotosLibrary(status: "authorized", assets: [.init(local: "LOCAL-1/L0/001", cloud: "CLOUD-0001:001:x", width: 1600, height: 1200, color: "#336699")]) }
    private func plugin() async -> FakeLightroomPlugin {
        let plugin = FakeLightroomPlugin(file: bridge)
        await plugin.update { for n in 1...4 { $0.photos[FakeLightroomPlugin.uuid(n)] = .init(color: (Double(n) / 5, 0.4, 0.3)) } }
        return plugin
    }
    private func fetched(_ plugin: FakeLightroomPlugin) async -> Int { await plugin.types().filter { $0 == "thumbnails" || $0 == "render" }.count }

    func testTheSecondOpeningFetchesNothing() async throws {
        let book = Book()
        do {
            let libraries = try libraries(library), plugin = await plugin()
            try await libraries.start()
            try await plugin.connect()
            let pictures = libraries.open(facts: nil, record: book.record)
            let changed = await pictures.follow(photos: photos())
            XCTAssertEqual(changed, ["l1", "l2", "l3", "p1"])
            await eventually("all previews") { await pictures.reports().values.allSatisfy { $0.state == .available } }
            // The same photos again, whatever else is in the file.
            let again = await pictures.follow(photos: photos() + Data("\n".utf8))
            XCTAssertEqual(again, [])
            await pictures.close()
            XCTAssertEqual(book.ids, ["l1", "l2", "l3", "p1"])
            await plugin.quit()
            libraries.stop()
            XCTAssertFalse(FileManager.default.fileExists(atPath: bridge.path))
        }
        let own = library, libraries = try libraries(own), plugin = await plugin(), writes = book.writes
        try await libraries.start()
        let pictures = libraries.open(facts: book.file, record: book.record)
        // Before Lightroom is there: known by the facts, and out of reach.
        await pictures.follow(photos: photos())
        let before = await pictures.reports(["l1", "gone"])
        XCTAssertEqual(before.mapValues(\.state), ["l1": .offline])
        XCTAssertNotNil(before["l1"]?.fact)
        try await plugin.connect()
        await eventually("Lightroom's pictures are back") { await pictures.reports().values.allSatisfy { $0.state == .available } }
        await pictures.close()
        let count = await fetched(plugin)
        XCTAssertEqual(count, 0)
        XCTAssertEqual(book.writes, writes)
        await plugin.quit()
        libraries.stop()
    }

    /// What a sync of the book is told: of files what is in them, of a library's photos what they show and how they are marked.
    func testWhatASyncIsTold() async throws {
        let book = Book(), libraries = try libraries(library), plugin = await plugin()
        await plugin.update { $0.photos[FakeLightroomPlugin.uuid(1)]?.rating = 4 }
        try await libraries.start()
        try await plugin.connect()
        let pictures = libraries.open(facts: nil, record: book.record), place = folder.appendingPathComponent("Book.imageflow"), bytes = testPicture(300, 200)
        try FileManager.default.createDirectory(at: place.appendingPathComponent("photos"), withIntermediateDirectories: true)
        try bytes.write(to: place.appendingPathComponent("photos/a.jpg"))
        await pictures.follow(photos: photos(), at: PicturesPlace(folder: place, approvals: nil, state: folder))
        await eventually("all previews") { await pictures.reports().values.allSatisfy { $0.state == .available } }
        var told = await pictures.forSync()
        XCTAssertEqual(book.ids, ["l1", "l2", "l3", "p1", "file"], "the book has it all when the sync reads it")
        XCTAssertEqual(told.files.mapValues(\.digest), ["file": PictureHash.sha256(bytes)])
        XCTAssertEqual(Set(told.keys.keys), ["l1", "l2", "l3", "p1"])
        XCTAssertEqual(Set(told.marks.keys), ["l1", "l2", "l3", "p1"])
        // As `declaredProperties` has it.
        XCTAssertEqual(told.marks["l1"]?.digest, PictureHash.sha256(#"{"lightroom:rating":{"kind":"stars","value":4}}"#))
        XCTAssertEqual(told.marks["l1"].map { String(decoding: $0.values, as: UTF8.self) }, #"{"rating":4}"#)
        XCTAssertEqual(told.marks["l2"]?.digest, PictureHash.sha256(""))
        XCTAssertTrue(libraries.previews.has(PictureHash.sha256(bytes)))

        // A file that is another one now is not known before it has been read, and no library that is gone says anything.
        try testPicture(30, 20).write(to: place.appendingPathComponent("photos/a.jpg"))
        told = await pictures.forSync()
        XCTAssertNotEqual(told.files["file"]?.digest, PictureHash.sha256(bytes))
        await plugin.quit()
        await eventually("Lightroom is gone") { await pictures.reports()["l1"]?.state == .offline }
        told = await pictures.forSync()
        XCTAssertEqual(Set(told.keys.keys), ["p1"])
        XCTAssertEqual(Set(told.marks.keys), ["p1"])
        await pictures.close()
        libraries.stop()
    }
    func testTheMarksAreNamedAsElectronDoes() throws {
        let extra: [String: PictureJSON] = ["rating": .number(9), "flag": .string("pick"), "color": .string("red"), "colorLabel": .string(" To print "), "other": .bool(true)]
        let marks = try PicturesForSync.Marks(extra, .lightroom)
        XCTAssertEqual(marks.digest, PictureHash.sha256(#"{"lightroom:color":{"kind":"color","label":"To print","value":"red"},"lightroom:flag":{"kind":"flag","value":"pick"}}"#))
        XCTAssertEqual(String(decoding: marks.values, as: UTF8.self), #"{"color":"red","colorLabel":"To print","flag":"pick"}"#)
        XCTAssertEqual(try PicturesForSync.Marks(["favorite": .bool(true)], .photos).digest, PictureHash.sha256(#"{"photos:favorite":{"kind":"heart"}}"#))
    }

    /// What an import puts into the book.
    func testTheChosenPhotosAreNamed() async throws {
        var one = FakePhotosLibrary.Asset(local: "L1", cloud: "C1")
        one.filename = "one.HEIC"
        let libraries = try libraries(FakePhotosLibrary(status: "authorized", assets: [one, .init(local: "L2", cloud: "C2")])), plugin = await plugin()
        let picked = try await libraries.named(picked: ["L2", "a video", "L1"])
        XCTAssertEqual(picked, [PickedPhoto(cloud: "C2", local: "L2", name: nil), PickedPhoto(cloud: "C1", local: "L1", name: "one.HEIC")])
        do { _ = try await self.libraries(FakePhotosLibrary(status: "denied", assets: [one])).named(picked: ["L1"]); XCTFail("without access") } catch { XCTAssertTrue(error is PhotosSourceFailure) }
        do { _ = try await libraries.selectedInLightroom(); XCTFail("without Lightroom") } catch { XCTAssertTrue(error is LightroomError) }
        try await libraries.start()
        try await plugin.connect()
        await plugin.update { $0.selection = [FakeLightroomPlugin.uuid(2)] }
        let selected = try await libraries.selectedInLightroom()
        XCTAssertEqual(selected, LightroomSent(catalog: FakeLightroomPlugin.catalog, photos: [.init(uuid: FakeLightroomPlugin.uuid(2), name: "a.ARW")]))
        await plugin.quit()
        libraries.stop()
    }

    /// Until its library has answered, a picture is what the book knows of it.
    func testWhatIsKnownBeforeALibraryAnswers() async throws {
        let libraries = try libraries(), digest = String(repeating: "a", count: 64)
        let fact = PictureFact(digest: digest, facts: PictureFacts(width: 3, height: 2), revisions: .init(revision: "1"), verified: PictureFact.now())
        XCTAssertEqual(PictureReport(recorded: fact, isStored: false).state, .pending)
        XCTAssertEqual(PictureReport(recorded: fact, isStored: true).state, .available)
        let file = try PictureJSON.object(["version": .number(1), "assets": .object(["l1": fact.json])]).data()
        XCTAssertEqual(PictureFactJournal.read(file), ["l1": fact])
        XCTAssertEqual(PictureFactJournal.read(Data("{\"version\":2,\"assets\":{}}".utf8)), [:])
        XCTAssertEqual(PictureFactJournal.read(Data("{".utf8)), [:])
        let pictures = libraries.open(facts: file) { _ in }
        let none = await pictures.reports()
        XCTAssertEqual(none, [:])
        await pictures.close()
    }

    /// An ID that names another picture now does not keep the preview of the one before.
    func testAnotherPictureUnderTheSameID() async throws {
        let libraries = try libraries(library), plugin = await plugin(), book = Book()
        try await libraries.start()
        try await plugin.connect()
        let pictures = libraries.open(facts: nil, record: book.record)
        await pictures.follow(photos: photos(lightroom: 1...1))
        await eventually("the first") { await pictures.reports().values.allSatisfy { $0.state == .available } }
        let first = await pictures.reports()["l1"]?.fact
        // The same develop settings: only the locator tells.
        let changed = await pictures.follow(photos: photos(lightroom: 1...1) { _ in FakeLightroomPlugin.uuid(4) })
        XCTAssertEqual(changed, ["l1"])
        await eventually("the other") { await pictures.reports()["l1"]?.state == .available }
        let digests = await [first, pictures.reports()["l1"]?.fact].map { try? $0.map { try PictureJSON(parsing: $0) }?["digest"]?.string }
        XCTAssertNotEqual(digests[0], digests[1])
        await pictures.close()
        await plugin.quit()
        libraries.stop()
    }

    func testPreviewsOfOpenBooksAreNeverEvicted() async throws {
        let libraries = try libraries()
        let digests = (0..<4).map { String(repeating: String($0), count: 64) }
        for digest in digests { try libraries.store.put(digest, testPicture(40, 30, (0.2, 0.3, 0.4))) }
        let facts = PictureFact(digest: digests[0], facts: PictureFacts(width: 4, height: 3), revisions: nil, verified: PictureFact.now())
        let file = try PictureJSON.object(["version": .number(1), "assets": .object(["l1": facts.json])]).data()
        var book: OpenBookPictures? = libraries.open(facts: file) { _ in }
        // The oldest, and more than the limit by itself.
        utimes(libraries.store.path(digests[0])!.path, [timeval(tv_sec: 1, tv_usec: 0), timeval(tv_sec: 1, tv_usec: 0)])
        let size = FileStamp(libraries.store.path(digests[1])!)!.size
        libraries.prune(maximumBytes: Int(size) * 2)
        XCTAssertNotNil(libraries.store.path(digests[0]))
        XCTAssertEqual(names(libraries.store.folder).count, 3)
        await book?.close()
        book = nil
        libraries.prune(maximumBytes: 0)
        XCTAssertEqual(names(libraries.store.folder), [])
    }

    /// What the strip shows: a picture and its small one, also of a file that is gone.
    func testDetailsOfFiles() async throws {
        let folder = folder.appendingPathComponent("Book.imageflow"), file = folder.appendingPathComponent("photos/a.jpg"), book = Book()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try testPicture(900, 600).write(to: file)
        let photos = Data(#"{"a":{"path":"photos/a.jpg"},"b":{"path":"photos/b.jpg"}}"#.utf8), place = PicturesPlace(folder: folder, approvals: nil, state: nil)
        let libraries = try libraries(), pictures = libraries.open(facts: nil, record: book.record)
        await pictures.follow(photos: photos, project: Data("{}".utf8), at: place)
        await eventually("the thumbnail is made") { await pictures.details()["a"]?.thumbnail != nil }
        let ready = await pictures.details()
        XCTAssertEqual(ready["a"]?.state, .available)
        XCTAssertEqual([ready["a"]?.width, ready["a"]?.height], [900, 600])
        XCTAssertEqual(ready["a"]?.original?.lastPathComponent, "a.jpg")
        // A file without the camera's time is dated by when it was changed.
        XCTAssertEqual(ready["a"]?.isEstimated, true)
        XCTAssertNotNil(ready["a"]?.captured)
        XCTAssertEqual([ready["b"]?.state, ready["b"]?.isDrawn == true ? .available : nil], [.missing, nil])
        XCTAssertNotNil(ready["b"]?.problem)

        let away = folder.appendingPathComponent("away.jpg")
        try FileManager.default.moveItem(at: file, to: away)
        await eventually("it is missing") { await pictures.details()["a"]?.state == .missing }
        let missing = await pictures.details()["a"]
        XCTAssertEqual(missing?.isDrawn, true)
        XCTAssertEqual(missing?.thumbnail, ready["a"]?.thumbnail)
        XCTAssertNotEqual(missing?.original, ready["a"]?.original)
        try FileManager.default.moveItem(at: away, to: file)
        await eventually("it is back") { await pictures.details()["a"]?.state == .available }
        await pictures.close()

        // At the next opening it is there at once.
        let made = FileStamp(ready["a"]!.thumbnail!)?.inode, second = libraries.open(facts: book.file, record: book.record)
        await second.follow(photos: photos, project: Data("{}".utf8), at: place)
        let again = await second.details()["a"]
        XCTAssertEqual(again?.thumbnail, ready["a"]?.thumbnail)
        XCTAssertEqual(FileStamp(ready["a"]!.thumbnail!)?.inode, made)
        await second.close()
    }

    func testFactsAreHandedOnTogether() async throws {
        let book = Book(), journal = PictureFactJournal([:], pause: .seconds(60), record: book.record)
        for n in 0..<50 { journal.record(PictureFact(digest: String(repeating: "b", count: 64), facts: PictureFacts(width: 3, height: 2), revisions: nil, verified: "\(n)"), for: "l\(n % 10)") }
        await journal.flush()
        XCTAssertEqual(book.writes, 1)
        XCTAssertEqual(book.ids.count, 10)
        await journal.flush()
        XCTAssertEqual(book.writes, 1)
    }

    func testAJobForThePlugin() async throws {
        let libraries = try libraries(), plugin = await plugin()
        try await libraries.start()
        do { _ = try await libraries.askPlugin("selection", Data("{}".utf8), timeout: 5); XCTFail("no plugin") } catch { XCTAssertEqual(error as? LightroomError, .notConnected) }
        await plugin.update { $0.selection = [FakeLightroomPlugin.uuid(2)] }
        try await plugin.connect()
        XCTAssertEqual(libraries.plugin?.catalog, FakeLightroomPlugin.catalog)
        let answer = try await PictureJSON(parsing: libraries.askPlugin("selection", Data("{}".utf8), timeout: 5))
        XCTAssertEqual(answer["photos"]?.array?.count, 1)
        await plugin.quit()
        libraries.stop()
    }
}

/// Opening Lightroom Classic and installing the plugin, with a program that is only noted and folders of the test's own.
final class LightroomAppTests: PicturesTestCase {
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var runs: [[String]] = []
        var all: [[String]] { lock.withLock { runs } }
        func add(_ run: [String]) { lock.withLock { runs.append(run) } }
    }
    private let bundled = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../resources/ImageFlow.lrplugin").standardizedFileURL
    private var modules: URL { folder.appendingPathComponent("Adobe/Lightroom/Modules") }
    private var target: URL { modules.appendingPathComponent("ImageFlow.lrplugin") }
    private func app(_ runs: Runs = Runs(), succeeds: Bool = true, bundled: URL? = nil) -> LightroomApp {
        LightroomApp(bundled: bundled ?? self.bundled, modules: modules) { runs.add([$0] + $1); return succeeds }
    }
    private func write(_ version: String) throws {
        let parts = version.split(separator: ".")
        try "return { LrSdkVersion = 13.0, VERSION = { major = \(parts[0]), minor = \(parts[1]), revision = \(parts[2]), display = 'x' } }".write(to: target.appendingPathComponent("Info.lua"), atomically: true, encoding: .utf8)
    }

    func testLaunch() async throws {
        let runs = Runs()
        try await app(runs).launch()
        XCTAssertEqual(runs.all, [["/usr/bin/open", "-a", "Adobe Lightroom Classic"]])
        do { try await app(succeeds: false).launch(); XCTFail("launched") } catch { XCTAssertTrue(error.localizedDescription.hasPrefix("Lightroom Classic was not found")) }
    }

    func testInstallAndUpdate() async throws {
        let version = try XCTUnwrap(LightroomApp.version(of: bundled))
        XCTAssertEqual(app().pluginStatus(), .init(state: .missing, installed: nil, available: version))
        let installed = try await app(succeeds: false).installPlugin()
        XCTAssertTrue(installed.hasPrefix("Installed the ImageFlow plugin \(version). It loads the next time"), installed)
        XCTAssertEqual(app().pluginStatus(), .init(state: .current, installed: version, available: version))
        XCTAssertFalse(app().pluginStatus().canInstall)
        // An older one, with a file the new version has no more.
        try write("0.9.3")
        try Data().write(to: target.appendingPathComponent("Obsolete.lua"))
        XCTAssertEqual(app().pluginStatus().state, .outdated)
        let updated = try await app().installPlugin()
        XCTAssertEqual(updated, "Updated the ImageFlow plugin to \(version). Quit and reopen Lightroom Classic to load it.")
        XCTAssertEqual(names(target), names(bundled))
        XCTAssertEqual(names(modules), ["ImageFlow.lrplugin"])
        try write("1.10.0")
        XCTAssertEqual(app().pluginStatus().state, .newer)
    }

    func testWhatIsNotReplaced() async throws {
        func refusal(_ app: LightroomApp) async -> String { do { return try await app.installPlugin() } catch { return error.localizedDescription } }
        let files = FileManager.default, working = folder.appendingPathComponent("working")
        try files.createDirectory(at: modules, withIntermediateDirectories: true)
        try files.copyItem(at: bundled, to: working)
        try files.createSymbolicLink(at: target, withDestinationURL: working)
        XCTAssertEqual(app().pluginStatus().state, .linked)
        var text = await refusal(app())
        XCTAssertTrue(text.contains("is a link"), text)
        try files.removeItem(at: target)
        try Data("x".utf8).write(to: target)
        text = await refusal(app())
        XCTAssertTrue(text.contains("holds a file"), text)
        text = await refusal(app(bundled: folder.appendingPathComponent("nothing")))
        XCTAssertTrue(text.contains("no Lightroom plugin"), text)
        XCTAssertEqual(names(working), names(bundled))
    }
}
