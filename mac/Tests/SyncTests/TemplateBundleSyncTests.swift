import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
@testable import ImageFlowTemplateCompiler

/// As the app has to say it: neither module knows the other.
extension PrecompiledTemplateBundles: SyncTemplateBundles {}

/// The compiled template of a book goes with it, from a Mac that compiles to a device that cannot.
final class TemplateBundleSyncTests: EngineTestCase {
    /// One device's compiled templates, and an engine that syncs them.
    private struct Device {
        let mac: Mac, bundles: PrecompiledTemplateBundles, engine: SyncEngine
        /// Of the template as the book has it now.
        func hash() throws -> String { try XCTUnwrap(TemplateSnapshot(folder: mac.folder.appendingPathComponent("template")).templateHash) }
        /// As `BookTemplate` does with a compiler.
        func compile(_ script: String = "compiled") throws {
            _ = try bundles.cache.store(TemplateBundleSyncTests.bundle(script), templateHash: hash(), compiler: XCTUnwrap(bundles.compiler))
        }
        func script() throws -> String? {
            try bundles.bundle(templateHash: hash()).flatMap { try TemplateBundle(encoded: Data(contentsOf: $0))?.files["template.js"] }.map { String(decoding: $0, as: UTF8.self) }
        }
    }
    private static func bundle(_ script: String) -> TemplateBundle { TemplateBundle(files: ["template.js": Data(script.utf8)], urls: [:], pictureScopes: [:], warnings: []) }

    private func device(_ mac: Mac, compiler: String?) -> Device {
        let cache = TemplateBundleCache(folder: work.appendingPathComponent(mac.name + "/templates")), bundles = PrecompiledTemplateBundles(cache: cache, compiler: compiler), clock = clock
        var options = SyncEngine.Options(mac: mac.name)
        options.now = { clock.now }
        return Device(mac: mac, bundles: bundles, engine: SyncEngine(mac.session, mac.remote, pictures: mac.pictures, templates: bundles, options: options))
    }
    /// A Mac that compiles and an iPad that does not, with the same book, of which nothing was compiled yet.
    private func devices() async throws -> (Device, Device) {
        let (one, other) = try await pair()
        return (device(one, compiler: "one"), device(other, compiler: nil))
    }
    private func change(_ template: String, on device: Device) async throws {
        try Data(template.utf8).write(to: device.mac.folder.appendingPathComponent("template/index.tsx"))
        await device.mac.session.checkOutside()
    }
    private func key(_ device: Device) throws -> String { try BlobKey.templateBundle(Self.bookID, templateHash: device.hash()).key }
    private func remoteBundles() async throws -> [String] { try await store.list("books/\(Self.bookID)/bundles/").map(\.key) }
    /// Over a store without a key index, as a folder is, and over one with, as iCloud is.
    private func overEachStore(_ body: () async throws -> Void) async throws {
        try await body()
        for indexed: any SyncStore in [MemoryStore(.likeCloudKit), CloudKitSyncStore(FakeCloudKit())] {
            try await begin()
            store = indexed
            try await body()
        }
    }

    func testAPushSendsTheBundleAfterItsCommitAndOnce() async throws {
        try await overEachStore {
            let (mac, _) = try await devices()
            try await change("export default 2;\n", on: mac)
            try mac.compile()
            _ = mac.mac.store.requests()
            let pushed = try await inSync(mac.engine.sync())
            XCTAssertEqual(pushed.pushed.count, 1)
            let requests = mac.mac.store.requests(), sent = try requests.firstIndex(of: "put " + key(mac))
            let commit = requests.firstIndex { $0.hasPrefix("put ") && $0.contains("/snapshots/") || $0 == "batch 2" }
            XCTAssertGreaterThan(try XCTUnwrap(sent), try XCTUnwrap(commit), "bundle upload runs after the commit so edits are not delayed: \(requests)")
            let there = try await store.get(key(mac))
            XCTAssertEqual(there, try mac.bundles.encodedBundle(of: mac.hash()))

            try await mac.mac.title("Later")
            try await inSync(mac.engine.sync())
            XCTAssertFalse(mac.mac.store.requests().contains { $0.contains("/bundles/") })
        }
    }

