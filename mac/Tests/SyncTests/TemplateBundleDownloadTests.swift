import XCTest
@testable import ImageFlowBook
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
@testable import ImageFlowTemplateCompiler

/// A book that is downloaded brings its compiled template, so that a device without a compiler shows it before it has ever synced.
final class TemplateBundleDownloadTests: EngineTestCase {
    private var place: URL { work.appendingPathComponent("iPad/Coast.imageflow", isDirectory: true) }
    private var staging: URL { work.appendingPathComponent("iPad/downloads", isDirectory: true) }
    private func bundles(_ name: String, compiler: String? = nil) -> PrecompiledTemplateBundles {
        PrecompiledTemplateBundles(cache: TemplateBundleCache(folder: work.appendingPathComponent(name + "/templates")), compiler: compiler)
    }
    private func hash(_ book: URL) throws -> String { try XCTUnwrap(TemplateSnapshot(folder: book.appendingPathComponent("template")).templateHash) }
    private func script(_ bundles: PrecompiledTemplateBundles) throws -> String? {
        try bundles.bundle(templateHash: hash(place)).flatMap { try TemplateBundle(encoded: Data(contentsOf: $0))?.files["template.js"] }.map { String(decoding: $0, as: UTF8.self) }
    }
    private func engine(_ mac: Mac, _ bundles: PrecompiledTemplateBundles) -> SyncEngine {
        let clock = clock
        var options = SyncEngine.Options(mac: mac.name)
        options.now = { clock.now }
        return SyncEngine(mac.session, mac.remote, pictures: PicturesWithTemplates(mac.pictures, templates: bundles), options: options)
    }
    /// A Mac whose book is on the remote, with its compiled template if there is a `script`.
    private func remoteBook(_ script: String? = "compiled") async throws -> Mac {
        let mac = try await first(), own = bundles("Studio", compiler: "one")
        try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let script {
            let bundle = TemplateBundle(files: ["template.js": Data(script.utf8)], urls: [:], pictureScopes: [:], warnings: [])
            _ = try own.cache.store(bundle, templateHash: hash(mac.folder), compiler: "one")
        }
        try await inSync(engine(mac, own).start())
        return mac
    }
    private func download(over store: any SyncStore, _ pictures: any SyncPictures) async throws {
        try await BookDownload(from: SyncRemote(store), locations: BookLocations(books: work.appendingPathComponent("iPad/state")), staging: staging).download(Self.bookID, to: place, previews: pictures)
    }
    /// Over a store without a key index, as a folder is, and over one with, as iCloud is.
    private func overEachStore(_ body: () async throws -> Void) async throws {
        try await body()
        for indexed: any SyncStore in [MemoryStore(.likeCloudKit), CloudKitSyncStore(FakeCloudKit())] {
            try await begin()
            store = indexed
            try await body()
        }
    }
    private func asked(_ store: WatchedStore) -> [String] { store.requests().filter { $0.contains("/bundles/") } }

    func testADownloadBringsTheBundleBeforeThereIsABook() async throws {
        try await overEachStore {
            let mac = try await remoteBook(), pad = bundles("iPad"), watched = WatchedStore(store), place = place, wasThere = Locked<Bool?>(nil)
            watched.step = { moment, request in
                if moment == .after, request.contains("/bundles/") { wasThere.change { $0 = FileManager.default.fileExists(atPath: place.path) } }
            }
            try await download(over: watched, PicturesWithTemplates(TestPictures(), templates: pad))
            XCTAssertEqual(wasThere.value, false, "whoever opens the book finds its bundle")
            XCTAssertEqual(try hash(place), try hash(mac.folder))
            XCTAssertEqual(try script(pad), "compiled")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
            // The first sync has nothing to ask for.
            let opened = try await self.mac("iPad", place)
            _ = opened.store.requests()
            let quiet = try await inSync(engine(opened, pad).sync())
            XCTAssertEqual(quiet.pulled + quiet.pushed, [])
            // Without a key index an engine offers what it has once, and the store keeps the one it has.
            XCTAssertEqual(asked(opened.store).filter { store.features.contains(.changes) || !$0.hasPrefix("put ") }, [])
            let there = try await store.get(BlobKey.templateBundle(Self.bookID, templateHash: hash(place)).key)
            XCTAssertEqual(there, try pad.encodedBundle(of: hash(place)))
        }
    }

    /// A Mac shows only what its own compiler has made, and keeps the other for the devices that have none.
    func testAMacTakesTheBundleOfTheSameCompiler() async throws {
        _ = try await remoteBook()
        let same = bundles("iPad", compiler: "one")
        try await download(over: store, PicturesWithTemplates(TestPictures(), templates: same))
        XCTAssertEqual(try script(same), "compiled")
        let other = bundles("iPad", compiler: "two")
        XCTAssertNil(try script(other))
        XCTAssertNotNil(try other.encodedBundle(of: hash(place)))
    }

    func testARemoteWithoutABundleGivesTheBookAllTheSame() async throws {
        try await overEachStore {
            let mac = try await remoteBook(nil), pad = bundles("iPad"), watched = WatchedStore(store)
            try await download(over: watched, PicturesWithTemplates(TestPictures(), templates: pad))
            XCTAssertNil(try script(pad))
            if store.features.contains(.changes) { XCTAssertEqual(asked(watched), [], "the index says that there is none") }
            let opened = try await self.mac("iPad", place)
            try await inSync(engine(opened, pad).sync())
            try await assertSame(mac, opened)
        }
    }

    func testADamagedBundleOrOneOfAnotherTemplateIsNotKept() async throws {
        let other = try TemplateBundle(files: ["template.js": Data("other".utf8)], urls: [:], pictureScopes: [:], warnings: []).encoded(templateHash: String(repeating: "a", count: 64))
        for bytes in [other, other.dropLast(), Data()] {
            try await overEachStore {
                let mac = try await remoteBook(nil), pad = bundles("iPad")
                try await store.putIfAbsent(BlobKey.templateBundle(Self.bookID, templateHash: hash(mac.folder)).key, .bytes(Data(bytes)))
                try await download(over: store, PicturesWithTemplates(TestPictures(), templates: pad))
                XCTAssertNil(try script(pad))
                XCTAssertFalse(try pad.hasBundle(of: hash(place)))
            }
            try await begin()
        }
    }

    func testABundleThatCannotBeFetchedComesWithTheFirstSync() async throws {
        try await overEachStore {
            _ = try await remoteBook()
            let pad = bundles("iPad"), watched = WatchedStore(store)
            watched.step = { _, request in if request.contains("/bundles/") { throw SyncStoreError(.offline) } }
            try await download(over: watched, PicturesWithTemplates(TestPictures(), templates: pad))
            XCTAssertEqual(asked(watched).count, 1)
            XCTAssertNil(try script(pad))
            let opened = try await self.mac("iPad", place)
            try await inSync(engine(opened, pad).sync())
            XCTAssertEqual(try script(pad), "compiled")
        }
    }

    func testPicturesAloneAskForNoBundle() async throws {
        try await overEachStore {
            _ = try await remoteBook()
            let watched = WatchedStore(store)
            try await download(over: watched, TestPictures())
            XCTAssertEqual(asked(watched), [])
        }
    }
}
