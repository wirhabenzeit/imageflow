import XCTest
import ImageFlowBookCore
@testable import ImageFlowSync

/// One sync folder for the Electron app's own code (Fixtures/make.mjs runs it) and Swift.
final class ElectronFolderTests: XCTestCase {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    /// What Swift reads in a folder, in the form that `describe` of make.mjs has.
    private func describe(_ folder: URL, proxies: [String: String] = [:]) async throws -> NSDictionary {
        let remote = SyncRemote(FolderStore(root: folder))
        func orNewer(_ read: () async throws -> Any?) async throws -> Any { do { return try await read() ?? NSNull() } catch SyncRemoteError.newerFormat { return "newer" } }
        let record = { (tombstone: BookTombstone?) in tombstone.map { ["version": 1, "bookId": $0.bookID, "deletedAt": $0.deletedAt] as [String: Any] } }
        var books: [String: Any] = [:]
        for book in try await remote.books() {
            let id = book.bookID, objects = try await remote.objects(id), usage = try await remote.usage(id)
            var blobs: [String: String] = [:]
            for blob in objects.compactMap({ BlobKey($0.key) }) {
                // Swift checks each against its digest as it reads.
                blobs[blob.key] = SyncDigest.of(try XCTUnwrapped(await remote.blob(blob, sha256: proxies[blob.key])))
            }
            let state = switch book.state { case .synced: "synced"; case .deleted: "deleted"; case .newer: "newer" }
            books[id] = [
                "state": state, "blobs": blobs, "objects": objects.map { "\($0.key) \($0.size)" },
                "usage": ["bytes": usage.bytes, "originals": usage.originals, "previews": usage.previews, "covers": usage.covers],
                "commits": try await orNewer { try await remote.commits(id).map { commit in
                    var fields: [String: Any] = ["version": 2, "commitId": commit.commitID, "bookId": commit.bookID, "parents": commit.parents, "bookStateRevision": commit.bookStateRevision,
                                                 "createdAt": commit.createdAt, "title": commit.title.text, "stateDigest": commit.stateDigest]
                    fields["coverDigest"] = commit.coverDigest
                    return fields
                } },
                "tombstone": try await orNewer { try await record(remote.tombstone(id, .fresh)) }, "marker": try await orNewer { try await record(remote.deletionMarker(id)) },
            ] as [String: Any]
        }
        let library = try await remote.library().map { ["bookId": $0.book.bookID, "tips": $0.tips.map(\.commitID), "title": $0.title, "updatedAt": $0.updatedAt] as [String: Any] }
        return ["remoteId": try await remote.identity(), "books": books, "library": library]
    }
    private func XCTUnwrapped<Value>(_ value: Value?) throws -> Value { try XCTUnwrap(value) }
    private func parse(_ bytes: Data) throws -> NSDictionary {
        // Half an emoji, which TypeScript keeps in a title, is U+FFFD in Swift.
        let text = String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: #"\\ud83c(?!\\ud)"#, with: "\u{FFFD}", options: .regularExpression)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }
    private func proxies(in golden: NSDictionary) -> [String: String] {
        (golden["books"] as? [String: [String: Any]] ?? [:]).values.reduce(into: [:]) { all, book in all.merge((book["blobs"] as? [String: String] ?? [:]).filter { $0.key.contains("/proxies/") }) { $1 } }
    }
    private func make(_ mode: String, _ folder: URL) throws -> NSDictionary {
        let root = Self.fixtures.appendingPathComponent("../../../..").standardizedFileURL
        let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { $0 + "/node" }
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules/esbuild").path), let program = node.first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("Needs node and the repository's node_modules.")
        }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = [Self.fixtures.appendingPathComponent("make.mjs").path, mode, folder.path]
        process.standardOutput = pipe
        try process.run()
        let answer = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try parse(answer)
    }

    func testSwiftReadsWhatElectronWrote() async throws {
        let golden = try parse(Data(contentsOf: Self.fixtures.appendingPathComponent("golden.json")))
        let found = try await describe(Self.fixtures.appendingPathComponent("remote"), proxies: proxies(in: golden))
        XCTAssertEqual(found, golden)
        XCTAssertEqual((golden["books"] as? NSDictionary)?.count, 6)
    }