    func testAPullBringsTheBundleBeforeTheVersionIsInPlace() async throws {
        try await overEachStore {
            let (mac, pad) = try await devices()
            let before = try pad.hash()
            // The hash is of the names as the disk has them, in either Unicode form.
            for name in ["caf\u{E9}.ts", "nai\u{308}ve.ts"] {
                let place = open(mac.mac.folder.path + "/template/" + name, O_CREAT | O_WRONLY, 0o644)
                XCTAssertEqual(write(place, "1", 1), 1)
                close(place)
            }
            try await change("export default 2;\n", on: mac)
            try mac.compile()
            try await inSync(mac.engine.sync())
            let template = pad.mac.folder.appendingPathComponent("template"), hashWhenAsked = Locked<String?>(nil)
            pad.mac.store.step = { moment, request in
                guard moment == .after, request.contains("/bundles/") else { return }
                hashWhenAsked.change { $0 = try? TemplateSnapshot(folder: template).templateHash }
            }
            XCTAssertNil(try pad.script())
            let pulled = try await inSync(pad.engine.sync())
            XCTAssertEqual(pulled.pulled.count, 1)
            XCTAssertEqual(hashWhenAsked.value, before, "whoever shows the new template finds its bundle")
            XCTAssertEqual(try pad.script(), "compiled")
            XCTAssertEqual(try pad.hash(), try mac.hash())
            // Nothing more is asked, and the iPad sends nothing back.
            _ = pad.mac.store.requests()
            try await pad.mac.title("From the iPad")
            try await inSync(pad.engine.sync())
            XCTAssertFalse(pad.mac.store.requests().contains { $0.contains("/bundles/") })
        }
    }

    func testABundleThatWasCompiledLaterFollowsWithTheNextSync() async throws {
        try await overEachStore {
            let (mac, pad) = try await devices()
            try await inSync(mac.engine.sync())
            try await inSync(pad.engine.sync())
            var there = try await remoteBundles()
            XCTAssertEqual(there, [])
            XCTAssertNil(try pad.script())
            try mac.compile()
            let sent = try await inSync(mac.engine.sync())
            XCTAssertEqual(sent.pushed, [], "it needs no version of its own")
            there = try await remoteBundles()
            XCTAssertEqual(there, [try key(mac)])
            try await inSync(pad.engine.sync())
            XCTAssertEqual(try pad.script(), "compiled")
        }
    }

    func testTheFirstBundleOfATemplateStays() async throws {
        try await overEachStore {
            let (one, _) = try await devices()
            try one.compile()
            try await inSync(one.engine.sync())
            // The same book on another Mac with a later compiler, which made its own.
            let first = try await store.get(key(one)), other = device(try await second("Third", of: one.mac), compiler: "two")
            try other.compile("another")
            try await inSync(other.engine.sync())
            let now = try await store.get(key(one))
            XCTAssertEqual(now, first)
            XCTAssertEqual(try other.script(), "another")
        }
    }

    func testADamagedBundleOrOneOfAnotherTemplateIsNotKept() async throws {
        let whole = try Self.bundle("compiled").encoded(templateHash: String(repeating: "a", count: 64))
        for bytes in [whole, whole.dropLast(), Data("no bundle".utf8), Data()] {
            try await overEachStore {
                let (_, pad) = try await devices()
                try await store.putIfAbsent(key(pad), .bytes(Data(bytes)))
                _ = pad.mac.store.requests()
                for _ in 0..<2 { try await inSync(pad.engine.sync()) }
                XCTAssertNil(try pad.script())
                XCTAssertFalse(try pad.bundles.hasBundle(of: pad.hash()))
                XCTAssertEqual(pad.mac.store.requests().filter { $0.contains("/bundles/") }, ["get " + (try key(pad))], "asked for once")
            }
            try await begin()
        }
    }

