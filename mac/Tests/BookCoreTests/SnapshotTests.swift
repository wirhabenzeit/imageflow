import CryptoKit
import XCTest
@testable import ImageFlowBookCore

/// The snapshots of sync as src/sync-snapshot.ts makes and reads them: the same bytes, digests and revisions.
final class SnapshotTests: XCTestCase {
    private func sync(_ name: String) throws -> Golden { try Golden.named("sync/" + name) }
    private static let books = ["starter", "calendar", "typography", "field-notes", "spread-starter", "quirks", "everything"]

    func testStatesAsTypeScript() throws {
        var sample = CaseSample()
        for book in Self.books {
            let golden = try sync("states-" + book), states = try SnapshotReplay(golden)
            // Each group of edits once, and of each book one of whatever a case can have. What a case is compared with is a
            // case of its own, so any of them can be left out.
            let some = sample.of(golden) { item in [String((item.string("name") ?? "").prefix { $0 != "/" })] + ["here", "merge", "missing", "legacy", "stored", "again"].filter(item.has).map { book + " " + $0 } }
            golden.replay("states", some, run: states.problem)
            print("GOLDEN \(golden.name) | \(states.merges) of their merges sent as snapshots")
        }
    }
    func testReplayNoticesAMistake() throws {
        let golden = try sync("states-calendar"), states = try SnapshotReplay(golden)
        let item = try XCTUnwrap(golden.cases.first { $0.has("here") && $0.has("pulledProject") }).clone()
        XCTAssertNil(try states.problem(.object(item)))
        for key in ["digest", "revision", "bytes", "pulledProject", "again"] {
            let wrong = item.clone()
            wrong[key] = key == "bytes" ? .number(1) : key == "pulledProject" ? .list([.string("{")]) : .string(String(repeating: "0", count: 64))
            XCTAssertNotNil(try states.problem(.object(wrong)), key)
        }
    }
    /// Folders on a disk, with links that lead nowhere, in a circle or out of the book.
    func testFoldersWithLinksAsTypeScript() throws {
        let golden = try sync("folders"), manifests = try BookSchema.load(project: Array(golden.text("project").utf8), photos: Array(golden.text("photos").utf8))
        func readings(_ item: JObject, _ key: String) throws -> [ExactString: FileReading] {
            try Dictionary(uniqueKeysWithValues: XCTUnwrap(item.object(key)).entries.map { path, reading in
                let text = reading.string ?? "", named: [String: FileReading] = ["missing": .missing, "danglingLink": .danglingLink, "unreadable": .unreadable]
                return (ExactString(path), named[text] ?? .digest(text))
            })
        }
        golden.replay("folders", golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object), name = item.string("name") ?? "", state: SyncState
            do { state = try SyncState(manifests, files: readings(item, "files"), template: readings(item, "template")) } catch is SnapshotRefused { return item.has("revision") ? "\(name): refused" : nil }
            let isRight = try state.revision == item.string("revision") && same(.object(state.content), item["content"]) && state.snapshot(following: []).digest == item.string("digest")
            return isRight ? nil : "\(name): \(state.revision)"
        }
        XCTAssertEqual(golden.cases.filter { shown(.object($0)).contains("danglingLink") }.count, 3)
    }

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
        guard let project = try? BookSchema.parseProject(.object(blob.project)) else { return .object(result) }
        if let photos = try? BookSchema.parsePhotos(.object(blob.photos)) {
            let revision = try? StateRevision.of(project: project, photos: photos, content: blob.content)
            result["revision"] = .string(revision ?? "throws")
            if let revision { XCTAssertEqual(try blob.revision(named: revision), revision) }
        }
        XCTAssertThrowsError(try blob.revision(named: "0"))
        if !blob.missingContent.isEmpty { result["missing"] = .list(blob.missingContent.map { .string($0) }) }
        return .object(result)
    }
    func testChangedSnapshotsAsTypeScript() throws {
        let golden = try sync("blobs"), base = try XCTUnwrap(golden.content["base"])
        golden.replay("snapshots", golden.items("cases")) { item in
            let change = try XCTUnwrap(item.object), value = changed(base, change), made = try self.reading { try StateBlob.read(value) }
            return JSON.equal(made, change["is"]) ? nil : "\(shown(made)) for \(shown(item))"
        }
    }
    func testSnapshotTextsAsTypeScript() throws {
        let golden = try sync("texts")
        golden.replay("texts", golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object), bytes = Array((item.string("text") ?? "").utf8), made = try self.reading { try StateBlob.read(bytes, digest: item.string("digest") ?? "") }
            XCTAssertThrowsError(try StateBlob.read(bytes + [0x20], digest: item.string("digest") ?? "")) { XCTAssertEqual($0 as? SyncFormatError, .incomplete) }
            return JSON.equal(made, item["is"]) ? nil : "\(shown(made)) for \(shown(.object(item)))"
        }
    }
    func testCommitsAndOtherRecordsAsTypeScript() throws {
        let golden = try sync("headers"), bases = try XCTUnwrap(golden.content.object("bases"))
        golden.replay("records", golden.items("cases")) { item in
            let change = try XCTUnwrap(item.object), record = change.string("record") ?? "", value = changed(try XCTUnwrap(bases[record]), change)
            var made: JSON
            do {
                let bytes: [UInt8]?
                switch record {
                case "header": bytes = try CommitHeader.read(JSONText.compact(Value(value)))?.encoded()
                case "identity": bytes = try RemoteIdentity.read(value)?.encoded()
                default: bytes = try BookTombstone.read(value)?.encoded()
                }
                made = bytes.map { .string(String(decoding: $0, as: UTF8.self)) } ?? .null
            } catch SyncFormatError.newer { made = .string("newer") }
            return JSON.equal(made, change["is"]) ? nil : "\(shown(made)) for \(shown(item))"
        }
    }
    func testKeysAsTypeScript() throws {
        let golden = try sync("keys")
        golden.replay("keys", golden.items("cases")) { item in
            let item = try XCTUnwrap(item.object)
            if let key = item.string("key") {
                let isRight = RemoteKey.isBlob(key) == item["isBlob"]?.bool && RemoteKey.bookID(ofDeletedMarker: key) == item.string("marker") && RemoteKey.bookID(ofPrefix: key) == item.string("prefix")
                return isRight ? nil : shown(.object(item))
            }
            let args = item.array("args")?.strings ?? [], made: String?
            switch item.string("make") {
            case "book": made = try? RemoteKey.book(args[0])
            case "snapshots": made = try? RemoteKey.snapshots(args[0])
            case "commit": made = try? RemoteKey.commit(args[0], args[1])
            case "tombstone": made = try? RemoteKey.tombstone(args[0])
            case "deletedMarker": made = try? RemoteKey.deletedMarker(args[0])
            case "content": made = try? RemoteKey.content(args[0], args[1])
            case "original": made = try? RemoteKey.original(args[0], OriginalBlob(digest: args[1], ext: args[2]))
            case "preview": made = try? PreviewType(rawValue: args[2]).map { try RemoteKey.preview(args[0], original: args[1], $0) }
            default: made = try? RemoteKey.cover(args[0], args[1])
            }
            return made == item.string("is") ? nil : "\(made ?? "refused") for \(shown(.object(item)))"
        }
    }

    // MARK: What a sync decides

    func testDecisionsAsTypeScript() throws {
        let tips = try sync("tips"), decisions = try sync("decisions"), observed = try sync("observed"), captures = try sync("captures"), digest = String(repeating: "a", count: 64)
        tips.replay("histories", tips.items("cases")) { item in
            let item = try XCTUnwrap(item.object)
            let commits = try (item.array("commits")?.items ?? []).compactMap(\.array?.items).map {
                try CommitHeader(commitID: $0[0].string ?? "", bookID: $0[0].string ?? "", parents: $0[1].array?.strings ?? [], bookStateRevision: digest, createdAt: $0[2].string ?? "", title: "T", stateDigest: digest)
            }
            let made = CommitHeader.tips(of: commits).map { $0.commitID + " " + $0.createdAt }
            return made == item.array("tips")?.strings ? nil : "\(made) for \(shown(.object(item)))"
        }
        let history = try (decisions.content.array("history")?.items ?? []).map { try XCTUnwrap(CommitHeader.read($0)) }
        decisions.replay("decisions", decisions.items("cases")) { item in
            let item = try XCTUnwrap(item.object), commits = Array(history.prefix(Int(item.number("commits") ?? 0)))
            let synced = item.object("lastSynced").map { SyncedCommit(commitID: $0.string("commitId") ?? "", bookStateRevision: $0.string("bookStateRevision") ?? "", photoDigests: [:]) }
            let decision = SyncDecision.make(isPullInProgress: item["pullInProgress"]?.bool == true, tips: CommitHeader.tips(of: commits), commits: commits, lastSynced: synced, revision: item.string("localRevision") ?? "",
                                             betaMergeRevision: item.string("localLegacyRevision"), isAhead: item["factsChanged"]?.bool == true)
            let made: JSON = .list(self.words(decision))
            return JSON.equal(made, item["is"]) ? nil : "\(shown(made)) for \(shown(.object(item)))"
        }
        observed.replay("photos", observed.items("cases")) { item in
            let item = try XCTUnwrap(item.object), synced = item.object("synced")
            func map(_ record: JObject?, _ key: String) -> [ExactString: String] { Dictionary(uniqueKeysWithValues: (record?.object(key)?.entries ?? []).map { (ExactString($0.key), $0.value.string ?? "") }) }
            let photos = ObservedPhotos(digests: map(item, "here"), keys: map(item, "keys"), marks: map(item, "props"))
            let last = synced.map { SyncedCommit(commitID: "", bookStateRevision: "", photoDigests: map($0, "photoDigests"), localDigests: map($0, "localDigests"), localKeys: map($0, "localKeys"), localMarks: map($0, "localProps")) }
            let isRight = photos.changedOriginals(since: last) == Set(texts(item["originals"])) && photos.changedMarks(since: last) == Set(texts(item["marks"])) && last.map(photos.areAhead) == item["ahead"]?.bool
            return isRight ? nil : shown(.object(item))
        }
        captures.replay("capture times", captures.items("cases")) { item in
            let facts = try XCTUnwrap(item.array).items, here = facts[0].object, there = try XCTUnwrap(facts[1].object), expected = facts.count > 2 ? facts[2].string : nil
            let isAhead = CaptureTime.isAhead(here, of: there), merged = try CanonicalJSON.bytes(.object(CaptureTime.merged(there, with: here)))
            let wanted = try expected.map { Array($0.utf8) } ?? CanonicalJSON.bytes(facts[1])
            return isAhead == (expected != nil) && merged == wanted ? nil : shown(item)
        }
    }
    private func words(_ decision: SyncDecision) -> [JSON] {
        func one(_ action: String, _ tips: [CommitHeader] = []) -> [JSON] { [.string(action)] + tips.map { .string($0.commitID) } }
        switch decision {
        case .resume: return one("resume")
        case .remoteBehind: return one("remote-behind")
        case .initialPush: return one("initial-push")
        case .adopt(let tip): return one("adopt", [tip])
        case .push(let tip): return one("push", [tip])
        case .inSync(let tip): return one("in-sync", [tip])
        case .fastForward(let tip, let thenPush): return one("fast-forward", [tip]) + [.bool(thenPush)]
        case .diverged(let tips): return one("diverged", tips)
        }
    }

    // MARK: What is refused

    private let digest = String(repeating: "a", count: 64)
    private func book(texts: String, extra: String = "") throws -> BookManifests {
        let project = #"{"schemaVersion":1,"title":"T","template":{"id":"t","version":"1"},"params":{},"texts":"# + texts + #","files":{"route":"files/route.gpx"},"spreads":[]"# + extra + "}"
        return try BookSchema.load(project: Array(project.utf8), photos: Array("{}".utf8))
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
        let state = try SyncState(BookSchema.load(project: Array(project.utf8), photos: Array(photos.utf8)), files: [:], template: [:]), blob = try state.snapshot(following: []).blob
        XCTAssertNotEqual(state.revision, state.betaMergeRevision)
        func header(_ revision: String) throws -> CommitHeader {
            try CommitHeader(commitID: "11111111-2222-4333-8444-555555555555", bookID: "11111111-2222-4333-8444-555555555555", parents: [], bookStateRevision: revision, createdAt: "2026-12-01T10:20:30Z", title: "T", stateDigest: digest)
        }
        XCTAssertEqual(try blob.revision(for: header(state.revision)), state.revision)
        XCTAssertEqual(try blob.revision(for: header(state.betaMergeRevision)), state.revision)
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

/// `changed` of Generator/sync/records.ts: a record with one value set, or one taken out.
private func changed(_ base: JSON, _ change: JObject) -> JSON {
    func apply(_ value: JSON, _ path: ArraySlice<JSON>) -> JSON {
        guard let key = path.first else { return change["value"] ?? .null }
        let isLast = path.count == 1, rest = path.dropFirst()
        if let object = value.object, let name = key.string {
            object[name] = isLast ? change["value"] : object[name].map { apply($0, rest) }
        } else if let array = value.array, let at = key.number.map({ Int($0) }) {
            if !isLast { array.items[at] = apply(array.items[at], rest) }
            else if let new = change["value"] { if at < array.items.count { array.items[at] = new } else { array.items.append(new) } }
            else { array.items.remove(at: at) }
        }
        return value
    }
    return apply(base.clone(), (change.array("path")?.items ?? [])[...])
}

/// Makes the snapshots of a `states` file of Generator/sync/states.ts again.
final class SnapshotReplay {
    private let project: LineBase, photos: LineBase, content: JObject, cases: [JObject], extras: [JObject]
    private(set) var merges = 0
    init(_ golden: Golden) throws {
        (project, photos, content, cases) = (try golden.base("project"), try golden.base("photos"), try XCTUnwrap(golden.content.object("content")), golden.cases)
        extras = golden.items("extras").compactMap(\.object)
    }
    private func manifests(_ item: JObject) throws -> BookManifests { try BookSchema.load(project: project.apply(item["project"]), photos: photos.apply(item["photos"])) }
    /// The manifests, with each file as whoever reads the disk reports it.
    private func state(_ item: JObject) throws -> SyncState {
        var digests: [ExactString: String] = [:]
        for (path, digest) in content.entries + (item.object("content")?.entries ?? []) { digests[ExactString(path)] = digest.string }
        return try state(manifests(item), digests, missing: Set(texts(item["missing"])))
    }
    private func state(_ manifests: BookManifests, _ digests: [ExactString: String], missing: Set<ExactString> = []) throws -> SyncState {
        let owned = SyncState.ownedFiles(of: manifests.project).map(ExactString.init)
        let files = Dictionary(uniqueKeysWithValues: owned.map { path in (path, missing.contains(path) ? FileReading.missing : digests[path].map(FileReading.digest) ?? .unreadable) })
        return try SyncState(manifests, files: files, template: digests.filter { $0.key.text.begins(with: "template/") }.mapValues(FileReading.digest))
    }
    private func snapshot(_ state: SyncState, _ extra: Int) throws -> (blob: StateBlob, bytes: [UInt8], digest: String) {
        let extra = extras[extra]
        func map<T>(_ key: String, _ make: (JObject) throws -> T) rethrows -> OrderedMap<T>? {
            try extra.object(key).map { record in
                var map = OrderedMap<T>()
                for (key, value) in record.entries { if let value = value.object { map[key] = try make(value) } }
                return map
            }
        }
        return try state.snapshot(following: [], assetsMeta: XCTUnwrap(extra.object("assetsMeta")), originals: map("originals") { OriginalBlob(digest: $0.string("digest") ?? "", ext: $0.string("ext") ?? "") } ?? OrderedMap(),
                                  named: map("named") { NamedOriginal(digest: $0.string("digest") ?? "", at: $0.string("at") ?? "", by: $0.string("by").map(ExactString.init)) },
                                  previews: map("proxies") { PreviewBlob(sha256: $0.string("sha256") ?? "", type: try XCTUnwrap(PreviewType(rawValue: $0.string("ext") ?? ""))) } ?? OrderedMap(), mirror: extra.object("mirror"))
    }

    func problem(_ item: JSON) throws -> String? {
        let item = try XCTUnwrap(item.object), name = item.string("name") ?? "", extra = Int(item.number("extra") ?? 0), state = try self.state(item), revision = item.string("revision") ?? ""
        if state.missing.map(ExactString.init) != texts(item["missing"]) { return "\(name): missing are \(state.missing)" }
        if state.revision != revision || state.betaMergeRevision != item.string("legacy") ?? revision { return "\(name): the revision is \(state.revision), \(state.betaMergeRevision)" }
        let made = try snapshot(state, extra)
        if let stored = item.string("stored"), made.bytes != Array(stored.utf8) { return "\(name): the snapshot differs at \(difference(made.bytes, Array(stored.utf8)))" }
        if made.bytes.count != Int(item.number("bytes") ?? 0) || made.digest != item.string("digest") { return "\(name): the snapshot differs, \(made.bytes.count) bytes" }

        // Read again, as another Mac does.
        let read = try StateBlob.read(made.bytes, digest: made.digest)
        if try read.encoded().bytes != made.bytes || read.revision(named: revision) != revision || read.missingContent != state.missing { return "\(name): the snapshot is read as another" }
        let here = try item.number("here").map { try manifests(cases[Int($0)]) }
        let adopted = PortableManifests.adopted(project: read.project, photos: read.photos, here: here)
        let photoIndex = try BookSchema.parsePhotos(.object(adopted.photos)), pulled = BookManifests(project: BookSchema.withFormat(try BookSchema.parseProject(.object(adopted.project)), photoIndex), photos: photoIndex)
        let (projectFile, photosFile) = (JSONText.file(pulled.project), JSONText.file(pulled.photos))
        let expectedProject = try project.apply(item["pulledProject"] ?? item["project"]), expectedPhotos = try photos.apply(item["pulledPhotos"] ?? item["photos"])
        if projectFile != expectedProject { return "\(name): the project taken differs at \(difference(projectFile, expectedProject))" }
        if photosFile != expectedPhotos { return "\(name): the photos taken differ at \(difference(photosFile, expectedPhotos))" }
        let digests = Dictionary(uniqueKeysWithValues: read.content.entries.map { (ExactString($0.key), $0.value.string ?? "") })
        let again = try snapshot(self.state(BookSchema.load(project: projectFile, photos: photosFile), digests, missing: Set(texts(item["missing"]))), extra)
        if again.digest != item.string("again") ?? made.digest { return "\(name): the snapshot sent back differs" }
        return try item.object("merge").flatMap { try self.problem($0, of: state).map { "\(name), merged: \($0)" } }
    }
    /// The merge takes what is read of a remote, and the state here, as they are.
    private func problem(_ merge: JObject, of local: SyncState) throws -> String? {
        func stored(_ item: JObject) throws -> StateBlob {
            let made = try snapshot(state(item), 0)
            return try StateBlob.read(made.bytes, digest: made.digest)
        }
        let base = try stored(cases[0]), remote = try stored(cases[Int(merge.number("with") ?? 0)])
        let merged: MergedBook
        do { merged = try mergeBooks(base: base.book, local: local.portable, remote: remote.book) } catch is MergeRefused { return merge.has("digest") ? "refused" : nil }
        guard let digest = merge.string("digest") else { return "it should be refused" }
        merges += 1
        let digests = Dictionary(uniqueKeysWithValues: merged.content.entries.map { path, content -> (ExactString, String) in
            switch content { case .local(let digest), .remote(let digest), .base(let digest): return (ExactString(path), digest); case .merged(let text): return (ExactString(path), ContentDigest.of(Array(text.utf8))) }
        })
        let missing = Set(SyncState.ownedFiles(of: merged.project).map(ExactString.init)).subtracting(digests.keys)
        let after = try state(BookManifests(project: merged.project, photos: merged.photos), digests, missing: missing)
        if after.revision != merge.string("revision") || after.betaMergeRevision != merge.string("legacy") { return "another revision" }
        return try snapshot(after, 0).digest == digest ? nil : "another snapshot"
    }
}
