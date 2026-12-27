import XCTest
@testable import ImageFlowSync

extension XCTestCase {
    /// An empty folder that goes when the test ends.
    func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("if-sync-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
    func files(in folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func assertThrows<Value>(_ kind: SyncStoreError.Kind, _ message: String = "", line: UInt = #line, file: StaticString = #filePath, _ call: () async throws -> Value) async {
        do { _ = try await call(); XCTFail("no error \(message)", file: file, line: line) } catch { XCTAssertEqual((error as? SyncStoreError)?.kind, kind, "\(error) \(message)", file: file, line: line) }
    }
    func assertThrows<Value>(_ expected: SyncRemoteError, line: UInt = #line, file: StaticString = #filePath, _ call: () async throws -> Value) async {
        do { _ = try await call(); XCTFail("no error", file: file, line: line) } catch { XCTAssertEqual(error as? SyncRemoteError, expected, "\(error)", file: file, line: line) }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var held: Value
    init(_ value: Value) { held = value }
    var value: Value { lock.withLock { held } }
    @discardableResult func change<Answer>(_ body: (inout Value) -> Answer) -> Answer { lock.withLock { body(&held) } }
}

/// Another store that notes what it is asked, and in which a test can step in.
final class WatchedStore: SyncStore, @unchecked Sendable {
    enum Moment { case before, after }
    let store: any SyncStore
    private let noted = Locked<[String]>([])
    /// Called before and after each request, as `get books/…`. What it throws the caller gets, also when the store has done what it was asked.
    var step: @Sendable (Moment, String) async throws -> Void = { _, _ in }
    /// Added to the times of all objects, as if they were stored then.
    var clock: TimeInterval = 0
    /// Taken from the times of what books have in a listing, as if it had been stored so long ago.
    var age: TimeInterval = 0
    init(_ store: any SyncStore) { self.store = store }

    var features: SyncStoreFeatures { store.features }
    /// The requests since this was last asked.
    func requests() -> [String] { noted.change { let all = $0; $0 = []; return all } }
    private func run<Answer>(_ request: String, _ call: () async throws -> Answer) async throws -> Answer {
        noted.change { $0.append(request) }
        try await step(.before, request)
        let answer = try await call()
        try await step(.after, request)
        return answer
    }
    func putIfAbsent(_ key: String, _ source: StoreSource, sha256: String?, progress: StoreProgress?) async throws -> StorePut { try await run("put " + key) { try await store.putIfAbsent(key, source, sha256: sha256, progress: progress) } }
    func get(_ key: String, progress: StoreProgress?) async throws -> Data? { try await run("get " + key) { try await store.get(key, progress: progress) } }
    func download(_ key: String, to file: URL, progress: StoreProgress?) async throws -> Bool { try await run("download " + key) { try await store.download(key, to: file, progress: progress) } }
    func head(_ key: String) async throws -> StoreObject? { try await run("head " + key) { try await store.head(key).map { StoreObject(size: $0.size, lastModified: $0.lastModified + clock) } } }
    func list(_ prefix: String) async throws -> [StoreEntry] { try await run("list " + prefix) { try await store.list(prefix).map { StoreEntry(key: $0.key, size: $0.size, lastModified: $0.lastModified + clock - ($0.key.hasPrefix("books/") ? age : 0)) } } }
    func listPrefixes(_ prefix: String) async throws -> [String] { try await run("prefixes " + prefix) { try await store.listPrefixes(prefix) } }
    func delete(_ keys: [String]) async throws { try await run("delete \(keys.count) \(keys.first ?? "")") { try await store.delete(keys) } }
    func putAllIfAbsent(_ objects: [StoreBatchObject]) async throws -> StoreBatchPut { try await run("batch \(objects.count)") { try await store.putAllIfAbsent(objects) } }
    func copy(_ source: String, to target: String, sha256: String?) async throws -> Bool { try await run("copy " + source) { try await store.copy(source, to: target, sha256: sha256) } }
    func changes(book: String, since token: Data?) async throws -> StoreChanges? { try await run(token == nil ? "all" : "changes") { try await store.changes(book: book, since: token) } }
}
