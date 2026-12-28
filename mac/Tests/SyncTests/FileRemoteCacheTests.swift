import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit
@testable import ImageFlowSyncConnection
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// The key index that is kept for the next start. The requests are counted: `all` lists a book in full, `changes` asks with a token.
final class FileRemoteCacheTests: EngineTestCase {
    private let memory = Locked(MemoryStore(.likeCloudKit))
    override func newStorage() -> TestStorage {
        let store = MemoryStore(.likeCloudKit)
        memory.change { $0 = store }
        return TestStorage { store }
    }
    private let book = EngineTestCase.bookID
    private var folder: URL { work.appendingPathComponent("sync-index") }
    private func cache(_ account: String = "one") -> FileRemoteCache { FileRemoteCache(folder, account: account) }
    private func file(_ kind: String, _ remote: String) -> URL { folder.appendingPathComponent("\(remote)/\(book).\(kind).json") }
    private func blob(_ text: String) throws -> SyncRemote.SmallBlob { let bytes = Data(text.utf8); return .init(try .content(book, digest: SyncDigest.of(bytes)), bytes) }
    private func commit(_ text: String, _ parents: [String] = []) throws -> CommitHeader {
        try CommitHeader(commitID: UUID().uuidString.lowercased(), bookID: book, parents: parents, bookStateRevision: SyncDigest.of(Data(text.utf8)), createdAt: "2026-12-01T10:00:00.000Z", title: text,
                         stateDigest: SyncDigest.of(Data(text.utf8)), coverDigest: nil)
    }
    /// A book with two commits and some files, and what a launch has kept of it.
    private func launched() async throws -> (identity: String, commits: [CommitHeader]) {
        let remote = SyncRemote(store, cache: cache()), one = try commit("one"), two = try commit("two", [one.commitID])
        let identity = try await remote.identity()
        try await remote.put((0..<60).map { try blob("text \($0)") })
        for commit in [one, two] { try await remote.put(commit, state: Data(commit.title.text.utf8)) }
        _ = try await remote.commits(book)
        return (identity, [one, two])
    }
    /// What a start asks the store for the commits, and that it finds what a listing in full does.
    @discardableResult
    private func start(_ cache: any RemoteCache, line: UInt = #line) async throws -> [String] {
        let watched = WatchedStore(store), remote = SyncRemote(watched, cache: cache)
        let commits = try await remote.commits(book), requests = watched.requests()
        let (fresh, found, there) = (try await SyncRemote(store).commits(book), try await remote.objects(book), try await store.list("books/\(book)/"))
        XCTAssertEqual(Set(commits.map(\.commitID)), Set(fresh.map(\.commitID)), line: line)
        XCTAssertEqual(found, there, line: line)
        return requests
    }
    private let full = ["get remote.json", "all"], short = ["get remote.json", "changes"]

    func testAStartAsksOnlyForWhatChanged() async throws {
        let (_, commits) = try await launched()
        let first = try await start(cache())
        XCTAssertEqual(first, short, "neither a listing nor a commit that was read before")
        let without = try await start(MemoryRemoteCache())
        XCTAssertEqual(Array(without.prefix(2)), full)
        XCTAssertEqual(without.count, 4, "as at every start before")
        // Another Mac adds and removes meanwhile.
        let elsewhere = SyncRemote(store), three = try commit("three", [commits[1].commitID])
        try await elsewhere.put(three, state: Data("three".utf8))
        try await store.delete([blob("text 7").key.key])
        let next = try await start(cache())
        XCTAssertEqual(next, short + ["get " + (try RemoteKey.commit(book, three.commitID))])
        let last = try await start(cache())
        XCTAssertEqual(last, short)
    }
    /// The sync of a whole book after a start.
    func testABookAfterAStart() async throws {
        let mac = try await first(), folder = folder
        mac.cache = { FileRemoteCache(folder, account: "one") }
        try await mac.open()
        try await mac.addPictures(60, of: 100)
        try await inSync(mac.engine.start())
        try await inSync(mac.engine.sync())
        try await mac.open()
        _ = mac.store.requests()
        try await inSync(mac.engine.sync())
        let requests = mac.store.requests()
        XCTAssertFalse(requests.contains("all") || requests.contains { $0.hasPrefix("list") }, "\(requests)")
        XCTAssertLessThanOrEqual(requests.count, 6, "\(requests)")
    }

