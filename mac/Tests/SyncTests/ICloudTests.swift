import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

// What mac/checks/icloud.mjs runs with the real iCloud, and every other run of the tests over the stand-in, `FakeCloudKit`: tests of two Macs that are there already, and those that only
// say something about iCloud.

final class ICloudEngineTests: SyncEngineTests {
    override func newStorage() -> TestStorage { .iCloud() }
    override class var defaultTestSuite: XCTestSuite {
        super.defaultTestSuite.only(["testAnEditGoesFromOneMacToTheOther", "testDifferentEditsOfThreeMacsAreJoined", "testTheSameEditIsReportedAndLeftAlone", "testKeepBoth", "testChoices",
            "testStoppedAndAnotherRemote", "testABookDeletedOnAnotherMac", "testPicturesGoWithTheBook"])
    }
}
final class ICloudOriginalsTests: SyncOriginalsTests {
    override func newStorage() -> TestStorage { .iCloud() }
    override class var defaultTestSuite: XCTestSuite { super.defaultTestSuite.only(["testAnOriginalArrivesOnAnotherMac", "testOneThatIsExportedAgainReplacesTheOldFile"]) }
}
final class ICloudDownloadTests: BookDownloadTests {
    override func newStorage() -> TestStorage { .iCloud() }
    override class var defaultTestSuite: XCTestSuite { super.defaultTestSuite.only(["testABookOfTheListBecomesASyncedBook"]) }
}
final class ICloudLibraryTests: LibraryPassTests {
    override func stores() -> [any SyncStore] { [TestStorage.iCloud().connect()] }
    override class var defaultTestSuite: XCTestSuite { super.defaultTestSuite.only(["testVersionsAndRemovalsGoBothWays", "testOfTwoChangesTheLaterOneHolds"]) }
}

