import XCTest
@testable import ImageFlowSync

/// What every sync store has to do: tests/sync-store-conformance.ts, test by test. A store runs it by a subclass that makes one:
///
///     final class CloudKitStoreTests: StoreConformance { override func makeStore() throws -> any SyncStore { … } }
class StoreConformance: XCTestCase {
    /// An empty store.
    func makeStore() throws -> any SyncStore { fatalError("A subclass makes the store.") }
    /// How many objects the test of a long listing stores: more than a page, for a store that lists in pages.
    var many: Int { 40 }

    override class var defaultTestSuite: XCTestSuite { self == StoreConformance.self ? XCTestSuite(name: "StoreConformance") : super.defaultTestSuite }

    private func bytes(_ text: String) -> StoreSource { .bytes(Data(text.utf8)) }
    private func keys(_ store: any SyncStore, _ prefix: String = "") async throws -> [String] { try await store.list(prefix).map(\.key) }
    private func text(_ store: any SyncStore, _ key: String) async throws -> String? { try await store.get(key).map { String(decoding: $0, as: UTF8.self) } }
    private func assertPut(_ store: any SyncStore, _ key: String, _ source: StoreSource, sha256: String? = nil, _ expected: StorePut, _ message: String = "", line: UInt = #line) async throws {
        let put = try await store.putIfAbsent(key, source, sha256: sha256)
        XCTAssertEqual(put, expected, message, line: line)
    }
    private func assertText(_ store: any SyncStore, _ key: String, _ expected: String?, _ message: String = "", line: UInt = #line) async throws {
        let found = try await text(store, key)
        XCTAssertEqual(found, expected, message, line: line)
    }
    private func assertKeys(_ store: any SyncStore, _ expected: [String], _ message: String = "", line: UInt = #line) async throws { try await assertKeys(store, "", expected, message, line: line) }
    private func assertKeys(_ store: any SyncStore, _ prefix: String, _ expected: [String], _ message: String = "", line: UInt = #line) async throws {
        let found = try await keys(store, prefix)
        XCTAssertEqual(found, expected, message, line: line)
    }
    private func assertPrefixes(_ store: any SyncStore, _ prefix: String, _ expected: [String], _ message: String = "", line: UInt = #line) async throws {
        let found = try await store.listPrefixes(prefix)
        XCTAssertEqual(found, expected, message, line: line)
    }

    func testPutIfAbsentStoresBytesAndFilesAndNeverReplaces() async throws {
        let store = try makeStore(), folder = try scratch()
        try await assertPut(store, "books/a/content/one", bytes("one"), .created)
        try await assertPut(store, "books/a/content/one", bytes("another"), .existed)
        try await assertText(store, "books/a/content/one", "one", "the first object stays")
        let file = folder.appendingPathComponent("source.bin")
        try Data("from a file".utf8).write(to: file)
        try await assertPut(store, "books/a/originals/two.jpg", .file(file), .created)
        // Written in place: a clone must not change with it.
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data("changed after the put".utf8))
        try handle.close()
        try await assertText(store, "books/a/originals/two.jpg", "from a file", "the object is a copy, not the file")
        try await assertPut(store, "books/a/originals/two.jpg", .file(file), .existed)
        try await assertText(store, "books/a/originals/two.jpg", "from a file")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "changed after the put", "the source file is left alone")
        // An empty object is an object.
        try await assertPut(store, "books/a/content/empty", .bytes(Data()), .created)
        try await assertText(store, "books/a/content/empty", "")
        let empty = try await store.head("books/a/content/empty")
        XCTAssertEqual(empty?.size, 0)
        let digest = SyncDigest.of(Data("hashed".utf8))
        try await assertPut(store, "books/a/content/" + digest, bytes("hashed"), sha256: digest, .created)
        try await assertText(store, "books/a/content/" + digest, "hashed")
    }

    func testSeveralWritersAtOnceKeepOneWholeObject() async throws {
        let store = try makeStore(), writers = (0..<8).map { Data("writer \($0) \(String(repeating: "x", count: 2000))".utf8) }
        let puts = try await withThrowingTaskGroup(of: StorePut.self) { group in
            for value in writers { group.addTask { try await store.putIfAbsent("remote.json", .bytes(value)) } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(puts.filter { $0 == .created }.count, 1, "one writer created it")
        let kept = try await store.get("remote.json")
        XCTAssertTrue(writers.contains(try XCTUnwrap(kept)), "and its object is there whole")
        try await assertKeys(store, ["remote.json"])
    }

    func testAMissingKeyIsAnswered() async throws {
        let store = try makeStore(), folder = try scratch(), nothing = folder.appendingPathComponent("nothing")
        func assertMissing(_ key: String) async throws {
            let (object, info, isThere) = (try await store.get(key), try await store.head(key), try await store.download(key, to: nothing))
            XCTAssertNil(object, key)
            XCTAssertNil(info, key)
            XCTAssertFalse(isThere, key)
        }
        try await assertMissing("books/a/content/missing")
        XCTAssertEqual(try files(in: folder), [], "no file and no temporary file")
        try await assertKeys(store, [])
        try await assertPrefixes(store, "", [])
        // A key under which other keys lie is not an object.
        try await store.putIfAbsent("books/a/content/one", bytes("one"))
        try await assertMissing("books/a")
        try await assertMissing("books/a/content")
    }

    func testDownloadWritesTheObjectWholeInPlaceOfAFile() async throws {
        let store = try makeStore(), folder = try scratch(), large = Data((0..<300_000).map { UInt8($0 % 251) })
        try await store.putIfAbsent("books/a/originals/large.jpg", .bytes(large))
        let destination = folder.appendingPathComponent("large.jpg")
        try Data("something else that was here".utf8).write(to: destination)
        let isThere = try await store.download("books/a/originals/large.jpg", to: destination)
        XCTAssertTrue(isThere)
        XCTAssertEqual(try Data(contentsOf: destination), large)
        XCTAssertEqual(try files(in: folder), ["large.jpg"], "no temporary file stays")
    }

    func testHeadAndListGiveSizesAndTheTimeOfTheLastChange() async throws {
        let store = try makeStore(), old = try scratch().appendingPathComponent("old.jpg")
        // The time of an object is when it was stored, not the age of the file it came from.
        try Data("old".utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 978_307_200)], ofItemAtPath: old.path)
        // Clocks of a store and this Mac differ a little; a time zone or unit mistake differs by far more.
        let isRecent = { (date: Date?) in date.map { abs($0.timeIntervalSinceNow) < 600 } ?? false }
        try await store.putIfAbsent("books/a/originals/old.jpg", .file(old))
        let stored = try await store.head("books/a/originals/old.jpg")
        XCTAssertTrue(isRecent(stored?.lastModified), "a stored file")
        if store.features.contains(.copies) {
            _ = try await store.copy("books/a/originals/old.jpg", to: "books/a/originals/old-copy.jpg")
            let copy = try await store.head("books/a/originals/old-copy.jpg")
            XCTAssertTrue(isRecent(copy?.lastModified), "a copy")
        }
        try await store.delete(["books/a/originals/old.jpg", "books/a/originals/old-copy.jpg"])
        for (key, value) in [("books/a/content/one", "1"), ("books/a/originals/two.jpg", "22"), ("books/ab/content/three", "333"), ("remote.json", "{}")] { try await store.putIfAbsent(key, bytes(value)) }
        let two = try await store.head("books/a/originals/two.jpg")
        XCTAssertEqual(two?.size, 2)
        XCTAssertTrue(isRecent(two?.lastModified))
        let all = try await store.list("")
        XCTAssertEqual(all.map { "\($0.key) \($0.size)" }, ["books/a/content/one 1", "books/a/originals/two.jpg 2", "books/ab/content/three 3", "remote.json 2"], "sorted by key")
        XCTAssertTrue(all.allSatisfy { isRecent($0.lastModified) })
        // A prefix is the start of a key, not a folder.
        try await assertKeys(store, "books/a/", ["books/a/content/one", "books/a/originals/two.jpg"])
        try await assertKeys(store, "books/a", ["books/a/content/one", "books/a/originals/two.jpg", "books/ab/content/three"])
        try await assertKeys(store, "books/a/originals/tw", ["books/a/originals/two.jpg"])
        try await assertKeys(store, "books/a/originals/two.jpg", ["books/a/originals/two.jpg"])
        try await assertKeys(store, "remote", ["remote.json"])
        try await assertKeys(store, "books/b/", [])
        try await assertKeys(store, "nothing/here/", [])
        // Putting again does not renew an object that was kept.
        try await store.putIfAbsent("books/a/content/one", bytes("other"))
        let one = try await store.head("books/a/content/one")
        XCTAssertEqual(one?.lastModified, all[0].lastModified)
    }

    func testListReturnsEveryObjectOfALargePrefix() async throws {
        let store = try makeStore(), wanted = (0..<many).map { "books/a/content/" + String(format: "%06d", $0) }
        for start in stride(from: 0, to: wanted.count, by: 16) {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for key in wanted[start..<min(start + 16, wanted.count)] { group.addTask { try await store.putIfAbsent(key, .bytes(Data(key.utf8))) } }
                try await group.waitForAll()
            }
        }
        try await store.putIfAbsent("books/b/content/other", bytes("other"))
        let listed = try await store.list("books/a/")
        XCTAssertEqual(listed.map(\.key), wanted)
        XCTAssertTrue(listed.allSatisfy { $0.size == $0.key.count })
        try await assertPrefixes(store, "books/", ["books/a/", "books/b/"])
    }

    func testListPrefixesGivesTheChildrenThatHoldAnObject() async throws {
        let store = try makeStore()
        for key in ["remote.json", "books/a/snapshots/one.json", "books/a/content/one", "books/ab/content/one", "books/b/deleted.json", "books/index"] { try await store.putIfAbsent(key, bytes("{}")) }
        try await assertPrefixes(store, "", ["books/"], "objects at the prefix itself are not prefixes")
        try await assertPrefixes(store, "books/", ["books/a/", "books/ab/", "books/b/"], "not their children")
        try await assertPrefixes(store, "books/a/", ["books/a/content/", "books/a/snapshots/"])
        try await assertPrefixes(store, "books/a", ["books/a/", "books/ab/"], "a prefix is the start of a key")
        try await assertPrefixes(store, "books/b/", [])
        try await assertPrefixes(store, "books/c/", [])
        // A prefix whose last object is deleted is gone.
        try await store.delete(["books/ab/content/one"])
        try await assertPrefixes(store, "books/", ["books/a/", "books/b/"])
    }

    func testCopyDuplicatesAnObjectInsideTheStore() async throws {
        let store = try makeStore()
        guard store.features.contains(.copies) else { throw XCTSkip("This store has no copy.") }
        try await store.putIfAbsent("books/a/originals/one.jpg", bytes("original"))
        let isCopied = try await store.copy("books/a/originals/one.jpg", to: "books/b/originals/one.jpg")
        XCTAssertTrue(isCopied)
        try await assertText(store, "books/b/originals/one.jpg", "original")
        try await assertText(store, "books/a/originals/one.jpg", "original", "the source stays")
        let isMissing = try await store.copy("books/a/originals/missing.jpg", to: "books/b/originals/missing.jpg")
        XCTAssertFalse(isMissing)
        try await assertKeys(store, ["books/a/originals/one.jpg", "books/b/originals/one.jpg"], "a missing source creates nothing")
        // Unlike a put, a copy replaces: callers copy content-addressed objects only.
        try await store.putIfAbsent("books/a/originals/other.jpg", bytes("other"))
        let isReplaced = try await store.copy("books/a/originals/other.jpg", to: "books/b/originals/one.jpg")
        XCTAssertTrue(isReplaced)
        // Of bytes that are not the right ones there is no copy.
        let isDamaged = try await store.copy("books/a/originals/other.jpg", to: "books/b/originals/two.jpg", sha256: SyncDigest.of(Data("original".utf8)))
        let isRight = try await store.copy("books/a/originals/other.jpg", to: "books/b/originals/one.jpg", sha256: SyncDigest.of(Data("other".utf8)))
        XCTAssertEqual([isDamaged, isRight], [false, true])
        try await assertText(store, "books/b/originals/two.jpg", nil)
        // The copy is an object of its own.
        try await store.delete(["books/a/originals/other.jpg"])
        try await assertText(store, "books/b/originals/one.jpg", "other")
    }

    func testDeleteRemovesKeysAndIgnoresMissingOnes() async throws {
        let store = try makeStore()
        for key in ["books/a/content/one", "books/a/content/two", "books/a/deleted.json", "books/b/content/one"] { try await store.putIfAbsent(key, bytes(key)) }
        try await store.delete([])
        try await store.delete(["books/a/content/one", "books/a/content/missing", "books/a/content/two", "books/c/content/never"])
        try await assertKeys(store, ["books/a/deleted.json", "books/b/content/one"])
        try await assertText(store, "books/a/content/one", nil)
        let two = try await store.head("books/a/content/two")
        XCTAssertNil(two)
        try await assertPrefixes(store, "books/a/", [])
        try await store.delete(["books/a/content/one"])
        // A deleted key can be stored again.
        try await assertPut(store, "books/a/content/one", bytes("again"), .created)
        try await assertText(store, "books/a/content/one", "again")
        try await store.delete(try await keys(store))
        try await assertKeys(store, [])
        try await assertPrefixes(store, "", [])
    }

    /// Runs a call in a task that is cancelled before it begins.
    private func assertCancelled(line: UInt = #line, _ call: @escaping @Sendable () async throws -> Void) async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await call()
        }
        do { try await task.value; XCTFail("not cancelled", line: line) } catch { XCTAssertTrue(error is CancellationError, "\(error)", line: line) }
    }
    func testACancelledTransferLeavesNothingBehind() async throws {
        let store = try makeStore(), folder = try scratch(), file = folder.appendingPathComponent("source.bin"), target = folder.appendingPathComponent("download")
        try Data(repeating: 0x78, count: 100_000).write(to: file)
        try await store.putIfAbsent("books/a/content/there", bytes("there"))
        await assertCancelled { _ = try await store.putIfAbsent("books/a/content/cancelled", .bytes(Data("cancelled".utf8))) }
        await assertCancelled { _ = try await store.putIfAbsent("books/a/originals/cancelled.jpg", .file(file)) }
        await assertCancelled { _ = try await store.get("books/a/content/there") }
        await assertCancelled { _ = try await store.head("books/a/content/there") }
        await assertCancelled { _ = try await store.list("books/a/") }
        await assertCancelled { _ = try await store.download("books/a/content/there", to: target) }
        try await assertKeys(store, ["books/a/content/there"], "nothing was stored")
        XCTAssertEqual(try files(in: folder), ["source.bin"], "and nothing was written")
        try await assertPut(store, "books/a/originals/cancelled.jpg", .file(file), .created)
    }

    /// One that had ended when it was cancelled stays, so each is either whole or absent.
    func testATransferCancelledWhileItRunsIsWholeOrAbsent() async throws {
        let store = try makeStore(), folder = try scratch(), file = folder.appendingPathComponent("source.bin"), target = folder.appendingPathComponent("download")
        let content = Data((0..<2_000_000).map { UInt8($0 % 251) }), digest = SyncDigest.of(content)
        try content.write(to: file)
        try await store.putIfAbsent("books/a/originals/there.jpg", .file(file))
        for round in 0..<12 {
            let key = "books/a/originals/\(round).jpg"
            let put = Task { try await store.putIfAbsent(key, .file(file), sha256: digest) }, download = Task { try await store.download("books/a/originals/there.jpg", to: target) }
            try await Task.sleep(nanoseconds: UInt64(round) * 150_000)
            put.cancel()
            download.cancel()
            let (isPut, isDownloaded) = (try await finished(put), try await finished(download))
            let size = try await store.head(key)?.size
            XCTAssertEqual(size, isPut ? content.count : nil)
            XCTAssertEqual(try files(in: folder), isDownloaded ? ["download", "source.bin"] : ["source.bin"], "no temporary file")
            if isDownloaded { XCTAssertEqual(try Data(contentsOf: target), content) }
            try? FileManager.default.removeItem(at: target)
            // What was stopped can be done again.
            try await assertPut(store, key, .file(file), isPut ? .existed : .created)
        }
    }
    private func finished<Value>(_ task: Task<Value, Error>) async throws -> Bool {
        do { _ = try await task.value; return true } catch is CancellationError { return false }
    }

    func testAPutWithOtherBytesThanItsDigestIsRefused() async throws {
        let store = try makeStore(), file = try scratch().appendingPathComponent("source.bin"), wrong = SyncDigest.of(Data("other".utf8))
        try Data("real".utf8).write(to: file)
        await assertThrows(.digestMismatch) { try await store.putIfAbsent("books/a/content/" + wrong, .bytes(Data("real".utf8)), sha256: wrong) }
        await assertThrows(.digestMismatch) { try await store.putIfAbsent("books/a/originals/\(wrong).jpg", .file(file), sha256: wrong) }
        try await assertKeys(store, [], "nothing was stored")
        // The right bytes go under the same key afterwards.
        try await assertPut(store, "books/a/content/" + wrong, bytes("other"), sha256: wrong, .created)
        try await assertText(store, "books/a/content/" + wrong, "other")
    }

    func testTransfersReportTheirProgress() async throws {
        let store = try makeStore(), folder = try scratch(), file = folder.appendingPathComponent("source.bin")
        try Data(repeating: 0x78, count: 100_000).write(to: file)
        func assertReported(line: UInt = #line, _ transfer: (@escaping StoreProgress) async throws -> Void) async throws {
            let seen = Locked<[(Int, Int?)]>([])
            try await transfer { done, total in seen.change { $0.append((done, total)) } }
            let steps = seen.value
            XCTAssertEqual(steps.last?.0, 100_000, line: line)
            XCTAssertEqual(steps.map(\.0), steps.map(\.0).sorted(), "never backwards", line: line)
            XCTAssertTrue(steps.allSatisfy { $0.1 == nil || $0.1 == 100_000 }, line: line)
        }
        try await assertReported { _ = try await store.putIfAbsent("books/a/originals/one.jpg", .file(file), sha256: nil, progress: $0) }
        try await assertReported { _ = try await store.get("books/a/originals/one.jpg", progress: $0) }
        try await assertReported { _ = try await store.download("books/a/originals/one.jpg", to: folder.appendingPathComponent("download"), progress: $0) }
    }

    func testKeysThatAreNotPlainPathsAreRefused() async throws {
        let store = try makeStore(), folder = try scratch()
        try await store.putIfAbsent("books/a/content/one", bytes("one"))
        for key in ["", "/", "/books/a", "books//a", "books/a/", "books/../escape", "../escape", "books/./a", "books/.hidden", "books\\a", "books/a\0b", String(repeating: "x", count: 1025)] {
            await assertThrows(.invalidKey, key) { try await store.putIfAbsent(key, .bytes(Data())) }
            await assertThrows(.invalidKey, key) { try await store.get(key) }
            await assertThrows(.invalidKey, key) { try await store.head(key) }
            await assertThrows(.invalidKey, key) { try await store.download(key, to: folder.appendingPathComponent("no")) }
            if store.features.contains(.copies) {
                await assertThrows(.invalidKey, key) { try await store.copy(key, to: "books/a/content/two") }
                await assertThrows(.invalidKey, key) { try await store.copy("books/a/content/one", to: key) }
            }
            await assertThrows(.invalidKey, key) { try await store.delete(["books/a/content/one", key]) }
        }
        for prefix in ["/", "/books/", "books//", "../", "books/../"] {
            await assertThrows(.invalidPrefix, prefix) { try await store.list(prefix) }
            await assertThrows(.invalidPrefix, prefix) { try await store.listPrefixes(prefix) }
        }
        try await assertKeys(store, ["books/a/content/one"], "a delete with a bad key deletes nothing")
        XCTAssertEqual(try files(in: folder), [])
        // Names that a sync service or a person may leave are keys: spaces, dots inside, upper case.
        try await store.putIfAbsent("books/a/snapshots/One (1).json", bytes("{}"))
        try await assertKeys(store, "books/a/snapshots/", ["books/a/snapshots/One (1).json"])
    }

    // MARK: What only some stores have

    func testABatchStoresAllOrNone() async throws {
        let store = try makeStore(), one = StoreBatchObject(key: "books/a/content/one", bytes: Data("1".utf8)), two = StoreBatchObject(key: "books/a/content/two", bytes: Data("2".utf8))
        guard store.features.contains(.batches) else { await assertThrows(.unsupported) { try await store.putAllIfAbsent([one]) }; return }
        func assertBatch(_ batch: [StoreBatchObject], _ expected: StoreBatchPut, line: UInt = #line) async throws {
            let put = try await store.putAllIfAbsent(batch)
            XCTAssertEqual(put, expected, line: line)
        }
        try await assertBatch([one], .created)
        try await assertBatch([one, two], .existed)
        try await assertKeys(store, [one.key])
        // Not in one request: two books, one key twice, too much.
        try await assertBatch([two, StoreBatchObject(key: "books/b/content/two", bytes: two.bytes)], .declined)
        try await assertBatch([two, two], .declined)
        try await assertBatch([two, StoreBatchObject(key: "books/a/content/large", bytes: Data(count: 20_000_000))], .declined)
        try await assertKeys(store, [one.key])
    }

    func testTheChangeFeedGivesWhatChangedSinceAToken() async throws {
        let store = try makeStore()
        guard store.features.contains(.changes) else { await assertThrows(.unsupported) { try await store.changes(book: "a", since: nil) }; return }
        let nothing = try await store.changes(book: "a", since: nil)
        XCTAssertNil(nothing)
        for key in ["books/a/content/one", "books/a/content/two", "books/a/deleted.json", "books/b/content/one"] { try await store.putIfAbsent(key, bytes(key)) }
        let whole = try await store.changes(book: "a", since: nil), first = try XCTUnwrap(whole)
        XCTAssertEqual(first.changed.map(\.key), ["books/a/content/one", "books/a/content/two"], "all but the tombstone")
        XCTAssertEqual(first.changed.map(\.size), [19, 19])
        XCTAssertEqual(first.deleted, [])
        try await store.putIfAbsent("books/a/content/three", bytes("3"))
        try await store.delete(["books/a/content/one", "books/b/content/one"])
        let next = try await store.changes(book: "a", since: first.token), second = try XCTUnwrap(next)
        XCTAssertEqual(second.changed.map(\.key), ["books/a/content/three"])
        XCTAssertEqual(second.deleted, ["books/a/content/one"])
        let last = try await store.changes(book: "a", since: second.token)
        XCTAssertEqual(last?.changed, [])
        XCTAssertEqual(last?.deleted, [])
        let gone = try await store.changes(book: "b", since: nil)
        XCTAssertNil(gone, "a book whose last object was deleted")
    }
}