    /// Whatever is wrong with a file, the book is listed in full, and a good file is there after.
    func testAFileThatIsOfNoUse() async throws {
        let (identity, _) = try await launched(), index = file("index", identity), good = try Data(contentsOf: index)
        func sealed(_ change: (inout [String: Any]) -> Void) throws -> Data {
            var kept = try object(good.dropFirst(65)) as! [String: Any]
            change(&kept)
            let bytes = try JSONSerialization.data(withJSONObject: kept)
            return Data((SyncDigest.of(bytes) + "\n").utf8) + bytes
        }
        var flipped = good
        flipped[good.count / 2] ^= 1
        let useless: [(String, Data?)] = [("missing", nil), ("empty", Data()), ("cut off", good.prefix(good.count / 2)), ("damaged", flipped), ("no index", Data("{}".utf8)), ("later format", try sealed { $0["version"] = 2 }),
            ("earlier format", try sealed { $0["version"] = nil }), ("another remote", try sealed { $0["remote"] = "another" }), ("another account", try sealed { $0["account"] = "two" }),
            ("another book", try sealed { $0["book"] = "another" }), ("no token", try sealed { $0["content"] = ["entries": [:]] })]
        let same = try sealed { _ in }
        try same.write(to: index)
        let control = try await start(cache())
        XCTAssertEqual(control, short, "the test makes files that are read")
        for (what, bytes) in useless {
            if let bytes { try bytes.write(to: index) } else { try FileManager.default.removeItem(at: index) }
            let requests = try await start(cache())
            XCTAssertEqual(requests, full, what)
            let next = try await start(cache())
            XCTAssertEqual(next, short, what)
        }
        // The commits are read again when those cannot be used.
        try Data("damaged".utf8).write(to: file("commits", identity))
        let requests = try await start(cache())
        XCTAssertEqual(requests.count, 4)
    }
    /// What cannot be written is asked for again, and nothing fails.
    func testAFolderThatCannotBeWritten() async throws {
        try Data("a file".utf8).write(to: folder)
        _ = try await launched()
        let requests = try await start(cache())
        XCTAssertEqual(Array(requests.prefix(2)), full)
    }

