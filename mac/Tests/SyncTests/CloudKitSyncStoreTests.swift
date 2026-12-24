import XCTest
@testable import ImageFlowSync
@testable import ImageFlowSyncCloudKit

private let book = "0f8fad5b-d9cb-469f-a165-70867728950e", other = "7c9e6679-7425-40de-944b-e07fc1f90ae7"

/// The store over a fake of CloudKit, which waits for nothing. Nothing here touches CloudKit's containers: a process without the entitlements would end.
private func makeCloudKit(pageSize: Int = 25, _ change: (inout CloudKitSyncStore.Options) -> Void = { _ in }) -> (fake: FakeCloudKit, store: CloudKitSyncStore) {
    let fake = FakeCloudKit(pageSize: pageSize)
    var options = CloudKitSyncStore.Options()
    options.backoff = { _ in 0 }
    change(&options)
    return (fake, CloudKitSyncStore(fake, options: options))
}

final class CloudKitConformanceTests: StoreConformance {
    override var many: Int { 120 }
    override func makeStore() throws -> any SyncStore { makeCloudKit().store }
}

final class CloudKitSyncStoreTests: XCTestCase {
    private func bytes(_ text: String) -> StoreSource { .bytes(Data(text.utf8)) }
    private func large(_ extra: Int = 1) -> Data { Data(repeating: 0x78, count: CloudKitSyncStore.inlineLimit + extra) }
    private func key(_ rest: String, _ book: String = book) -> String { "books/\(book)/\(rest)" }
    private func listed(_ store: CloudKitSyncStore, _ prefix: String = "") async throws -> [String] { try await store.list(prefix).map(\.key) }

    // MARK: The layout

    func testKeysHaveAPlace() throws {
        func place(_ zone: String, _ name: String) -> CloudKitSyncStore.Place { CloudKitSyncStore.Place(zone: zone, name: name) }
        let store = makeCloudKit().store, named = makeCloudKit { $0.namespace = "test-1-" }.store
        XCTAssertEqual(try store.locate(key("originals/abc.jpg")), place(book, "originals/abc.jpg"))
        XCTAssertEqual(try store.locate(key("deleted.json")), place("index", key("deleted.json")))
        XCTAssertEqual(try store.locate("remote.json"), place("index", "remote.json"))
        XCTAssertEqual(try named.locate(key("content/x")), place("test-1-" + book, "content/x"))
        XCTAssertEqual(try named.locate("remote.json"), place("test-1-index", "remote.json"))
    }