    func testARemoteOfEarlierVersionsSyncsAsBefore() async throws {
        try await overEachStore {
            let (mac, pad) = try await devices()
            // Neither knows of compiled templates.
            try await mac.mac.title("Without")
            try await inSync(mac.mac.engine.sync())
            _ = pad.mac.store.requests()
            let pulled = try await inSync(pad.engine.sync())
            XCTAssertEqual(pulled.pulled.count, 1)
            XCTAssertNil(pulled.leftError)
            XCTAssertNil(try pad.script())
            if store.features.contains(.changes) { XCTAssertFalse(pad.mac.store.requests().contains { $0.contains("/bundles/") }, "the index says that there is none") }
            try await assertSame(mac.mac, pad.mac)
            // And one that does not know of them takes a book that has one.
            try mac.compile()
            try await mac.mac.title("With")
            try await inSync(mac.engine.sync())
            try await inSync(pad.mac.engine.sync())
            try await assertSame(mac.mac, pad.mac)
            XCTAssertNil(try pad.script())
        }
    }

    func testABundleThatCannotBeSentOrFetchedStopsNoSync() async throws {
        try await overEachStore {
            let (mac, pad) = try await devices()
            try mac.compile()
            try await mac.mac.title("New")
            for device in [mac, pad] { device.mac.store.step = { _, request in if request.contains("/bundles/") { throw SyncStoreError(.full) } } }
            let sent = try await inSync(mac.engine.sync())
            XCTAssertEqual(sent.pushed.count, 1)
            XCTAssertNil(sent.leftError)
            mac.mac.store.step = { _, _ in }
            try await inSync(mac.engine.sync())
            let there = try await remoteBundles()
            XCTAssertEqual(there, [try key(mac)])
            let pulled = try await inSync(pad.engine.sync())
            XCTAssertEqual(pulled.pulled.count, 1)
            XCTAssertNil(try pad.script())
            pad.mac.store.step = { _, _ in }
            try await inSync(pad.engine.sync())
            XCTAssertEqual(try pad.script(), "compiled")
        }
    }

    func testCleanUpKeepsActiveBundleAndRemovesSupersededBundles() async throws {
        let (mac, _) = try await devices()
        try mac.compile("first")
        try await inSync(mac.engine.sync())
        let oldKey = try key(mac)
        // Edit the template so a second bundle is uploaded and the first is superseded.
        try await change("export default 2;\n", on: mac)
        try mac.compile("second")
        try await inSync(mac.engine.sync())
        let activeKey = try key(mac)
        XCTAssertNotEqual(oldKey, activeKey)
        // More than a week ago: Clean Up sweeps the superseded bundle and keeps the active tip's bundle.
        let later = WatchedStore(store)
        later.age = 30 * 24 * 60 * 60
        let remote = SyncRemote(later)
        let plan = try await remote.planCleanUp()
        XCTAssertEqual(plan.skipped, [:])
        let plannedBundles = plan.books.flatMap(\.objects).map(\.key).filter { $0.contains("/bundles/") }
        XCTAssertEqual(plannedBundles, [oldKey])
        _ = try await remote.cleanUp(plan)
        let afterCleanUp = try await remoteBundles()
        XCTAssertEqual(afterCleanUp, [activeKey])
        // Deleting the book removes the remaining active bundle as well.
        try await SyncRemote(store).deleteBook(Self.bookID)
        let left = try await remoteBundles()
        XCTAssertEqual(left, [])
    }

    func testTheKeyOfABundle() throws {
        let hash = String(repeating: "0a", count: 32), key = try BlobKey.templateBundle(Self.bookID, templateHash: hash)
        XCTAssertEqual(key.key, "books/\(Self.bookID)/bundles/\(hash)-v1.templatebundle")
        XCTAssertEqual(BlobKey(key.key), key)
        XCTAssertNil(key.digest)
        XCTAssertTrue(key.isSweepable)
        XCTAssertTrue(StoreKey.isValid(key.key))
        for other in ["books/\(Self.bookID)/bundles/\(hash)", "books/\(Self.bookID)/bundles/\(hash)-v2.templatebundle", "books/x/bundles/\(hash)-v1.templatebundle",
                      "others/\(Self.bookID)/bundles/\(hash)-v1.templatebundle", "books/\(Self.bookID)/content/\(hash)-v1.templatebundle"] { XCTAssertNil(BlobKey(other), other) }
        XCTAssertThrowsError(try BlobKey.templateBundle(Self.bookID, templateHash: "../x"))
    }
}