    func testATokenThatIsNoLongerTaken() async throws {
        _ = try await launched()
        await memory.value.expireTokens()
        try await store.delete([blob("text 7").key.key])
        let first = try await start(cache()), next = try await start(cache())
        XCTAssertEqual(first, short + ["all"])
        XCTAssertEqual(next, short)
    }
    /// The zone of the book is deleted, and made again, as CloudKit answers it.
    func testAZoneThatIsDeleted() async throws {
        let fake = FakeCloudKit()
        store = CloudKitSyncStore(fake)
        let (identity, commits) = try await launched()
        await fake.userDeletes(book)
        let none = try await SyncRemote(store, cache: cache()).commits(book)
        XCTAssertEqual(none, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file("index", identity).path))
        _ = try await launched()
        let kept = try Data(contentsOf: file("index", identity))
        await fake.userDeletes(book)
        try await SyncRemote(store).put(commits[0], state: Data("one".utf8))
        // As if the app had not run meanwhile.
        try kept.write(to: file("index", identity))
        let requests = try await start(cache())
        XCTAssertEqual(requests.prefix(3), ["get remote.json", "changes", "all"])
    }
    /// An account that was emptied has another identity, and another account has one, too. What was kept of the one before goes.
    func testAnotherRemoteAndAnotherAccount() async throws {
        let (identity, _) = try await launched()
        let two = try await start(cache("two"))
        XCTAssertEqual(Array(two.prefix(2)), full, "even if both had the same identity")
        await memory.value.removeAll()
        let (next, _) = try await launched()
        XCTAssertNotEqual(next, identity)
        XCTAssertEqual(try files(in: folder), [next])
    }
    /// The app gives the folder to iCloud, with its account; a folder as storage is listed each time.
    func testTheAppKeepsItForICloud() async throws {
        let fake = FakeCloudKit(), cloud = CloudKitSyncStore(fake), keeping = folder
        func remote(_ connection: SyncConnection) throws -> SyncRemote { guard case .ready(let remote, _) = connection.storage else { throw XCTestError(.failureWhileWaiting) }; return remote }
        let one = try remote(await SyncConnection.to(.iCloud, keeping: keeping) { cloud }), identity = try await one.identity()
        try await one.put(commit("one"), state: Data("one".utf8))
        _ = try await one.commits(book)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file("index", identity).path))
        _ = await fake.takeCalls()
        _ = try await remote(await SyncConnection.to(.iCloud, keeping: keeping) { cloud }).commits(book)
        let calls = await fake.takeCalls()
        XCTAssertEqual(calls.filter { $0 == .fetch }.count, 1, "the identity, and no commit")
        let shared = work.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let other = try remote(await SyncConnection.to(.folder(shared), keeping: work.appendingPathComponent("none")))
        try await other.put(commit("one"), state: Data("one".utf8))
        _ = try await other.commits(book)
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.appendingPathComponent("none").path))
    }

    // MARK: What is old decides nothing

    /// Until the store has said what changed, nobody is told that something is there.
    func testAnIndexCountsOnlyWithTheFeed() async throws {
        _ = try await launched()
        let gone = try blob("text 7").key, kept = try blob("text 8").key, watched = WatchedStore(store), remote = SyncRemote(watched, cache: cache())
        try await store.delete([gone.key])
        watched.step = { _, request in if request == "changes" { throw SyncStoreError(.offline) } }
        await assertThrows(.offline) { try await remote.commits(self.book) }
        var (has, hasOther) = (await remote.lists(gone), await remote.lists(kept))
        XCTAssertEqual([has, hasOther], [false, false])
        watched.step = { _, _ in }
        _ = try await remote.commits(book)
        (has, hasOther) = (await remote.lists(gone), await remote.lists(kept))
        XCTAssertEqual([has, hasOther], [false, true])
    }
    /// What this Mac stored is known in this launch, and kept only once the feed has it.
    func testOwnWritesAreKeptOnceTheFeedHasThem() async throws {
        let (identity, _) = try await launched(), remote = SyncRemote(store, cache: cache()), new = try blob("new").key, away = try blob("text 7").key
        _ = try await remote.commits(book)
        try await remote.put([blob("new")])
        // Something is written meanwhile that has the index kept.
        try await remote.delete([BlobKey.cover(book, digest: SyncDigest.of(Data()))])
        var kept = try await XCTUnwrapped(cache().keyIndex(remote: identity, book: book)), lists = await remote.lists(new)
        XCTAssertTrue(lists)
        XCTAssertNil(kept.entries[new.key])
        XCTAssertNotNil(kept.entries[away.key])
        _ = try await remote.commits(book)
        (kept, lists) = (try await XCTUnwrapped(cache().keyIndex(remote: identity, book: book)), await remote.lists(new))
        XCTAssertNotNil(kept.entries[new.key])
    }
    /// An index that lacks a commit, with a token that says nothing of it, as no store should make one: the warning lists the book itself.
    func testTheWarningBeforeADeletionListsTheStore() async throws {
        let (identity, commits) = try await launched(), good = try await XCTUnwrapped(cache().keyIndex(remote: identity, book: book))
        var wrong = good
        wrong.entries[try RemoteKey.commit(book, commits[1].commitID)] = nil
        await cache().keep(wrong, remote: identity, book: book)
        let watched = WatchedStore(store), remote = SyncRemote(watched, cache: cache()), misled = try await remote.commits(book)
        XCTAssertEqual(misled.count, 1, "the index is wrong")
        // The user is told of the version that this index does not have.
        let warning = try await SyncEngine.deletionWarning(of: book, on: remote)
        XCTAssertTrue(warning.isIncomplete)
        XCTAssertEqual(warning.unread, [commits[1].commitID])
    }
    /// The same for Clean Up, in a book with real versions and something to delete.
    func testCleanUpDoesNotGoByTheIndex() async throws {
        let mac = try await first()
        try await inSync(mac.engine.start())
        try await mac.title("Another")
        try await inSync(mac.engine.sync())
        let orphan = try BlobKey.original(book, digest: SyncDigest.of(Data("orphan".utf8)), ext: ".jpg").key, commits = try await commits()
        try await store.putIfAbsent(orphan, .bytes(Data("orphan".utf8)))
        let before = SyncRemote(store, cache: cache()), identity = try await before.identity()
        _ = try await before.commits(book)
        var wrong = try await XCTUnwrapped(cache().keyIndex(remote: identity, book: book))
        wrong.entries[try RemoteKey.commit(book, commits[0].commitID)] = nil
        /// A launch that finds the wrong index.
        func launch() async throws -> (SyncRemote, WatchedStore) {
            await cache().keep(wrong, remote: identity, book: book)
            let watched = WatchedStore(store), remote = SyncRemote(watched, cache: cache()), misled = try await remote.commits(book)
            XCTAssertEqual(misled.count, 1, "the index is wrong")
            watched.age = 8 * 24 * 60 * 60
            _ = watched.requests()
            return (remote, watched)
        }
        let (planner, asked) = try await launch(), plan = try await planner.planCleanUp()
        XCTAssertEqual(plan.books.flatMap(\.objects).map(\.key), [orphan])
        XCTAssertTrue(asked.requests().contains("all"))
        let (cleaner, watched) = try await launch(), freed = try await cleaner.cleanUp(plan), requests = watched.requests()
        XCTAssertEqual(freed.objects, 1)
        XCTAssertTrue(requests.contains("all"), "\(requests)")
        let left = try await store.head(orphan)
        XCTAssertNil(left)
    }
    /// Forgotten while the first question of a launch is under way: what was kept does not come back with its answer.
    func testAnIndexIsForgottenWhileTheStoreIsAsked() async throws {
        let (identity, commits) = try await launched()
        var wrong = try await XCTUnwrapped(cache().keyIndex(remote: identity, book: book))
        wrong.entries[try RemoteKey.commit(book, commits[1].commitID)] = nil
        await cache().keep(wrong, remote: identity, book: book)
        let watched = WatchedStore(store), remote = SyncRemote(watched, cache: cache()), isDone = Locked(false), book = book
        watched.step = { moment, request in
            guard moment == .after, request == "changes", !isDone.change({ let was = $0; $0 = true; return was }) else { return }
            await remote.forgetIndex(book, keepingCommits: true)
        }
        let found = try await remote.commits(book)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(watched.requests().prefix(3), ["get remote.json", "changes", "all"])
    }
    /// Nothing of a book that was deleted from sync stays, here or on a Mac that finds it gone. Commits have its titles.
    func testNothingIsKeptOfADeletedBook() async throws {
        let (identity, _) = try await launched(), place = folder.appendingPathComponent(identity), elsewhere = FileRemoteCache(work.appendingPathComponent("other"), account: "one")
        let other = SyncRemote(store, cache: elsewhere)
        _ = try await other.commits(book)
        XCTAssertEqual(try files(in: place).count, 2)
        let remote = SyncRemote(store, cache: cache())
        _ = try await remote.commits(book)
        try await remote.deleteBook(book)
        XCTAssertEqual(try files(in: place), [])
        _ = try await other.commits(book)
        XCTAssertEqual(try files(in: work.appendingPathComponent("other/" + identity)), [])
    }
}