final class MemoryStoreTests: StoreConformance {
    override func makeStore() throws -> any SyncStore { MemoryStore() }
}
final class CloudKitLikeMemoryStoreTests: StoreConformance {
    override func makeStore() throws -> any SyncStore { MemoryStore(.likeCloudKit) }
}
final class FolderStoreTests: StoreConformance {
    override func makeStore() throws -> any SyncStore { FolderStore(root: try scratch()) }

    private func paths(_ root: URL) throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() }

    func testHiddenFilesAreNoObjectsAndEmptyFoldersNoPrefixes() async throws {
        let root = try scratch(), store = FolderStore(root: root)
        try await store.putIfAbsent("books/a/content/one", .bytes(Data("one".utf8)))
        try await store.putIfAbsent("books/a/content/one", .bytes(Data("other".utf8)))
        _ = try await store.copy("books/a/content/one", to: "books/b/content/one")
        await assertThrows(.digestMismatch) { try await store.putIfAbsent("books/c/content/one", .bytes(Data()), sha256: "wrong") }
        XCTAssertEqual(try paths(root), ["books", "books/a", "books/a/content", "books/a/content/one", "books/b", "books/b/content", "books/b/content/one"])
        // What a sync service or another writer leaves.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("books/d/content"), withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("books/d/content/.two.icloud"))
        try Data().write(to: root.appendingPathComponent("books/a/content/.sync-other.tmp"))
        let (keys, prefixes) = (try await store.list("").map(\.key), try await store.listPrefixes("books/"))
        XCTAssertEqual(keys, ["books/a/content/one", "books/b/content/one"])
        XCTAssertEqual(prefixes, ["books/a/", "books/b/"])
        // Deleting the last object of a prefix removes its folders, but never the root.
        try await store.delete(["books/b/content/one"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("books/b").path))
        try FileManager.default.removeItem(at: root.appendingPathComponent("books"))
        try await store.delete(["books/a/content/one"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    func testAVolumeWithoutHardLinks() async throws {
        let root = try scratch()
        var store = FolderStore(root: root)
        store.io.link = { _, _ in ENOTSUP }
        let (first, second) = (try await store.putIfAbsent("remote.json", .bytes(Data("1".utf8))), try await store.putIfAbsent("remote.json", .bytes(Data("2".utf8))))
        XCTAssertEqual([first, second], [.created, .existed])
        // Another writer was faster, after this one had looked.
        store.io.link = { _, to in try? Data("theirs".utf8).write(to: URL(fileURLWithPath: to)); return ENOTSUP }
        let late = try await store.putIfAbsent("other.json", .bytes(Data("ours".utf8))), kept = try await store.get("other.json")
        XCTAssertEqual(late, .existed)
        XCTAssertEqual(kept, Data("theirs".utf8))
        XCTAssertEqual(try paths(root), ["other.json", "remote.json"])
    }

    func testAFolderThatADeletionRemovesUnderAPutIsMadeAgain() async throws {
        let root = try scratch(), made = Locked(0)
        var store = FolderStore(root: root)
        store.io.makeFolder = { path in
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            if made.change({ $0 += 1; return $0 }) == 1 { rmdir(path) }
        }
        let put = try await store.putIfAbsent("books/a/content/one", .bytes(Data("1".utf8)))
        XCTAssertEqual(put, .created)
        XCTAssertEqual(made.value, 2)
    }

    /// A copy that runs cannot be stopped; one that was cancelled meanwhile never becomes an object, nor leaves its folder.
    func testAPutCancelledInTheMiddleIsThrownAway() async throws {
        let root = try scratch()
        var store = FolderStore(root: root)
        store.io.makeFolder = { path in
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let cancelled = store
        let task = Task { try await cancelled.putIfAbsent("books/a/content/one", .bytes(Data("1".utf8))) }
        do { _ = try await task.value; XCTFail("stored") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try paths(root), [])
    }

    func testAFolderThatCannotBeReadIsAnErrorAndNotEmpty() async throws {
        let root = try scratch(), store = FolderStore(root: root), closed = root.appendingPathComponent("books/a/snapshots").path
        try await store.putIfAbsent("books/a/snapshots/one.json", .bytes(Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
        await assertThrows(.failed(code: "errno \(EACCES)")) { try await store.list("books/a/") }
    }
}
