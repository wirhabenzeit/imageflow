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
    /// The real one takes over half a second for each in one zone, however many are sent at once.
    override var many: Int { TestStorage.isReal ? 24 : 120 }
    override var mayLandWhenCancelled: Bool { true }
    override var cancelled: (rounds: Int, step: UInt64) { TestStorage.isReal ? (3, 300_000_000) : super.cancelled }
    override func makeStore() throws -> any SyncStore { TestStorage.iCloud().connect() }
}

final class CloudKitSyncStoreTests: XCTestCase {
    private func bytes(_ text: String) -> StoreSource { .bytes(Data(text.utf8)) }
    private func large(_ extra: Int = 1) -> Data { Data(repeating: 0x78, count: CloudKitSyncStore.inlineLimit + extra) }
    private func key(_ rest: String, _ book: String = book) -> String { "books/\(book)/\(rest)" }
    private func listed(_ store: CloudKitSyncStore, _ prefix: String = "") async throws -> [String] { try await store.list(prefix).map(\.key) }

    // MARK: The layout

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
        // As the real CloudKit said it (mac/checks/icloud.mjs).
        let large = CloudKitFailure("limitExceeded", "Error saving record <CKRecordID: 0x75d0ad5f60; recordName=content/a, zoneID=\(book):__defaultOwner__> to server: record too large")
        XCTAssertEqual(large.storeError.message, "iCloud reported an error. Error saving record to server: record too large (limitExceeded)")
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

    /// The real CloudKit says nothing of a record that is not there. Should it say so again, that is no error either.
    func testARecordThatIsNotThereIsNoErrorToDelete() async throws {
        let (fake, store) = makeCloudKit(), names = ["content/one", "content/two", "content/three"]
        for name in names { try await store.putIfAbsent(key(name), bytes(name)) }
        await fake.fail(.delete, "unknownItem", name: "content/one")
        try await store.delete([key("content/one"), key("content/two")])
        let left = try await listed(store)
        XCTAssertEqual(left, [key("content/one"), key("content/three")], "the others are deleted")
        await fake.fail(.delete, "permissionFailure", name: "content/three")
        await assertThrows(.failed(code: "permissionFailure")) { try await store.delete([self.key("content/three")]) }
    }

    /// How mac/checks/icloud.mjs cleans up.
    func testCleaningUpWaitsAndGoesOnAfterAFailure() async throws {
        let fake = FakeCloudKit(), waits = Locked<[TimeInterval]>([])
        for zone in ["a", "b", "c"] { try await fake.saveZone(zone) }
        await fake.fail(.deleteZone, "zoneBusy", retryAfter: 7)
        await fake.fail(.deleteZone, "permissionFailure")
        let failures = await Patiently.each(["a", "b", "c"], wait: { seconds in waits.change { $0.append(seconds) } }) { try await fake.deleteZone($0) }
        XCTAssertEqual(waits.value, [7])
        XCTAssertEqual(failures.map(\.name), ["a"], "it was tried again, and failed for another reason")
        let left = await fake.database.keys.sorted()
        XCTAssertEqual(left, ["a"])
        await fake.fail(.deleteZone, "requestRateLimited", times: 6, retryAfter: 3600)
        let still = await Patiently.each(["a"], wait: { seconds in waits.change { $0.append(seconds) } }) { try await fake.deleteZone($0) }
        XCTAssertEqual(still.map(\.failure.code), ["requestRateLimited"])
        XCTAssertEqual(waits.value, [7, 60, 60, 60, 60, 60])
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
        let download = Task { [key = key("originals/there.jpg")] in try await store.download(key, to: target) }
        do { _ = try await download.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let upload = Task { [key = key("originals/new.jpg")] in try await store.putIfAbsent(key, .file(file)) }
        do { _ = try await upload.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(seen.value.map(\.count), [3, 3], "there was a file in the middle of each")
        XCTAssertEqual(try files(in: folder), ["download.jpg", "original.jpg"])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "before")
        await fake.configure { $0.onTransfer = nil }
        let head = try await store.head(key("originals/new.jpg"))
        XCTAssertNil(head)
    }

    /// Seen with the real iCloud (mac/checks/icloud.mjs): the upload was over when it was cancelled, and CloudKit says that it was cancelled.
    func testAnUploadThatIsCancelledAtItsEndMayBeThere() async throws {
        let (fake, store) = makeCloudKit(), folder = try scratch(), file = folder.appendingPathComponent("original.jpg")
        try large().write(to: file)
        await fake.configure { $0.onStored = { withUnsafeCurrentTask { $0?.cancel() } } }
        let upload = Task { [key = key("originals/a.jpg")] in try await store.putIfAbsent(key, .file(file)) }
        do { _ = try await upload.value; XCTFail("not cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await fake.configure { $0.onStored = nil }
        let (kept, again) = (try await store.get(key("originals/a.jpg")), try await store.putIfAbsent(key("originals/a.jpg"), .file(file)))
        XCTAssertEqual(kept, large())
        XCTAssertEqual(again, .existed)
        XCTAssertEqual(try files(in: folder), ["original.jpg"])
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
