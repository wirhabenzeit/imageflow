import XCTest
import ImageFlowBookCore
@testable import ImageFlowSync

/// `SyncRemote`, over the stores it will meet: with a change feed, as iCloud has, and without.
final class SyncRemoteTests: XCTestCase {
    private let book = "3f2b8c1e-5a6d-4e7f-8091-a2b3c4d5e6f7", other = "4a3c9d2f-6b7e-4f80-91a2-b3c4d5e6f708"
    private func data(_ text: String) -> Data { Data(text.utf8) }
    private func content(_ text: String, in book: String? = nil) throws -> BlobKey { try .content(book ?? self.book, digest: SyncDigest.of(data(text))) }
    private func original(_ text: String, in book: String? = nil) throws -> BlobKey { try .original(book ?? self.book, digest: SyncDigest.of(data(text)), ext: ".jpg") }

    /// Runs a test over each kind of store.
    private func overEachStore(_ test: (WatchedStore) async throws -> Void) async throws {
        for store in [MemoryStore(), MemoryStore(.likeCloudKit), FolderStore(root: try scratch())] as [any SyncStore] { try await test(WatchedStore(store)) }
    }
    /// Puts other bytes under a key, as only a test does.
    private func replace(_ store: any SyncStore, _ key: String, _ text: String) async throws {
        try await store.delete([key])
        try await store.putIfAbsent(key, .bytes(data(text)))
    }
    private func assertCommits(_ remote: SyncRemote, _ expected: [CommitHeader], line: UInt = #line) async throws {
        let found = try await remote.commits(book)
        XCTAssertEqual(found.sorted { $0.commitID < $1.commitID }, expected.sorted { $0.commitID < $1.commitID }, line: line)
    }

    // MARK: Identity