    private struct Layout: Decodable {
        struct Put: Decodable { let key: String, size: Int, from: String }
        struct Object: Decodable { let key: String, size: Int }
        struct Record: Decodable, Equatable { let zone: String, name: String, size: Int, sha256: String, field: String }
        struct Case: Decodable { let namespace: String, zones: [String], records: [Record] }
        let puts: [Put], batch: [Object], deletes: [String], cases: [Case], refused: [String]
    }
    /// The same calls as in Fixtures/make-cloudkit.mjs, whose answer is what the Electron app's store wrote.
    func testRecordsAreThoseThatElectronWrites() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/cloudkit.json")
        let layout = try JSONDecoder().decode(Layout.self, from: Data(contentsOf: file)), source = try scratch().appendingPathComponent("source")
        XCTAssertEqual(layout.cases.count, 2)
        for expected in layout.cases {
            let (fake, store) = makeCloudKit { $0.namespace = expected.namespace }
            for put in layout.puts {
                let content = Data(repeating: 0x78, count: put.size)
                try content.write(to: source)
                try await store.putIfAbsent(put.key, put.from == "file" ? .file(source) : .bytes(content))
            }
            let batch = try await store.putAllIfAbsent(layout.batch.map { StoreBatchObject(key: $0.key, bytes: Data(repeating: 0x78, count: $0.size)) })
            XCTAssertEqual(batch, .created)
            try await store.delete(layout.deletes)
            var records: [Layout.Record] = []
            let zones = await fake.database
            for (zone, content) in zones {
                for stored in content.records.values {
                    var field = "data"
                    if case .asset = stored.record.value { field = "asset" }
                    XCTAssertEqual(SyncDigest.of(stored.bytes), stored.record.sha256)
                    records.append(Layout.Record(zone: zone, name: stored.record.name, size: stored.record.size, sha256: stored.record.sha256, field: field))
                }
            }
            records.sort { StoreKey.precedes($0.zone + " " + $0.name, $1.zone + " " + $1.name) }
            XCTAssertEqual(zones.keys.sorted(by: StoreKey.precedes), expected.zones)
            XCTAssertEqual(records, expected.records)
        }
        for key in layout.refused { await assertThrows(.invalidKey, key) { try await makeCloudKit().store.get(key) } }
    }

    func testDeletingABookRemovesItsZoneAndKeepsItsTombstone() async throws {
        let (fake, store) = makeCloudKit(), remote = SyncRemote(store)
        for book in [book, other] { try await store.putIfAbsent(key("content/one", book), bytes("1")) }
        try await remote.deleteBook(book)
        let zones = await fake.database.keys.sorted()
        XCTAssertEqual(zones, [other, "index"])
        _ = await fake.takeCalls()
        let prefixes = try await store.listPrefixes("books/"), calls = await fake.takeCalls()
        XCTAssertEqual(prefixes, ["books/\(book)/", "books/\(other)/"])
        XCTAssertEqual(calls, [.zones, .changes], "no book is listed")
        let books = try await remote.books()
        XCTAssertEqual(books.map { $0.state == .synced }, [false, true])
    }

    // MARK: Errors

    func testEachErrorHasItsKind() async throws {
        let expected: [(code: String, kind: SyncStoreError.Kind, isAccess: Bool)] = [
            ("networkUnavailable", .offline, true), ("networkFailure", .offline, true),
            ("serviceUnavailable", .unavailable, true), ("requestRateLimited", .unavailable, true), ("zoneBusy", .unavailable, true),
            ("accountTemporarilyUnavailable", .unavailable, true), ("missingEntitlement", .unavailable, true), ("badContainer", .unavailable, true),
            ("notAuthenticated", .signIn, true), ("quotaExceeded", .full, false),
            ("limitExceeded", .failed(code: "limitExceeded"), false), ("permissionFailure", .failed(code: "permissionFailure"), false),
            ("operationCancelled", .failed(code: "operationCancelled"), false), ("NSURLErrorDomain:-1", .failed(code: "NSURLErrorDomain:-1"), false),
        ]
        let (fake, store) = makeCloudKit()
        for (code, kind, isAccess) in expected {
            await fake.fail(.fetch, code, times: 5)
            await assertThrows(kind, code) { try await store.get("remote.json") }
            await fake.recover()
            await fake.fail(.create, code, times: 5)
            await assertThrows(kind, code) { try await store.putIfAbsent("remote.json", self.bytes("{}")) }
            await fake.recover()
            XCTAssertEqual(SyncStoreError(kind).isAccess, isAccess, code)
        }
        XCTAssertEqual(CloudKitFailure("somethingNew", "Details.").storeError.message, "iCloud reported an error. Details. (somethingNew)")
        XCTAssertEqual(CloudKitFailure("zoneBusy", retryAfter: 7).storeError.retryAfter, 7)
        for wrong in [-1, Double.nan, .infinity] { XCTAssertNil(CloudKitFailure("zoneBusy", retryAfter: wrong).retryAfter) }
        try await store.checkAccount()
        for (status, kind) in [(CloudKitAccountStatus.noAccount, SyncStoreError.Kind.signIn), (.restricted, .unavailable), (.temporarilyUnavailable, .unavailable), (.couldNotDetermine, .unavailable)] {
            await fake.configure { $0.status = status }
            await assertThrows(kind, status.rawValue) { try await store.checkAccount() }
        }
        await fake.configure { $0.status = .noAccount }
        await assertThrows(.signIn) { try await store.list("") }
    }

    func testWhatCloudKitAsksToRetryIsRetriedAfterTheTimeItNames() async throws {
        let waits = Locked<[TimeInterval]>([])
        let (fake, store) = makeCloudKit { options in
            options.backoff = { TimeInterval(100 * $0) / 10 }
            options.wait = { seconds in waits.change { $0.append(seconds) } }
        }
        func taken() -> [TimeInterval] { waits.change { let all = $0; $0 = []; return all } }
        await fake.fail(.create, "requestRateLimited", times: 2, retryAfter: 3)
        let put = try await store.putIfAbsent("remote.json", bytes("{}"))
        XCTAssertEqual(put, .created)
        XCTAssertEqual(taken(), [3, 3])
        await fake.fail(.fetch, "zoneBusy", times: 2)
        _ = try await store.get("remote.json")
        XCTAssertEqual(taken(), [10, 20], "no time named")
        await fake.fail(.fetch, "networkUnavailable", retryAfter: 3)
        await assertThrows(.offline) { try await store.get("remote.json") }
        XCTAssertEqual(taken(), [], "offline at once")
        _ = await fake.takeCalls()
        await fake.fail(.fetch, "serviceUnavailable", times: 10, retryAfter: 0)
        await assertThrows(.unavailable) { try await store.head("remote.json") }
        let tries = await fake.takeCalls().count
        XCTAssertEqual(tries, 5)
        await fake.recover()
        _ = taken()
        // An hour is for the caller to wait.
        await fake.fail(.fetch, "requestRateLimited", retryAfter: 3600)
        do { _ = try await store.head("remote.json"); XCTFail("waited") } catch { XCTAssertEqual((error as? SyncStoreError)?.retryAfter, 3600) }
        XCTAssertEqual(taken(), [])
    }

    func testAWaitEndsWhenTheTaskIsCancelled() async throws {
        let (fake, store) = makeCloudKit { $0.backoff = { _ in 50 } }
        await fake.fail(.fetch, "zoneBusy")
        let task = Task { try await store.get("remote.json") }
        try await Task.sleep(nanoseconds: 20_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testAFullStoreAndAnAssetTooLargeStoreNothing() async throws {
        let (fake, store) = makeCloudKit(), folder = try scratch(), file = folder.appendingPathComponent("big.jpg")
        try large().write(to: file)
        await fake.configure { $0.quota = 1000 }
        await assertThrows(.full) { try await store.putIfAbsent(self.key("originals/big.jpg"), .file(file)) }
        await fake.configure { ($0.quota, $0.assetLimit) = (.max, 1000) }
        await assertThrows(.failed(code: "limitExceeded")) { try await store.putIfAbsent(self.key("originals/big.jpg"), .file(file)) }
        let keys = try await listed(store)
        XCTAssertEqual(keys, [])
        XCTAssertEqual(try files(in: folder), ["big.jpg"], "no clone stays")
    }

    func testABatchFailsAsAWholeForTheReasonOfOneRecord() async throws {
        let (fake, store) = makeCloudKit()
        let batch = ["a", "b", "c"].map { StoreBatchObject(key: key("content/" + $0), bytes: Data($0.utf8)) }
        await fake.fail(.create, "quotaExceeded", name: "content/b")
        await assertThrows(.full) { try await store.putAllIfAbsent(batch) }
        let nothing = try await listed(store)
        XCTAssertEqual(nothing, [])
        await fake.fail(.create, "zoneBusy", name: "content/c")
        let put = try await store.putAllIfAbsent(batch)
        XCTAssertEqual(put, .created, "sent again for a record that asks for it")
        // Sizes that do not fit are not sent.
        _ = await fake.takeCalls()
        let one = StoreBatchObject(key: key("content/d"), bytes: Data(count: CloudKitSyncStore.inlineLimit)), two = StoreBatchObject(key: key("content/e"), bytes: one.bytes)
        let isDeclined = try await store.putAllIfAbsent([one, two]), isTooLarge = try await store.putAllIfAbsent([StoreBatchObject(key: one.key, bytes: large())]), isEmpty = try await store.putAllIfAbsent([])
        XCTAssertEqual([isDeclined, isTooLarge, isEmpty], [.declined, .declined, .declined])
        let calls = await fake.takeCalls()
        XCTAssertEqual(calls, [])
    }

    func testDeletingGoesInPartsAndSaysWhatFailed() async throws {
        let (fake, store) = makeCloudKit(pageSize: 200), keys = (0..<450).map { key("content/\($0)") }
        for start in stride(from: 0, to: keys.count, by: 50) { _ = try await store.putAllIfAbsent(keys[start..<(start + 50)].map { StoreBatchObject(key: $0, bytes: Data()) }) }
        await fake.fail(.delete, "permissionFailure", name: "content/449")
        _ = await fake.takeCalls()
        await assertThrows(.failed(code: "permissionFailure")) { try await store.delete(keys + [keys[0]]) }
        let left = try await listed(store), calls = await fake.takeCalls().filter { $0 == .delete }.count
        XCTAssertEqual(left, [keys[449]])
        XCTAssertEqual(calls, 2)
        // The reply of a deletion is lost, and what is gone by then is no error.
        await fake.fail(.delete, "networkFailure", afterwards: true)
        try await store.delete(keys)
        let zones = await fake.database
        XCTAssertNil(zones[book])
    }

    // MARK: A lost reply

    func testAPutWhoseReplyWasLostIsASuccess() async throws {
        let (fake, store) = makeCloudKit()
        await fake.fail(.create, "networkFailure", afterwards: true)
        let put = try await store.putIfAbsent("remote.json", bytes("mine"))
        XCTAssertEqual(put, .created, "what is there are the bytes that were sent")
        await fake.fail(.create, "networkFailure", afterwards: true)
        let batch = try await store.putAllIfAbsent([StoreBatchObject(key: key("content/a"), bytes: Data("a".utf8)), StoreBatchObject(key: key("content/b"), bytes: Data("b".utf8))])
        XCTAssertEqual(batch, .created)
        // Another Mac's object, found after an attempt that failed.
        await fake.fail(.create, "networkFailure")
        let late = try await store.putIfAbsent("remote.json", bytes("other"))
        XCTAssertEqual(late, .existed)
        // Without a failure nothing more is asked, also when the bytes are the same.
        _ = await fake.takeCalls()
        let again = try await store.putIfAbsent("remote.json", bytes("mine")), calls = await fake.takeCalls()
        XCTAssertEqual(again, .existed)
        XCTAssertEqual(calls, [.create])
    }

    /// Every attempt's reply is lost, so the call fails; the same commit sent again is a success.
    func testACommitWhoseRepliesWereAllLostCanBeSentAgain() async throws {
        let (fake, store) = makeCloudKit(), remote = SyncRemote(store), sent = commit(book)
        await fake.fail(.create, "networkFailure", afterwards: true)
        await fake.fail(.create, "networkFailure", times: 4)
        await assertThrows(.offline) { try await remote.put(sent, state: Data("state".utf8)) }
        try await remote.put(sent, state: Data("state".utf8))
        let tips = try await remote.tips(book)
        XCTAssertEqual(tips, [sent])
    }

    // MARK: Zones

    func testAZoneThatWasDeletedReadsAsEmptyAndIsMadeAgain() async throws {
        let (fake, store) = makeCloudKit()
        try await store.putIfAbsent(key("content/one"), bytes("1"))
        await fake.remove(book)
        let put = try await store.putIfAbsent(key("content/two"), bytes("2"))
        XCTAssertEqual(put, .created)
        try await store.putIfAbsent("remote.json", bytes("{}"))
        // System Settings → iCloud → Manage Storage.
        await fake.userDeletesAll()
        let (identity, info, isThere) = (try await store.get("remote.json"), try await store.head(key("content/two")), try await store.download(key("content/two"), to: try scratch().appendingPathComponent("no")))
        XCTAssertNil(identity)
        XCTAssertNil(info)
        XCTAssertFalse(isThere)
        let (keys, books, changes) = (try await listed(store), try await store.listPrefixes("books/"), try await store.changes(book: book, since: nil))
        XCTAssertEqual(keys, [])
        XCTAssertEqual(books, [])
        XCTAssertNil(changes)
        try await store.delete([key("content/two")])
        try await store.putIfAbsent("remote.json", bytes("new"))
        await fake.userDeletes(book)
        let batch = try await store.putAllIfAbsent([StoreBatchObject(key: key("content/three"), bytes: Data("3".utf8))])
        XCTAssertEqual(batch, .created)
        let now = try await listed(store)
        XCTAssertEqual(now, [key("content/three"), "remote.json"])
    }

    // MARK: The change feed

    func testAnExpiredTokenIsForTheCallerAndAListingBeginsAgain() async throws {
        let (fake, store) = makeCloudKit(pageSize: 4), remote = SyncRemote(store), first = commit(book)
        _ = try await remote.identity()
        try await remote.put(first, state: Data("state".utf8))
        _ = try await remote.commits(book)
        let feed = try await store.changes(book: book, since: nil), token = try XCTUnwrap(feed?.token)
        await fake.expireTokens()
        await assertThrows(.changeTokenExpired) { try await store.changes(book: book, since: token) }
        await assertThrows(.changeTokenExpired) { try await store.changes(book: book, since: Data("no token".utf8)) }
        let second = commit(book, [first.commitID])
        try await SyncRemote(store).put(second, state: Data("state".utf8))
        let tips = try await remote.tips(book)
        XCTAssertEqual(tips, [second], "the remote lists the book again")
        // Between two pages of one listing.
        for number in 0..<10 { try await store.putIfAbsent(key("content/\(number)"), bytes("x")) }
        let pages = Locked(0)
        await fake.configure { $0.onCall = { fake, operation in if operation == .changes, pages.change({ $0 += 1; return $0 }) == 2 { await fake.expireTokens() } } }
        let keys = try await listed(store, key("content/"))
        XCTAssertEqual(keys.count, 11)
    }

    func testWhatChangesBetweenThePagesIsListedAsItIsAtTheEnd() async throws {
        let (fake, store) = makeCloudKit(pageSize: 4), writer = CloudKitSyncStore(fake), pages = Locked(0)
        for number in 0..<10 { try await store.putIfAbsent(key("content/\(number)"), bytes("x")) }
        let (gone, renewed, added) = (key("content/0"), key("content/1"), key("content/new"))
        await fake.configure { fake in
            fake.onCall = { _, operation in
                guard operation == .changes, pages.change({ $0 += 1; return $0 }) == 2 else { return }
                try? await writer.delete([gone, renewed])
                _ = try? await writer.putIfAbsent(renewed, .bytes(Data("longer".utf8)))
                _ = try? await writer.putIfAbsent(added, .bytes(Data()))
            }
        }
        let feed = try await store.changes(book: book, since: nil), found = try XCTUnwrap(feed)
        XCTAssertEqual(found.changed.map(\.key), ([renewed, added] + (2..<10).map { key("content/\($0)") }).sorted())
        XCTAssertEqual(found.changed.first { $0.key == renewed }?.size, 6)
        XCTAssertEqual(found.deleted, [])
        let next = try await store.changes(book: book, since: found.token)
        XCTAssertEqual(next?.changed, [])
        await assertThrows(.invalidKey) { try await store.changes(book: "a b", since: nil) }
    }

    // MARK: The account

    func testAnotherAccountStopsACommit() async throws {
        let (fake, store) = makeCloudKit(), user = try await store.userRecordID(), remote = SyncRemote(store, beforeCommit: store.accountCheck(for: user))
        let first = commit(book)
        try await remote.put(first, state: Data("state".utf8))
        var changes = store.accountChanges().makeAsyncIterator()
        fake.changeAccount()
        await changes.next()
        // The same one signed in again.
        try await remote.put(commit(book, [first.commitID]), state: Data("state".utf8))
        await fake.signIn("_user-two")
        await changes.next()
        await assertThrows(.accountChanged) { try await remote.put(commit(book, [first.commitID]), state: Data("state".utf8)) }
        let database = await fake.database
        XCTAssertTrue(database.isEmpty, "nothing is written for the other account")
        // The store itself goes on with the account there is, whose zones it does not have yet.
        let put = try await store.putIfAbsent("remote.json", bytes("{}"))
        XCTAssertEqual(put, .created)
    }

    func testSubscribing() async throws {
        let (fake, store) = makeCloudKit { $0.namespace = "test-1-" }
        XCTAssertTrue(store.features.contains(.notifications))
        try await store.subscribe()
        await fake.signIn("_user-two")
        try await store.subscribe()
        let saved = await fake.subscriptions
        XCTAssertEqual(saved, ["_user-one": ["test-1-books"], "_user-two": ["test-1-books"]])
        XCTAssertTrue(CloudKitSyncStore.isNotification(["aps": ["content-available": 1], "ck": ["cid": "iCloud.test"]]))
        XCTAssertFalse(CloudKitSyncStore.isNotification(["aps": ["alert": "ck"]]))
    }

    // MARK: Files

    func testACancelledTransferLeavesNoFile() async throws {
        let (fake, store) = makeCloudKit(), folder = try scratch(), file = folder.appendingPathComponent("original.jpg"), target = folder.appendingPathComponent("download.jpg")
        try large().write(to: file)
        try Data("before".utf8).write(to: target)
        try await store.putIfAbsent(key("originals/there.jpg"), .file(file))
        let seen = Locked<[[String]]>([])
        await fake.configure { fake in
            fake.onTransfer = { _ in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
                seen.change { $0.append(names) }
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let download = Task { try await store.download(self.key("originals/there.jpg"), to: target) }
        do { _ = try await download.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let upload = Task { try await store.putIfAbsent(self.key("originals/new.jpg"), .file(file)) }
        do { _ = try await upload.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(seen.value.map(\.count), [3, 3], "there was a file in the middle of each")
        XCTAssertEqual(try files(in: folder), ["download.jpg", "original.jpg"])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "before")
        await fake.configure { $0.onTransfer = nil }
        let head = try await store.head(key("originals/new.jpg"))
        XCTAssertNil(head)
    }

    func testADownloadIsCheckedAndTriedAgainFromTheStart() async throws {
        let (fake, store) = makeCloudKit(), folder = try scratch(), target = folder.appendingPathComponent("download.jpg")
        try await store.putIfAbsent(key("originals/a.jpg"), .bytes(large()))
        // Stopped half way, with part of the file there.
        await fake.fail(.fetch, "networkFailure", afterwards: true)
        let isThere = try await store.download(key("originals/a.jpg"), to: target)
        XCTAssertTrue(isThere)
        XCTAssertEqual(try Data(contentsOf: target), large())
        await fake.damage("originals/a.jpg", in: book)
        await assertThrows(.digestMismatch) { try await store.download(self.key("originals/a.jpg"), to: target) }
        XCTAssertEqual(try Data(contentsOf: target), large(), "the file that was there stays")
        XCTAssertEqual(try files(in: folder), ["download.jpg"])
    }

    func testWhatIsUploadedIsTheFileAsItWasAndIsNotSentTwice() async throws {
        let (fake, store) = makeCloudKit(), folder = try scratch(), file = folder.appendingPathComponent("original.jpg"), changed = Data("changed".utf8)
        try large().write(to: file)
        await fake.configure { $0.onTransfer = { _ in try? changed.write(to: file) } }
        let put = try await store.putIfAbsent(key("originals/a.jpg"), .file(file), sha256: SyncDigest.of(large()))
        XCTAssertEqual(put, .created)
        await fake.configure { $0.onTransfer = nil }
        let kept = try await store.get(key("originals/a.jpg"))
        XCTAssertEqual(kept, large())
        try large(5).write(to: file)
        _ = await fake.takeCalls()
        let again = try await store.putIfAbsent(key("originals/a.jpg"), .file(file)), calls = await fake.takeCalls()
        XCTAssertEqual(again, .existed)
        XCTAssertEqual(calls, [.fetch])
        await assertThrows(.failed(code: "errno \(ENOENT)")) { try await store.putIfAbsent(self.key("originals/b.jpg"), .file(folder.appendingPathComponent("missing"))) }
    }

    /// From a folder that cannot be written, and of a file that is locked in the Finder.
    func testAnOriginalThatCannotBeClonedInPlace() async throws {
        let store = makeCloudKit().store, folder = try scratch(), closed = folder.appendingPathComponent("closed"), locked = folder.appendingPathComponent("locked.jpg"), inside = closed.appendingPathComponent("a.jpg")
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        for file in [locked, inside] { try large().write(to: file) }
        chflags(locked.path, UInt32(UF_IMMUTABLE))
        chmod(closed.path, 0o555)
        defer { chflags(locked.path, 0); chmod(closed.path, 0o755) }
        for (name, file) in [("a", locked), ("b", inside)] {
            let put = try await store.putIfAbsent(key("originals/\(name).jpg"), .file(file))
            XCTAssertEqual(put, .created)
        }
        XCTAssertEqual(try files(in: folder), ["closed", "locked.jpg"])
        XCTAssertEqual(try files(in: closed), ["a.jpg"])
    }
}