/// The store and what lies over it.
final class ICloudStoreTests: EngineTestCase {
    override func newStorage() -> TestStorage { .iCloud() }
    private let book = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private func key(_ rest: String) -> String { "books/\(book)/\(rest)" }
    private func connect() throws -> CloudKitSyncStore { try XCTUnwrap(storage?.connect() as? CloudKitSyncStore) }
    private func database() throws -> any CloudKitDatabase { try XCTUnwrap(storage?.database) }
    /// Bytes that nothing makes smaller, and that iCloud has not seen before.
    private func random(_ size: Int) -> Data { var bytes = Data(count: size); bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, size) }; return bytes }

    /// No zone is there. Two Macs that begin at once agree on the identity.
    func testABeginningWithNothing() async throws {
        let (a, b) = (try connect(), try connect())
        try await TestStorage.timed("account status") { try await a.checkAccount() }
        let (user, same) = (try await a.userRecordID(), try await b.userRecordID())
        XCTAssertFalse(user.isEmpty)
        XCTAssertEqual(user, same)
        let (all, books, feed, missing) = (try await a.list(""), try await a.listPrefixes("books/"), try await a.changes(book: book, since: nil), try await a.get("remote.json"))
        XCTAssertEqual(all, [])
        XCTAssertEqual(books, [])
        XCTAssertNil(feed)
        XCTAssertNil(missing)
        let (one, other) = (SyncRemote(a, beforeCommit: a.accountCheck(for: user)), SyncRemote(b))
        let identities = try await TestStorage.timed("zone and identity, two Macs at once") { () in
            async let first = one.identity(), second = other.identity()
            return try await [first, second]
        }
        XCTAssertEqual(identities[0], identities[1])
        try await TestStorage.timed("first commit, with the zone of its book") { try await one.put(commit(book), state: Data("state".utf8)) }
        // A start later: everything is there.
        let later = SyncRemote(try connect())
        let library = try await TestStorage.timed("start with one small book: identity, books, tips") { () in _ = try await later.identity(); return try await later.library() }
        XCTAssertEqual(library.map(\.book.bookID), [book])
        try await TestStorage.timed("subscription") { try await a.subscribe() }
        try await b.subscribe()
    }

    /// More than one request may have, stored together, and what a listing in full costs.
    func testManyRecords() async throws {
        let a = try connect(), remote = SyncRemote(a), count = 620
        let blobs = try (0..<count).map { number in let bytes = Data("text \(number)".utf8); return SyncRemote.SmallBlob(try .content(book, digest: SyncDigest.of(bytes)), bytes) }
        let tooMany = try await a.putAllIfAbsent(blobs.prefix(401).map { StoreBatchObject(key: $0.key.key, bytes: $0.bytes) })
        XCTAssertEqual(tooMany, .declined)
        // CloudKit's own answer, for which there is that limit.
        let records = blobs.prefix(401).map { CloudKitNewRecord(name: $0.key.name, value: .data($0.bytes), size: $0.bytes.count, sha256: SyncDigest.of($0.bytes)) }
        do { _ = try await database().create(records, in: "nowhere", atomically: true, progress: nil); XCTFail("401 records were taken") } catch { XCTAssertEqual((error as? CloudKitFailure)?.code, "limitExceeded") }
        _ = try await remote.identity()
        try await TestStorage.timed("\(count) small records stored") { try await remote.put(blobs) }
        let late = SyncRemote(try connect()), listed = try await TestStorage.timed("\(count) records listed in full, as at a first start") { try await late.objects(book, in: .content) }
        XCTAssertEqual(Set(listed.map(\.key)), Set(blobs.map(\.key.key)))
        let again = try await TestStorage.timed("listed again with the token, nothing new") { try await late.objects(book, in: .content) }
        XCTAssertEqual(again, listed)
        var pages = 0, token: Data?, hasMore = true
        while hasMore { let page = try await database().changes(in: (storage?.namespace ?? "") + book, since: token, limit: nil); (pages, token, hasMore) = (pages + 1, page.token, page.hasMore) }
        TestStorage.note("CloudKit lists them in \(pages) pages")
        try await TestStorage.timed("\(count) records deleted") { try await a.delete(blobs.map(\.key.key)) }
        let zones = try await a.listPrefixes("books/")
        XCTAssertEqual(zones, [], "the zone of a book that has nothing goes")
    }

    /// On both sides of the limit for bytes in a record, and large.
    func testSizes() async throws {
        let (a, b) = (try connect(), try connect()), folder = try scratch(), limit = CloudKitSyncStore.inlineLimit
        for size in [0, limit - 1, limit, limit + 1, 6 << 20] {
            let bytes = random(size), digest = SyncDigest.of(bytes), file = folder.appendingPathComponent("up"), target = folder.appendingPathComponent("down"), name = key("originals/\(digest).jpg")
            try bytes.write(to: file)
            let put = try await TestStorage.timed("\(size) bytes up") { try await a.putIfAbsent(name, .file(file), sha256: digest) }
            XCTAssertEqual(put, .created)
            let isThere = try await TestStorage.timed("\(size) bytes down") { try await b.download(name, to: target) }
            XCTAssertTrue(isThere)
            let (found, head, fromFile) = (try await SyncDigest.of(file: target), try await b.head(name), try await b.get(name))
            XCTAssertEqual(found, digest)
            XCTAssertEqual(head?.size, size)
            XCTAssertEqual(fromFile, bytes)
            XCTAssertLessThan(getxattr(target.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
            XCTAssertEqual(try files(in: folder), ["down", "up"])
        }
        // As large as one batch gets.
        let batch = (0..<4).map { StoreBatchObject(key: key("content/\($0)"), bytes: random(CloudKitSyncStore.batchLimit / 4)) }
        let put = try await TestStorage.timed("a batch of \(CloudKitSyncStore.batchLimit) bytes") { try await a.putAllIfAbsent(batch) }
        XCTAssertEqual(put, .created)
    }

    /// Of two Macs that store the same key at once, one does, and both read what it stored.
    func testTwoWriters() async throws {
        let (a, b) = (try connect(), try connect())
        var first = 0
        for round in 0..<8 {
            let name = key("content/\(round)"), beside = key("content/beside-\(round)")
            // The batch takes a little longer on its way, so in every second round it begins first.
            async let one = { if round % 2 == 1 { try await Task.sleep(for: .milliseconds(150)) }; return try await a.putIfAbsent(name, .bytes(Data("a".utf8))) }(), other = b.putAllIfAbsent([StoreBatchObject(key: name, bytes: Data("b".utf8)), StoreBatchObject(key: beside, bytes: Data())])
            let (mine, theirs) = try await (one, other)
            XCTAssertEqual([mine == .created, theirs == .created].filter { $0 }.count, 1)
            if mine == .created { first += 1 }
            let (read, same, isBeside) = (try await a.get(name), try await b.get(name), try await a.head(beside) != nil)
            XCTAssertEqual(read, Data((mine == .created ? "a" : "b").utf8))
            XCTAssertEqual(read, same)
            XCTAssertEqual(isBeside, theirs == .created, "a batch stores all or nothing")
        }
        TestStorage.note("8 rounds: the single put won \(first), the batch \(8 - first)")
    }

    /// A token is good for another connection, as after a start, until the zone is another one.
    func testTokens() async throws {
        let (a, b) = (try connect(), try connect())
        for name in ["one", "two"] { try await a.putIfAbsent(key("content/" + name), .bytes(Data(name.utf8))) }
        let feed = try await b.changes(book: book, since: nil), token = try XCTUnwrap(feed?.token)
        XCTAssertEqual(feed?.changed.map(\.key), [key("content/one"), key("content/two")])
        try await a.putIfAbsent(key("content/three"), .bytes(Data()))
        try await a.delete([key("content/one"), key("content/never")])
        let news = try await connect().changes(book: book, since: token)
        XCTAssertEqual(news?.changed.map(\.key), [key("content/three")])
        XCTAssertEqual(news?.deleted, [key("content/one")])

        await assertThrows(.changeTokenExpired, "no token") { try await b.changes(book: self.book, since: Data("no token".utf8)) }
        // The book is deleted with its zone, and there again.
        let remote = SyncRemote(b)
        _ = try await remote.identity()
        let before = try await remote.objects(book, in: .content).count
        XCTAssertEqual(before, 2)
        try await a.delete([key("content/two"), key("content/three")])
        let gone = try await b.changes(book: book, since: token)
        XCTAssertNil(gone)
        try await a.putIfAbsent(key("content/four"), .bytes(Data()))
        await assertThrows(.changeTokenExpired, "of the zone before") { try await b.changes(book: self.book, since: token) }
        let now = try await remote.objects(book, in: .content)
        XCTAssertEqual(now.map(\.key), [key("content/four")], "the remote lists the book anew")
    }

    /// Clean Up asks what time it is by an object of its own, which it removes. Then the book is deleted from sync.
    func testCleanUpAndDeletion() async throws {
        let mac = try await first()
        _ = try await mac.export("segla", "an original")
        try await inSync(mac.engine.start())
        let used = Set(try await store.list("").map(\.key)), orphan = "books/\(Self.bookID)/originals/\(SyncDigest.of(Data("nobody names this".utf8))).jpg"
        try await store.putIfAbsent(orphan, .bytes(Data("nobody names this".utf8)))
        let watched = WatchedStore(try connect()), remote = SyncRemote(watched), busy = try await remote.planCleanUp()
        XCTAssertEqual(busy.skipped, [Self.bookID: .inUse], "by the clock of the storage")
        watched.age = 8 * 24 * 60 * 60
        let plan = try await TestStorage.timed("Clean Up, plan") { try await remote.planCleanUp() }
        XCTAssertEqual(plan.books.flatMap(\.objects).map(\.key), [orphan])
        try await TestStorage.timed("Clean Up") { _ = try await remote.cleanUp(plan) }
        let after = Set(try await store.list("").map(\.key))
        XCTAssertEqual(after, used, "nothing under probes/ either")

        let other = SyncRemote(try connect())
        try await TestStorage.timed("Delete from Sync") { _ = try await other.deleteBook(Self.bookID) }
        let books = try await SyncRemote(try connect()).books(), left = try await store.list("books/")
        guard case .deleted = books.first?.state else { return XCTFail("\(books)") }
        XCTAssertEqual(left.map(\.key), ["books/\(Self.bookID)/deleted.json"])
        guard case .deleted = try await mac.engine.sync().result else { return XCTFail("The Mac that has the book did not see it.") }
    }

    /// Cancelled in the middle, an upload leaves nothing, here or there, and can be done again.
    func testACancelledUpload() async throws {
        let store = try connect(), folder = try scratch(), file = folder.appendingPathComponent("original.jpg"), bytes = random(8 << 20), digest = SyncDigest.of(bytes), name = key("originals/\(digest).jpg")
        try bytes.write(to: file)
        let begun = AsyncStream<Int>.makeStream()
        let upload = Task { try await store.putIfAbsent(name, .file(file), sha256: digest) { done, total in if done > 0, done < total ?? 0 { begun.continuation.yield(done) } } }
        let watch = Task { for await done in begun.stream { return done }; return 0 }
        Task { _ = try? await upload.value; begun.continuation.finish() }
        let done = await watch.value
        let began = ContinuousClock.now
        upload.cancel()
        do {
            _ = try await upload.value
            if TestStorage.isReal { XCTFail("The upload had ended before it was cancelled.") }
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        TestStorage.note("cancelled at \(done) of \(bytes.count) bytes, over after \(began.duration(to: .now).formatted(.units(allowed: [.milliseconds])))")
        XCTAssertEqual(try files(in: folder), ["original.jpg"])
        let head = try await store.head(name)
        if let head { XCTAssertEqual(head.size, bytes.count) }
        let again = try await TestStorage.timed("the same upload again") { try await store.putIfAbsent(name, .file(file), sha256: digest) }
        XCTAssertEqual(again, head == nil ? .created : .existed)
    }

    /// The app is killed while it uploads: the clone it leaves goes with the next start, the upload is done then, and the other Mac gets the original.
    func testAKilledUpload() async throws {
        let (one, other) = try await pair(), bytes = random(16 << 20), photos = one.folder.appendingPathComponent("photos"), digest = SyncDigest.of(bytes)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try bytes.write(to: one.original("segla"))
        await one.pictures.set("segla", .init(digest: digest, url: one.original("segla")))
        await one.session.record(pictureFacts: ["segla": Data(#"{"width": 10, "height": 8, "digest": "\#(digest)", "verified": "2026-12-01T10:00:00.000Z"}"#.utf8)])
        let name = "books/\(Self.bookID)/originals/\(digest).jpg"
        if let namespace = storage?.namespace, TestStorage.isReal { try await ICloudRunner.killUpload(of: one.original("segla"), to: name, in: namespace) } else {
            try bytes.write(to: photos.appendingPathComponent(".imageflow-upload-\(UUID().uuidString.lowercased()).tmp"))
        }
        let clones = { try self.files(in: photos).filter { $0.hasPrefix(".imageflow-upload-") } }
        XCTAssertEqual(try clones().count, 1, "a process that is killed cannot remove its clone")
        let head = try await store.head(name)
        XCTAssertNil(head)

        try await one.open()
        // A day later, in another launch.
        await one.engine.sweeps { UploadClones.sweep($0, launch: Date(), now: Date(timeIntervalSinceNow: UploadClones.grace + 1)) }
        try await TestStorage.timed("the sync after it, with 16 MB up") { _ = try await inSync(one.engine.sync()) }
        XCTAssertEqual(try clones(), [])
        try await inSync(other.engine.sync())
        let fetched = try await TestStorage.timed("16 MB down") { try await other.engine.fetchOriginals() }
        XCTAssertEqual(fetched.placed, ["segla"])
        let arrived = try await SyncDigest.of(file: other.original("segla"))
        XCTAssertEqual(arrived, digest)
        try await assertSame(one, other)
    }
    /// What CloudKit says is put before the user without the inner names of records.
    func testErrorsAreReadable() async throws {
        let database = try database(), store = try connect(), namespace = storage?.namespace ?? ""
        try await store.putIfAbsent(key("content/one"), .bytes(Data()))
        let large = CloudKitNewRecord(name: "large", value: .data(random(1_100_000)), size: 1_100_000, sha256: "")
        let tooLarge = try await database.create([large], in: namespace + book, atomically: false, progress: nil)["large"]
        XCTAssertEqual(tooLarge?.code, "limitExceeded")
        let message = try XCTUnwrap(tooLarge).storeError.message
        TestStorage.note(message)
        XCTAssertFalse(message.contains("<") || message.contains("__defaultOwner__"), message)
        let missing = CloudKitNewRecord(name: "missing", value: .asset(try scratch().appendingPathComponent("missing")), size: 1, sha256: "")
        let noFile = try await database.create([missing], in: namespace + book, atomically: false, progress: nil)["missing"]
        XCTAssertEqual(noFile?.code, "assetFileNotFound")
        // What is not there is no error to delete.
        let none = try await database.delete(["never"], in: namespace + book)
        XCTAssertEqual(none, [:])
        try await database.deleteZone(namespace + "never")
    }
}
private extension SyncEngine { func sweeps(_ body: @escaping @Sendable (URL) -> Void) { sweepsClones = body } }

/// How long the first sync of a book with many pictures takes, and a start after it. mac/checks/icloud.mjs runs these alone, after all others, so that nothing else is in their way.
final class ICloudTimingTests: EngineTestCase {
    override func newStorage() -> TestStorage { .iCloud() }
    private let count = 300, size = 60_000

    func testAFirstSyncAndAStart() async throws {
        let mac = try await first()
        try await mac.addPictures(count, of: TestStorage.isReal ? size : 200)
        try await TestStorage.timed("first sync of a book with \(count) previews of \(size / 1000) KB") { _ = try await inSync(mac.engine.start()) }
        let work = try scratch(), previews = TestPictures(), download = BookDownload(from: SyncRemote(try XCTUnwrap(storage).connect()), locations: BookLocations(books: work.appendingPathComponent("state")), staging: work.appendingPathComponent("staging"))
        try await TestStorage.timed("the same book downloaded on another Mac") { try await download.download(Self.bookID, to: work.appendingPathComponent("Coast.imageflow"), previews: previews) }
        let arrived = await previews.previews, sent = await mac.pictures.previews
        XCTAssertEqual(arrived, sent)

        // The same previews one at a time, as it was before there were batches: a few, as each takes as long as the other.
        let connection = try XCTUnwrap(storage).connect(), few = sent.values.prefix(10), began = ContinuousClock.now
        for preview in few { try await connection.putIfAbsent("books/\(Self.bookID)/proxies/\(UUID().uuidString.lowercased())-preview-v1.jpg", .bytes(preview.bytes)) }
        let each = began.duration(to: .now) / few.count
        TestStorage.note("one preview at a time, as before: \(each.formatted(.units(allowed: [.milliseconds]))) each, so \((each * count).formatted(.units(allowed: [.seconds]))) for all")

        // A larger book, and two starts: one that knows nothing, as every start before, and one that has the key index of the last.
        let blobs = try (0..<800).map { number in let bytes = Data("text \(number)".utf8); return SyncRemote.SmallBlob(try .content(Self.bookID, digest: SyncDigest.of(bytes)), bytes) }
        try await SyncRemote(connection).put(blobs)
        let folder = work.appendingPathComponent("sync-index")
        mac.cache = { FileRemoteCache(folder, account: "one") }
        for start in ["that lists the book in full, as before", "with the index of the last one"] {
            let remote = SyncRemote(try XCTUnwrap(storage).connect(), cache: FileRemoteCache(folder, account: "one"))
            _ = try await remote.identity()
            let commits = try await TestStorage.timed("the commits of a book with over \(count + blobs.count) records, at a start \(start)") { try await remote.commits(Self.bookID) }
            XCTAssertEqual(commits.count, 1)
        }
        try await mac.open()
        try await TestStorage.timed("the whole sync after such a start, nothing new") { _ = try await inSync(mac.engine.sync()) }
    }
}

final class UploadClonesTests: XCTestCase {
    func testOnlyOldOnesOfAnEarlierLaunchGo() throws {
        let work = try scratch(), book = work.appendingPathComponent("Book.imageflow"), elsewhere = work.appendingPathComponent("elsewhere"), day = UploadClones.grace
        let name = ".imageflow-upload-0f8fad5b-d9cb-469f-a165-70867728950e.tmp", others = ["photos/.imageflow-upload-mine.tmp", "photos/segla.jpg", ".hidden/\(name)", "linked/\(name)"]
        for folder in ["photos/deeper", "files", ".hidden"] { try FileManager.default.createDirectory(at: book.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("linked"), withDestinationURL: elsewhere)
        let clones = ["photos/\(name)", "photos/deeper/\(name)", "files/\(name)"]
        for path in clones + others { try Data().write(to: book.appendingPathComponent(path)) }
        let isThere = { (paths: [String]) in paths.map { FileManager.default.fileExists(atPath: book.appendingPathComponent($0).path) } }
        let later = Date(timeIntervalSinceNow: 1)

        UploadClones.sweep(book)
        XCTAssertEqual(isThere(clones), [true, true, true], "as the app does it, now")
        UploadClones.sweep(book, now: later.addingTimeInterval(2 * day))
        XCTAssertEqual(isThere(clones), [true, true, true], "old, but made since this process began")
        UploadClones.sweep(book, launch: later)
        XCTAssertEqual(isThere(clones), [true, true, true], "of an earlier launch, but another app may be sending it")
        UploadClones.sweep(book, launch: later, now: Date(timeIntervalSinceNow: day - 60))
        XCTAssertEqual(isThere(clones), [true, true, true], "not quite a day old")
        UploadClones.sweep(book, launch: later, now: later.addingTimeInterval(day))
        XCTAssertEqual(isThere(clones), [false, false, false])
        XCTAssertEqual(isThere(others), [true, true, true, true])
    }
    /// Without the time of the launch nothing would ever go.
    func testTheTimeOfTheLaunchIsKnown() {
        XCTAssertLessThanOrEqual(UploadClones.launch, Date())
        XCTAssertGreaterThan(UploadClones.launch, Date(timeIntervalSinceNow: -60 * 60))
    }
}