    func testARemoteHasOneIdentity() async throws {
        try await overEachStore { store in
            let ids = try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<4 { group.addTask { try await SyncRemote(store).identity() } }
                return try await group.reduce(into: Set<String>()) { $0.insert($1) }
            }
            XCTAssertEqual(ids.count, 1, "Macs that begin at once agree")
            let first = try XCTUnwrap(ids.first), remote = SyncRemote(store)
            let again = try await remote.identity(), books = try await remote.books()
            XCTAssertEqual(again, first)
            XCTAssertEqual(books, [], "the identity is no book")
            // One of a newer version is refused, never replaced.
            try await replace(store, "remote.json", #"{"version":2,"remoteId":"\#(first)"}"#)
            await assertThrows(.newerFormat) { try await remote.identity() }
            try await replace(store, "remote.json", #"{"version":1,"remo"#)
            await assertThrows(.unreadableIdentity) { try await remote.identity() }
        }
    }

    // MARK: Commits

    func testCommitsAndTheirSnapshots() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), first = commit(book), second = commit(book, [first.commitID], state: "second"), fork = commit(book, [first.commitID], state: "fork", at: "2026-11-22T10:00:00.000Z")
            for (record, state) in [(first, "state"), (second, "second"), (fork, "fork")] { try await remote.put(record, state: data(state)) }
            try await assertCommits(remote, [first, second, fork])
            try await assertCommits(SyncRemote(store), [first, second, fork])
            let tips = try await remote.tips(book), read = try await remote.commit(book, second.commitID), state = try await remote.blob(try content("second"))
            XCTAssertEqual(tips, [fork, second], "the oldest first")
            XCTAssertEqual(read, second)
            XCTAssertEqual(state, data("second"))
            let missing = try await remote.commit(book, UUID().uuidString)
            XCTAssertNil(missing)
            // A snapshot other than the one named is never stored, nor its commit.
            await assertThrows(.damaged(key: try! content("named").key)) { try await remote.put(commit(book, state: "named"), state: data("other")) }
            // Nor a commit that could not be read back.
            try await assertCommits(remote, [first, second, fork])
        }
    }

    func testACommitGoesUpWithItsSnapshotInOneRequestWhereTheStoreCan() async throws {
        let store = WatchedStore(MemoryStore(.likeCloudKit)), remote = SyncRemote(store), first = commit(book), second = commit(book, [first.commitID])
        _ = try await remote.identity()
        _ = store.requests()
        try await remote.put(first, state: data("state"))
        XCTAssertEqual(store.requests(), ["batch 2"])
        // The snapshot is there already, so the request stores nothing, and the commit goes up on its own.
        try await remote.put(second, state: data("state"))
        XCTAssertEqual(store.requests(), ["batch 2", "put " + (try content("state").key), "put " + (try RemoteKey.commit(book, second.commitID))])
        try await assertCommits(remote, [first, second])
        XCTAssertEqual(store.requests(), ["all"], "what this Mac just sent is not read back")
        // Too large for one request.
        let large = Data(count: MemoryStore.batchLimit), third = try CommitHeader(commitID: UUID().uuidString, bookID: book, parents: [], bookStateRevision: first.bookStateRevision, createdAt: first.createdAt, title: "", stateDigest: SyncDigest.of(large))
        try await remote.put(third, state: large)
        try await assertCommits(remote, [first, second, third])
    }

    /// The store has the commit, and the reply never came.
    func testACommitWhoseReplyWasLostIsRecognizedWhenItIsSentAgain() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), sent = commit(book), isLost = Locked(true)
            store.step = { moment, request in
                if moment == .after, request.hasPrefix("batch") || request.contains("/snapshots/"), isLost.change({ let was = $0; $0 = false; return was }) { throw SyncStoreError(.offline) }
            }
            await assertThrows(.offline) { try await remote.put(sent, state: data("state")) }
            try await remote.put(sent, state: data("state"))
            // By another Mac's remote too, which did not send it.
            try await SyncRemote(store).put(sent)
            try await assertCommits(remote, [sent])
            let different = sent.titled("Other")
            await assertThrows(.differentCommit) { try await remote.put(different) }
            try await assertCommits(remote, [sent])
        }
    }

    func testACommitThatWasSentIsWaitedForAndASnapshotIsNot() async throws {
        // Cancelled while the request with the commit runs: it ends, and is recorded.
        for kind in [MemoryStore.Kind.plain, .likeCloudKit] {
            let store = WatchedStore(MemoryStore(kind)), remote = SyncRemote(store), record = commit(book), running = Locked<Task<Void, Error>?>(nil)
            store.step = { moment, request in
                guard moment == .before, request.hasPrefix("batch") || request.contains("/snapshots/") else { return }
                while running.value == nil { await Task.yield() }
                running.value?.cancel()
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            let task = Task { try await remote.put(record, state: Data("state".utf8)) }
            running.change { $0 = task }
            try await task.value
            try await assertCommits(remote, [record])
        }
        // Cancelled during the snapshot, which goes up first: no look at the account, and no commit.
        let store = WatchedStore(MemoryStore()), looks = Locked(0), remote = SyncRemote(store) { looks.change { $0 += 1 } }, record = commit(book)
        store.step = { moment, request in if moment == .after, request.contains("/content/") { withUnsafeCurrentTask { $0?.cancel() } } }
        let task = Task { try await remote.put(record, state: Data("state".utf8)) }
        do { try await task.value; XCTFail("stored") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(looks.value, 0)
        try await assertCommits(remote, [])
    }

    func testTheAccountIsCheckedRightBeforeACommitIsSent() async throws {
        for kind in [MemoryStore.Kind.plain, .likeCloudKit] {
            let store = WatchedStore(MemoryStore(kind)), remote = SyncRemote(store) { throw SyncStoreError(.accountChanged) }
            await assertThrows(.accountChanged) { try await remote.put(commit(book), state: data("state")) }
            XCTAssertEqual(store.requests().filter { $0.hasPrefix("batch") || $0.contains("/snapshots/") }, [])
        }
    }

    func testDamagedCommitsAreLeftOutAndNewerOnesStopTheSync() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), good = commit(book), folder = try RemoteKey.snapshots(book)
            try await remote.put(good)
            let text = String(decoding: try good.stored(), as: UTF8.self)
            // Half written, no commit, an older version, another book's, the copy of a sync service, and what is no JSON file.
            for (name, body) in [("half.json", String(text.prefix(80))), ("list.json", "[1]"), ("old.json", text.replacingOccurrences(of: #""version":2"#, with: #""version":1"#)),
                                 ("other.json", String(decoding: try commit(other).stored(), as: UTF8.self)), ("less.json", text.replacingOccurrences(of: #""title":"Book","#, with: "")), ("note.txt", text)] {
                try await store.putIfAbsent(folder + name, .bytes(data(body)))
            }
            try await assertCommits(remote, [good])
            try await store.putIfAbsent(folder + "\(good.commitID) (1).json", .bytes(data(text)))
            let tips = try await remote.tips(book)
            XCTAssertEqual(tips, [good], "one commit, twice")
            for newer in [text.replacingOccurrences(of: #""version":2"#, with: #""version":3"#), #"{"version":2.5}"#, text.replacingOccurrences(of: #""version":2"#, with: #""version":2,"mood":"new""#)] {
                try await store.putIfAbsent(folder + "newer.json", .bytes(data(newer)))
                await assertThrows(.newerFormat) { try await remote.commits(book) }
                // Also once it is kept.
                await assertThrows(.newerFormat) { try await remote.commits(book) }
                try await store.delete([folder + "newer.json"])
            }
            try await remote.put(commit(other, title: "Other"))
            try await store.putIfAbsent(folder + "newer.json", .bytes(data(#"{"version":3}"#)))
            let library = try await remote.library()
            XCTAssertEqual(library.map(\.book), [.init(bookID: other, state: .synced), .init(bookID: book, state: .newer)], "it hides no other book")
        }
    }

    func testCommitsAreReadOnce() async throws {
        for kind in [MemoryStore.Kind.plain, .likeCloudKit] {
            let store = WatchedStore(MemoryStore(kind)), cache = MemoryRemoteCache(), first = commit(book), second = commit(book, [first.commitID])
            let there = SyncRemote(store)
            _ = try await there.identity()
            try await there.put(first)
            try await assertCommits(SyncRemote(store, cache: cache), [first])
            try await there.put(second)
            _ = store.requests()
            // The app was started again.
            let here = SyncRemote(store, cache: cache)
            try await assertCommits(here, [first, second])
            XCTAssertEqual(store.requests().filter { $0.hasPrefix("get books") }, ["get " + (try RemoteKey.commit(book, second.commitID))])
            try await assertCommits(here, [first, second])
            XCTAssertEqual(store.requests().filter { $0.hasPrefix("get") }, [])
            // One that was deleted and stored again is read again.
            let changed = first.titled("Changed")
            try await replace(store, try RemoteKey.commit(book, first.commitID), String(decoding: try changed.stored(), as: UTF8.self))
            try await assertCommits(here, [changed, second])
        }
    }

    // MARK: Blobs

    func testBlobsAreCheckedAgainstTheirDigest() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), folder = try scratch(), file = folder.appendingPathComponent("file.jpg"), target = folder.appendingPathComponent("target.jpg")
            try data("photo").write(to: file)
            let photo = try original("photo"), text = try content("text"), proxy = try BlobKey.proxy(book, originalDigest: SyncDigest.of(data("photo")), ext: ".jpg"), preview = SyncDigest.of(data("preview"))
            let puts = [try await remote.put(photo, .file(file)), try await remote.put(photo, .file(file)), try await remote.put(text, .bytes(data("text")))]
            XCTAssertEqual(puts, [.created, .existed, .created])
            await assertThrows(.digestMismatch) { try await remote.put(try content("one"), .bytes(data("other"))) }
            // The key of a proxy does not say what its bytes are.
            await assertThrows(.digestNeeded(key: proxy.key)) { try await remote.put(proxy, .bytes(data("preview"))) }
            try await remote.put(proxy, .bytes(data("preview")), sha256: preview)
            await assertThrows(.digestNeeded(key: proxy.key)) { try await remote.blob(proxy) }
            let (read, missing, isThere, isMissing) = (try await remote.blob(proxy, sha256: preview), try await remote.blob(try content("none")), try await remote.download(photo, to: target), try await remote.download(try content("none"), to: target))
            XCTAssertEqual(read, data("preview"))
            XCTAssertNil(missing)
            XCTAssertTrue(isThere)
            XCTAssertFalse(isMissing)
            // Damaged in the store: neither read, nor written over a good file.
            for blob in [photo, text, proxy] { try await replace(store, blob.key, "damaged") }
            await assertThrows(.damaged(key: text.key)) { try await remote.blob(text) }
            await assertThrows(.damaged(key: proxy.key)) { try await remote.blob(proxy, sha256: preview) }
            await assertThrows(.damaged(key: photo.key)) { try await remote.download(photo, to: target) }
            XCTAssertEqual(try Data(contentsOf: target), data("photo"))
            XCTAssertEqual(try files(in: folder), ["file.jpg", "target.jpg"])
        }
    }

    func testSmallBlobsGoUpTogether() async throws {
        let store = WatchedStore(MemoryStore(.likeCloudKit)), remote = SyncRemote(store), texts = (0..<5).map { "text \($0)" }
        let small = try texts.map { SyncRemote.SmallBlob(try content($0), data($0)) }
        try await remote.put(small[0].key, .bytes(small[0].bytes))
        _ = try await remote.objects(book)
        _ = store.requests()
        try await remote.put([])
        try await remote.put(Array(small[1...2]))
        XCTAssertEqual(store.requests(), ["batch 2"])
        // One is there already: the others still go up.
        try await remote.put(small)
        XCTAssertEqual(store.requests().count, 6)
        let listed = await remote.lists(small[4].key)
        XCTAssertTrue(listed, "noted in the key index")
        // One that fills a request leaves the small ones together.
        let large = Data(count: MemoryStore.batchLimit), more = try ["a", "b", "c"].map { SyncRemote.SmallBlob(try content($0), data($0)) }
        try await remote.put(more + [.init(try .content(book, digest: SyncDigest.of(large)), large)])
        XCTAssertEqual(store.requests(), ["batch 4", "batch 2", "batch 2", "batch 1", "batch 1"])
        await assertThrows(.damaged(key: try! content("x").key)) { try await remote.put([.init(try content("fine"), data("fine")), .init(try content("x"), data("y"))]) }
        XCTAssertEqual(store.requests(), [])
        // Where the store has no batches, one by one.
        let plain = WatchedStore(MemoryStore())
        try await SyncRemote(plain).put(small)
        XCTAssertEqual(plain.requests().count, 5)
    }

    func testCopiesAndDeletionsOfBlobs() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), photo = try original("photo"), copies = store.features.contains(.copies)
            _ = try await remote.identity()
            try await remote.put(photo, .bytes(data("photo")))
            let isCopied = try await remote.copy(photo, toBook: other), isThere = try await remote.has(try photo.inBook(other)), isMissing = try await remote.copy(try original("none"), toBook: other)
            XCTAssertEqual([isCopied, isThere, isMissing], [copies, copies, false])
            // Clean Up never deletes content.
            await assertThrows(.notSweepable(key: try! content("text").key)) { try await remote.delete([photo, try content("text")]) }
            _ = try await remote.objects(book)
            try await remote.delete([photo])
            let has = try await remote.has(photo), lists = await remote.lists(photo), again = try await remote.put(photo, .bytes(data("photo")))
            XCTAssertFalse(has)
            XCTAssertFalse(lists)
            XCTAssertEqual(again, .created)
        }
        for key in ["remote.json", "books/\(book)/deleted.json", "books/\(book)/snapshots/\(UUID().uuidString).json", "books/x/content/\(SyncDigest.of(Data()))", "books/\(book)/originals/\(SyncDigest.of(Data()))",
                    "books/\(book)/originals/\(SyncDigest.of(Data())).JPG", "books/\(book)/content/\(SyncDigest.of(Data()))/x", "books/\(book)/content/\(SyncDigest.of(Data()).uppercased())"] { XCTAssertNil(BlobKey(key), key) }
        XCTAssertThrowsError(try BlobKey.original(book, digest: SyncDigest.of(Data()), ext: "/../x"))
    }

    // MARK: Books

    func testBooksAndWhatTheyTakeUp() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store)
            let nothing = try await remote.usage(book)
            XCTAssertEqual(nothing, .init(bytes: 0, originals: 0, previews: 0, covers: 0))
            try await remote.put(commit(book, title: "Earlier"), state: data("state"))
            try await remote.put(commit(other, title: "Later", at: "2026-12-01T10:00:00.000Z"), state: data("state"))
            try await remote.put(try original("photo"), .bytes(data("photo")))
            let library = try await remote.library(), usage = try await remote.usage(book), all = try await remote.objects(book, full: true)
            XCTAssertEqual(library.map(\.title), ["Later", "Earlier"])
            XCTAssertEqual(usage.originals, 5)
            XCTAssertEqual(usage.bytes, all.reduce(0) { $0 + $1.size })
            let originals = try await remote.objects(book, in: .originals)
            XCTAssertEqual(originals.map(\.key), [try original("photo").key])
        }
    }

    func testADeletedBookLeavesItsTombstone() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store), another = SyncRemote(store)
            try await remote.put(commit(book), state: data("state"))
            try await remote.put(commit(other), state: data("state"))
            let none = try await remote.tombstone(book)
            XCTAssertNil(none)
            let tombstone = try await remote.deleteBook(book, now: Date(timeIntervalSince1970: 1_795_428_000.25))
            XCTAssertEqual(tombstone, BookTombstone(bookID: book, deletedAt: "2026-11-23T10:00:00.250Z"))
            let (objects, commits, found, marker) = (try await remote.objects(book), try await remote.commits(book), try await another.tombstone(book), try await another.deletionMarker(book))
            XCTAssertEqual(objects.map(\.key), [try RemoteKey.tombstone(book)])
            XCTAssertEqual(commits, [])
            XCTAssertEqual([found, marker], [tombstone, tombstone])
            // The remote that deleted it stores nothing more for it.
            await assertThrows(.bookDeleted) { try await remote.put(commit(book)) }
            await assertThrows(.bookDeleted) { try await remote.put(try content("text"), .bytes(data("text"))) }
            await assertThrows(.bookDeleted) { try await remote.copy(try original("photo", in: other), toBook: book) }
            // Another Mac that had not seen it does not bring the book back, and what it left can be removed.
            try await another.put(commit(book, title: "Back", state: "back"), state: data("back"))
            let library = try await another.library()
            XCTAssertEqual(library.map(\.book), [.init(bookID: other, state: .synced), .init(bookID: book, state: .deleted(tombstone))])
            let remains = try await another.deleteRemains(book), left = try await another.objects(book)
            XCTAssertEqual(remains.objects, 2)
            XCTAssertEqual(left.map(\.key), [try RemoteKey.tombstone(book)])
            await assertThrows(.notDeleted) { try await another.deleteRemains(other) }
            // Deleting again keeps the first tombstone.
            let again = try await another.deleteBook(book)
            XCTAssertEqual(again, tombstone)
            // One of a newer version.
            for key in [try RemoteKey.tombstone(book), try RemoteKey.deletedMarker(book)] { try await replace(store, key, #"{"version":2}"#) }
            await assertThrows(.newerFormat) { try await another.tombstone(book, .fresh) }
            let books = try await another.books()
            XCTAssertEqual(books, [.init(bookID: book, state: .newer), .init(bookID: other, state: .synced)])
        }
    }

    func testADeletionThatStopsIsFinishedByDeletingAgain() async throws {
        try await overEachStore { store in
            let remote = SyncRemote(store)
            try await remote.put(commit(book), state: data("state"))
            _ = store.requests()
            // It fails at each of its requests in turn; the marker is the first.
            var failing = 0, isDone = false
            while !isDone {
                let count = Locked(0), at = failing
                store.step = { moment, _ in if moment == .before, count.change({ $0 += 1; return $0 }) == at + 1 { throw SyncStoreError(.offline) } }
                do { try await SyncRemote(store).deleteBook(book); isDone = true } catch let error as SyncRemoteError { XCTAssertEqual(error, .deletionFailed(started: at > 0, reason: "This Mac is offline.")) }
                store.step = { _, _ in }
                let reader = SyncRemote(store), commits = try await reader.commits(book), marker = try await reader.deletionMarker(book), tombstone = try await reader.tombstone(book, .fresh)
                XCTAssertEqual(marker == nil, at == 0 && !isDone)
                XCTAssertTrue(commits.isEmpty || tombstone == nil, "the commits go before the tombstone")
                failing += 1
            }
            XCTAssertGreaterThan(failing, 6)
            let objects = try await remote.objects(book)
            XCTAssertEqual(objects.map(\.key), [try RemoteKey.tombstone(book)])
        }
    }

    // MARK: The key index

    func testASyncAsksOnlyForWhatChanged() async throws {
        let store = WatchedStore(MemoryStore(.likeCloudKit)), cache = MemoryRemoteCache(), remote = SyncRemote(store, cache: cache), first = commit(book), second = commit(book, [first.commitID])
        let identity = try await remote.identity()
        try await remote.put(first, state: data("state"))
        try await assertCommits(remote, [first])
        _ = store.requests()
        // Nothing changed: one request, and none for the tombstone once it is known that there is none.
        try await assertCommits(remote, [first])
        _ = try await remote.tombstone(book)
        XCTAssertEqual(store.requests(), ["changes", "get " + (try RemoteKey.tombstone(book))])
        try await assertCommits(remote, [first])
        _ = try await remote.tombstone(book)
        XCTAssertEqual(store.requests(), ["changes"])
        // What the index has needs no request; what it lacks may have come since.
        let has = try await remote.has(try content("state")), hasNot = try await remote.has(try content("none"))
        XCTAssertEqual([has, hasNot], [true, false])
        XCTAssertEqual(store.requests(), ["head " + (try content("none").key)])
        // Another Mac pushes: the tombstone is asked for again.
        try await SyncRemote(store).put(second)
        _ = store.requests()
        try await assertCommits(remote, [first, second])
        _ = try await remote.tombstone(book)
        XCTAssertEqual(store.requests(), ["changes", "get " + (try RemoteKey.commit(book, second.commitID)), "get " + (try RemoteKey.tombstone(book))])
        // A remote made later begins with the kept index.
        let kept = await cache.keyIndex(remote: identity, book: book)
        XCTAssertEqual(kept?.entries.count, 3)
        try await assertCommits(SyncRemote(store, cache: cache), [first, second])
        XCTAssertEqual(store.requests(), ["get remote.json", "changes"])
    }

    func testAnExpiredTokenAndAnEmptiedAccount() async throws {
        let memory = MemoryStore(.likeCloudKit), store = WatchedStore(memory), cache = MemoryRemoteCache(), remote = SyncRemote(store, cache: cache), first = commit(book), second = commit(book, [first.commitID])
        let identity = try await remote.identity()
        try await remote.put(first)
        try await assertCommits(remote, [first])
        await memory.expireTokens()
        try await SyncRemote(store).put(second)
        _ = store.requests()
        try await assertCommits(remote, [first, second])
        XCTAssertEqual(store.requests().prefix(2), ["changes", "all"])
        // The user deleted everything in System Settings.
        await memory.removeAll()
        try await assertCommits(remote, [])
        let kept = await cache.keyIndex(remote: identity, book: book), next = try await remote.identity(), forgotten = await remote.lists(try content("state"))
        XCTAssertNil(kept)
        XCTAssertNotEqual(next, identity)
        XCTAssertFalse(forgotten)
    }

    /// The feed answers about the book as it was before it was deleted here.
    func testAnAnswerFromBeforeADeletionDoesNotBringTheIndexBack() async throws {
        let store = WatchedStore(MemoryStore(.likeCloudKit)), remote = SyncRemote(store), book = book, isFirst = Locked(true)
        _ = try await remote.identity()
        try await remote.put(commit(book), state: data("state"))
        _ = try await remote.commits(book)
        store.step = { moment, request in
            if moment == .after, request == "changes", isFirst.change({ let was = $0; $0 = false; return was }) { try await remote.deleteBook(book) }
        }
        let commits = try await remote.commits(book), lists = await remote.lists(try content("state"))
        XCTAssertEqual(commits, [])
        XCTAssertFalse(lists)
    }

    func testTurnsAreTakenInOrderAndGivenUpWhenCancelled() async throws {
        let turns = Turns(), order = Locked<[Int]>([])
        try await turns.wait(for: "a")
        try await turns.wait(for: "b")
        var tasks: [Task<Void, Error>] = []
        for number in 0..<3 {
            tasks.append(Task { try await turns.wait(for: "a"); order.change { $0.append(number) }; turns.end("a") })
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        tasks[1].cancel()
        do { try await tasks[1].value; XCTFail("had its turn") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(order.value, [])
        turns.end("a")
        try await tasks[0].value
        try await tasks[2].value
        XCTAssertEqual(order.value, [0, 2])
        try await turns.wait(for: "a")
    }

    // MARK: Boundaries

    func testTheTargetIsFreeOfTheMacAndOfCloudKit() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Sync").standardizedFileURL
        /// What each file of a folder imports.
        func imports(in folder: URL) throws -> [String: [String]] {
            var found: [String: [String]] = [:]
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
                let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
                found[file.lastPathComponent] = lines.filter { $0.contains("import ") && !$0.hasPrefix("//") && !$0.hasPrefix(" ") }
            }
            return found
        }
        let sync = try imports(in: sources)
        XCTAssertGreaterThan(sync.count, 5)
        for (file, imports) in sync {
            XCTAssertTrue(imports.allSatisfy { ["import Foundation", "import CryptoKit", "import ImageFlowBookCore"].contains($0) }, "\(file): \(imports)")
        }
        // The engine is about an open book, so it knows that and its rules.
        for (file, imports) in try imports(in: sources.appendingPathComponent("Engine")) {
            let allowed = ["import Foundation", "import ImageFlowBook", "import ImageFlowBookCore", "import ImageFlowBookRules"]
            XCTAssertTrue(imports.allSatisfy(allowed.contains), "\(file): \(imports)")
        }
        // The iCloud store is a target of its own, in which one file meets CloudKit.
        let cloudKit = try imports(in: sources.appendingPathComponent("CloudKit")).filter { $0.value.contains { $0.contains("CloudKit") } }
        XCTAssertEqual(cloudKit.map(\.key), ["SystemCloudKitDatabase.swift"])
    }
}
