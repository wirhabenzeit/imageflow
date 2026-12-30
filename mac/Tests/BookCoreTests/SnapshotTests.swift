import CryptoKit
import XCTest
@testable import ImageFlowBookCore

/// The snapshots of sync as src/sync-snapshot.ts makes and reads them: the same bytes, digests and revisions.
final class SnapshotTests: XCTestCase {
    private func sync(_ name: String) throws -> Golden { try Golden.named("sync/" + name) }

    // MARK: Bytes

    func testCanonicalJSONAsTypeScript() throws {
        let golden = try sync("canonical")
        golden.replay("texts", golden.items("cases")) { item in
            let pair = try XCTUnwrap(item.array).items, value = try JSONParser.parse(pair[0].string ?? "")
            let made = try? CanonicalJSON.bytes(value)
            return made == pair[1].string.map { Array($0.utf8) } ? nil : "\(made.map { String(decoding: $0, as: UTF8.self) } ?? "refused") for \(shown(item))"
        }
        XCTAssertThrowsError(try CanonicalJSON.bytes(.list([.number(.nan)])))
    }
    func testDigests() throws {
        let golden = try sync("digests")
        golden.replay("digests", golden.items("cases")) { item in
            let fields = try XCTUnwrap(item.array).items, bytes = Array(String(repeating: fields[0].string ?? "", count: Int(fields[1].number ?? 0)).utf8)
            return ContentDigest.of(bytes) == fields[2].string ? nil : shown(item)
        }
        for count in 0..<300 {
            let bytes = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 167 &+ count) }
            XCTAssertEqual(ContentDigest.of(bytes), SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(), "\(count) bytes")
        }
        XCTAssertEqual(ContentDigest.of([]), ObservedPhotos.noMarks)
    }

    // MARK: What a remote may hold

    /// What the generator says of a snapshot that was read (`reading` in Generator/sync/records.ts).
    private func reading(_ read: () throws -> StateBlob) throws -> JSON {
        let blob: StateBlob
        do { blob = try read() } catch let error as SyncFormatError { return .string("\(error)") }
        let result = JObject([("digest", .string((try? blob.encoded().digest) ?? "throws"))])
        guard let project = try? LegacySchema.parseProject(.object(blob.project)) else { return .object(result) }
        if let photos = try? LegacySchema.parsePhotos(.object(blob.photos)) {
            let revision = try? StateRevision.of(project: project, photos: photos, content: blob.content)
            result["revision"] = .string(revision ?? "throws")
            if let revision { XCTAssertEqual(try blob.revision(named: revision), revision) }
        }
        XCTAssertThrowsError(try blob.revision(named: "0"))
        if !blob.missingContent.isEmpty { result["missing"] = .list(blob.missingContent.map { .string($0) }) }
        return .object(result)
    }

    // MARK: What a sync decides

    // MARK: What is refused

    private let digest = String(repeating: "a", count: 64)
    private func book(texts: String, extra: String = "") throws -> LegacyBook {
        let project = #"{"schemaVersion":1,"title":"T","template":{"id":"t","version":"1"},"params":{},"texts":"# + texts + #","files":{"route":"files/route.gpx"},"spreads":[]"# + extra + "}"
        return try LegacySchema.load(project: Array(project.utf8), photos: Array("{}".utf8))
    }
    private func assertRefused(_ expected: SnapshotRefused, line: UInt = #line, _ make: () throws -> Void) { XCTAssertThrowsError(try make(), line: line) { XCTAssertEqual($0 as? SnapshotRefused, expected, line: line) } }

    /// A text that cannot be read must never look as if it had been removed.
    func testAnUnreadableFileMakesNoSnapshot() throws {
        let manifests = try book(texts: #"{"a":"texts/a.md","b":"texts/b.md","c":{"path":"/x/c.md","linked":true}}"#), template: [ExactString: FileReading] = ["template/index.tsx": .digest(digest)]
        XCTAssertEqual(SyncState.ownedFiles(of: manifests.project), ["texts/a.md", "texts/b.md", "files/route.gpx"])
        let read = FileReading.digest(digest)
        assertRefused(.unreadable(["texts/a.md"])) { _ = try SyncState(manifests, files: ["texts/a.md": .unreadable, "texts/b.md": read, "files/route.gpx": read], template: template) }
        assertRefused(.unreadable(["files/route.gpx", "texts/b.md"])) { _ = try SyncState(manifests, files: ["texts/a.md": read], template: template) }
        for reading in [FileReading.unreadable, .missing] {
            assertRefused(.unreadable(["template/x.ts"])) { _ = try SyncState(manifests, files: ["texts/a.md": read, "texts/b.md": read, "files/route.gpx": read], template: ["template/x.ts": reading]) }
        }
        // One that is missing is not in the snapshot; where a snapshot before has it, there is none.
        let whole = try SyncState(manifests, files: ["texts/a.md": read, "texts/b.md": read, "files/route.gpx": read], template: template), first = try whole.snapshot(following: [])
        let lacking = try SyncState(manifests, files: ["texts/a.md": .missing, "texts/b.md": read, "files/route.gpx": .missing], template: template)
        XCTAssertEqual(lacking.missing, ["files/route.gpx", "texts/a.md"])
        XCTAssertNotEqual(lacking.revision, whole.revision)
        let without = try lacking.snapshot(following: [])
        XCTAssertEqual(without.blob.missingContent, lacking.missing)
        XCTAssertNoThrow(try lacking.snapshot(following: [without.blob]))
        assertRefused(.missing(["files/route.gpx", "texts/a.md"])) { _ = try lacking.snapshot(following: [without.blob, first.blob]) }
        XCTAssertEqual(SnapshotRefused.missing(["files/route.gpx", "texts/a.md"]).localizedDescription,
                       "“route.gpx” and 1 more of this book are missing on this Mac. Put them back, or remove them from the book, then sync again. Nothing was sent.")
    }
    func testWhatNoSnapshotMayHoldIsNotWritten() throws {
        func state(_ texts: String, extra: String = "", _ path: ExactString = "texts/a.md", digest: String? = nil) throws -> SyncState {
            try SyncState(book(texts: texts, extra: extra), files: [path: .digest(digest ?? self.digest), "files/route.gpx": .digest(self.digest)], template: [:])
        }
        for path: ExactString in ["notes.md", "texts/../a.md", "texts//a.md", "texts/a\\b.md"] {
            let texts = shown(.record([("a", .string(path.text))]))
            XCTAssertThrowsError(try state(texts, path).snapshot(following: []), path.text) { XCTAssertTrue($0.localizedDescription.hasPrefix("content → "), $0.localizedDescription) }
        }
        XCTAssertThrowsError(try state(#"{"a":"texts/a.md"}"#, digest: "ABC").snapshot(following: []))
        XCTAssertThrowsError(try state(#"{"a":"texts/a.md"}"#, extra: #","later":1e400"#)) { XCTAssertEqual($0 as? CanonicalJSON.NotFinite, .init()) }
        XCTAssertThrowsError(try state(#"{"a":"texts/a.md"}"#).snapshot(following: [], assetsMeta: JObject()))
        XCTAssertThrowsError(try CommitHeader(commitID: "x", bookID: "x", parents: [], bookStateRevision: digest, createdAt: "", title: "T", stateDigest: digest))
    }
    /// The snapshot before 1.0.0-beta.33 names a merge by another form of its revision; what is recorded is the current one.
    func testACommitOfAnOlderMergeIsTaken() throws {
        let photos = #"{"p":{"lightroom":{"catalog":"CATALOG-0001","uuid":"UUID-0000-1"}}}"#, project = #"{"schemaVersion":4,"title":"T","template":{"id":"t","version":"1"},"params":{},"spreads":[]}"#
        let state = try SyncState(LegacySchema.load(project: Array(project.utf8), photos: Array(photos.utf8)), files: [:], template: [:]), blob = try state.snapshot(following: []).blob
        let beta = try StateRevision.ofBetaMerge(project: state.project, photos: state.photos, content: state.content)
        XCTAssertNotEqual(state.revision, beta)
        XCTAssertTrue(state.isNamed(by: beta))
        func header(_ revision: String) throws -> CommitHeader {
            try CommitHeader(commitID: "11111111-2222-4333-8444-555555555555", bookID: "11111111-2222-4333-8444-555555555555", parents: [], bookStateRevision: revision, createdAt: "2026-12-01T10:20:30Z", title: "T", stateDigest: digest)
        }
        XCTAssertEqual(try blob.revision(for: header(state.revision)), state.revision)
        XCTAssertEqual(try blob.revision(for: header(beta)), state.revision)
        XCTAssertThrowsError(try blob.revision(for: header(digest))) { XCTAssertEqual($0 as? SyncFormatError, .notItsCommit) }
    }
    /// A history the merge walks is made of the same commits.
    func testCommitsMakeAHistory() throws {
        let ids = ["a", "b", "c"].map { String(repeating: $0, count: 8) + "-2222-4333-8444-555555555555" }
        let commits = try [[], [ids[0]], [ids[0]]].enumerated().map { n, parents in
            try CommitHeader(commitID: ids[n], bookID: ids[0], parents: parents, bookStateRevision: digest, createdAt: "2026-12-01T10:20:3\(n)Z", title: "T", stateDigest: digest)
        }
        XCTAssertEqual(CommitHistory(commits.map(\.commit)).commonAncestor(of: ExactString(ids[1]), and: ExactString(ids[2]))?.id, ExactString(ids[0]))
    }
}