    /// Each record that Electron wrote, written again by Swift.
    func testRecordsHaveTheSameBytes() throws {
        let root = Self.fixtures.appendingPathComponent("remote"), paths = try FileManager.default.subpathsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".json") }
        var same = 0
        for path in paths {
            let bytes = try Data(contentsOf: root.appendingPathComponent(path))
            if path == RemoteKey.identity { XCTAssertEqual(try RemoteIdentity.read(stored: bytes)?.stored(), bytes); same += 1; continue }
            if path.contains("/snapshots/") {
                guard let commit = try? CommitHeader.read(stored: bytes), !commit.title.text.contains("\u{FFFD}") else { continue }
                XCTAssertEqual(try commit.stored(), bytes, path)
            } else {
                guard let tombstone = try? BookTombstone.read(stored: bytes) else { continue }
                XCTAssertEqual(try tombstone.stored(), bytes, path)
            }
            same += 1
        }
        // The rest: half an emoji, a stopped copy, version 1, and three of a newer version.
        XCTAssertEqual(same, paths.count - 6)
    }

    func testElectronReadsAndContinuesWhatSwiftWrote() async throws {
        let folder = try scratch(), remote = SyncRemote(FolderStore(root: folder))
        _ = try await remote.identity()
        let books = (0..<3).map { _ in UUID().uuidString.lowercased() }
        var proxies: [String: String] = [:]
        for (number, book) in books.enumerated() {
            let cover = Data("cover \(number)".utf8), original = Data("original \(number)".utf8), preview = Data("preview \(number)".utf8)
            let first = commit(book, title: "Swift \(number) 🌊 \"\\\u{2028}\u{7F}\t/", state: "first \(number)", at: "2026-11-2\(number)T10:00:00.000Z", cover: SyncDigest.of(cover))
            try await remote.put(try .cover(book, digest: SyncDigest.of(cover)), .bytes(cover))
            try await remote.put(try .original(book, digest: SyncDigest.of(original), ext: ".jpg"), .bytes(original))
            let proxy = try BlobKey.proxy(book, originalDigest: SyncDigest.of(original), ext: ".png")
            proxies[proxy.key] = SyncDigest.of(preview)
            try await remote.put(proxy, .bytes(preview), sha256: SyncDigest.of(preview))
            try await remote.put(first, state: Data("first \(number)".utf8))
            for fork in 0...number { try await remote.put(commit(book, [first.commitID], state: "fork \(fork)", at: "2026-11-2\(number)T1\(fork + 1):00:00.000Z"), state: Data("fork \(fork)".utf8)) }
        }
        try await remote.deleteBook(books[1])
        let written = try await describe(folder, proxies: proxies)
        // Asked for outside of the comparison: thrown in there, a skip counts as a failure.
        let describedFirst = try make("describe", folder)
        XCTAssertEqual(describedFirst, written)

        // Electron pushes on top, closing the forks, and deletes a book; Swift reads that, and pushes on top again.
        let continued = try make("continue", folder)
        let read = try await describe(folder, proxies: proxies)
        XCTAssertEqual(read, continued)
        let tips = try await remote.tips(books[2])
        XCTAssertEqual(tips.map(\.title.text), ["From Electron 0"])
        XCTAssertEqual(tips.first?.parents.count, 3)
        try await remote.put(commit(books[2], tips.map(\.commitID), state: "back", at: "2026-12-03T10:00:00.000Z"), state: Data("back".utf8))
        let last = try await describe(folder, proxies: proxies)
        let describedLast = try make("describe", folder)
        XCTAssertEqual(describedLast, last)
    }
}

/// A commit whose snapshot is `state`.
func commit(_ book: String, _ parents: [String] = [], id: String = UUID().uuidString.lowercased(), title: String = "Book", state: String = "state", at time: String = "2026-11-23T10:00:00.000Z", cover: String? = nil) -> CommitHeader {
    try! CommitHeader(commitID: id, bookID: book, parents: parents, bookStateRevision: SyncDigest.of(Data("revision".utf8)), createdAt: time, title: title, stateDigest: SyncDigest.of(Data(state.utf8)), coverDigest: cover)
}
extension CommitHeader {
    /// The same commit but for its title.
    func titled(_ title: String) -> CommitHeader {
        try! CommitHeader(commitID: commitID, bookID: bookID, parents: parents, bookStateRevision: bookStateRevision, createdAt: createdAt, title: title, stateDigest: stateDigest, coverDigest: coverDigest)
    }
}
