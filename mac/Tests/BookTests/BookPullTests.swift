import XCTest
@testable import ImageFlowBook

/// A version as `SyncedSnapshot` has it, without the document core: its manifests are bytes, and its state revision counts all of it.
struct TestVersion: SyncedBook {
    struct Unreadable: Error {}
    var content: [String: String]
    var project: Data, photos: Data

    func manifests(project: Data, photos: Data) throws -> (project: Data, photos: Data) { (self.project, self.photos) }
    func ownedFiles(_ project: Data) throws -> [String] { try Self.owned(project) }
    static func owned(_ project: Data) throws -> [String] {
        let book = try XCTUnwrap(JSONSerialization.jsonObject(with: project) as? [String: Any])
        return ["texts", "files"].flatMap { (book[$0] as? [String: String])?.values.sorted() ?? [] }
    }
    func stateRevision(project: Data, photos: Data, files: [String: ContentReading], template: [String: ContentReading]) throws -> String {
        try Self.revision(project, photos, files.merging(template) { one, _ in one })
    }
    static func revision(_ project: Data, _ photos: Data, _ files: [String: ContentReading]) throws -> String {
        var lines = [BookFiles.digest(project), BookFiles.digest(photos)]
        for (path, reading) in files.sorted(by: { $0.key < $1.key }) {
            switch reading {
            case .digest(let digest): lines.append("\(path) \(digest)")
            case .missing, .danglingLink: break
            case .unreadable: throw Unreadable()
            }
        }
        return BookFiles.digest(Data(lines.joined(separator: "\n").utf8))
    }
}

extension SyncTaken {
    var applied: (snapshot: BookSnapshot, paths: [String])? { if case .applied(let snapshot, let paths) = self { return (snapshot, paths) }; return nil }
    var refusal: SyncRefusal? { if case .refused(let refusal) = self { return refusal }; return nil }
    var mergeAgain: (snapshot: BookSnapshot, revision: String)? { if case .mergeAgain(let snapshot, let revision) = self { return (snapshot, revision) }; return nil }
    var unfinished: BookError? { if case .unfinished(let error) = self { return error }; return nil }
}

/// Taking in a synced version (`BookSession.takeIn`), and finishing it after a crash.
class BookPullCase: BookTestCase {
    static let commit = "11111111-2222-3333-4444-555555555555"

    /// Of all that a book has: the manifests, a text and template files that change, some that come and some that go.
    static func newProject(_ title: String = "After", texts: String = #""intro": "texts/intro.md", "new": "texts/new.md""#) -> String {
        project(title).replacingOccurrences(of: #""intro": "texts/intro.md""#, with: texts)
    }
    static var everything: [String: String?] {
        ["project.json": newProject(), "photos.json": "{ \"one\": { \"path\": \"photos/one.jpg\" }, \"two\": {} }\n", "texts/intro.md": "Synced\n", "texts/new.md": "New\n",
         "template/index.tsx": "export default { new: 1 };\n", "template/parts/new.tsx": "new\n", "template/old/gone.tsx": nil]
    }

    /// The small book, with a template file that the synced version no longer has.
    func syncedBook(_ name: String = "Book.imageflow") throws -> URL {
        let folder = try makeBook(name)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("template/old"), withIntermediateDirectories: true)
        try write("old\n", folder, "template/old/gone.tsx")
        return folder
    }

    /// The files of a book that a version counts, from its folder.
    func counted(_ folder: URL) throws -> (project: Data, photos: Data, files: [String: Data]) {
        let project = try Data(contentsOf: folder.appendingPathComponent("project.json")), photos = try Data(contentsOf: folder.appendingPathComponent("photos.json"))
        var files: [String: Data] = [:]
        let template = try contents(folder).keys.filter { $0.hasPrefix("template/") }
        for path in try TestVersion.owned(project) + template { files[path] = try? Data(contentsOf: folder.appendingPathComponent(path)) }
        return (project, photos, files)
    }
    func revision(_ folder: URL) throws -> String {
        let book = try counted(folder)
        return try TestVersion.revision(book.project, book.photos, book.files.mapValues { .digest(BookFiles.digest($0)) })
    }

    /// The book on disk with `changes`, staged as a version that was made from it. `lacking`: files the version refers to and does not have.
    func staged(_ session: BookSession, _ folder: URL, _ changes: [String: String?], lacking: Set<String> = []) async throws -> StagedVersion {
        let old = try counted(folder)
        var files = old.files, project = old.project, photos = old.photos
        for (path, text) in changes {
            let bytes = text.map { Data($0.utf8) }
            switch path {
            case "project.json": project = try XCTUnwrap(bytes)
            case "photos.json": photos = try XCTUnwrap(bytes)
            default: files[path] = bytes
            }
        }
        let owned = Set(try TestVersion.owned(project))
        files = files.filter { ($0.key.hasPrefix("template/") || owned.contains($0.key)) && !lacking.contains($0.key) }
        let staging = try await session.stagingFolder()
        for bytes in files.values { try bytes.write(to: staging.appendingPathComponent(BookFiles.digest(bytes))) }
        let digests = files.mapValues { BookFiles.digest($0) }
        let version = TestVersion(content: digests, project: project, photos: photos)
        let revision = try TestVersion.revision(project, photos, digests.mapValues { .digest($0) })
        let record = SyncedRecord(commitId: Self.commit, bookId: Self.id, bookStateRevision: revision, stateDigest: BookFiles.digest(Data("state".utf8)),
                                  localProps: ["one": BookFiles.digest(Data("one".utf8))])
        return StagedVersion(version, basedOn: try self.revision(folder), record: record)
    }

    /// The session does not try again by itself, which on a slow disk could come before the test has closed it.
    var stillClock: BookSaving { ManualClock().timed(.onRequest) }

    func take(_ session: BookSession, _ version: StagedVersion) async throws -> SyncTaken {
        try await RulesCall<SyncTaken>.answer(within: 60) { try await session.takeIn(version) }
    }

    func syncRecord(_ locations: BookLocations? = nil) throws -> [String: Any]? {
        let state = BookClaim.url(Self.id, locations ?? self.locations)
        guard let bytes = try? Data(contentsOf: state.appendingPathComponent("sync/sync.json")) else { return nil }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    }
    /// The synced files, without photos and without what a crash may leave for the next opening to sweep.
    func book(_ folder: URL) throws -> [String: String] {
        try contents(folder).filter { !$0.key.hasPrefix(BookPath.stagingPrefix) && !["assets-meta.json", PullSign.name].contains($0.key) }
    }
    func assertConcluded(_ version: StagedVersion, _ places: BookLocations? = nil, line: UInt = #line) throws {
        let record = try XCTUnwrap(try syncRecord(places), line: line)
        XCTAssertNil(record["pull"], line: line)
        let last = try XCTUnwrap(record["lastSynced"] as? [String: Any], line: line)
        XCTAssertEqual(last["commitId"] as? String, version.record.commitId, line: line)
        XCTAssertEqual(last["bookStateRevision"] as? String, version.record.bookStateRevision, line: line)
        XCTAssertNil(last["localProps"], line: line)
        let state = BookClaim.url(Self.id, places ?? locations)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path + "/sync/staged"), line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path + "/sync/pull-plan.json"), line: line)
    }
    /// The book as it is when `changes` are made to its files by hand.
    func expected(_ folder: URL, _ changes: [String: String?]) throws -> [String: String] {
        var files = try book(folder)
        for (path, text) in changes { files[path] = text.map { BookFiles.digest(Data($0.utf8)) } }
        return files
    }
}

final class BookPullTests: BookPullCase {
    // MARK: - Applied

    func testAVersionIsTakenInAsOneRevision() async throws {
        let folder = try syncedBook(), session = try await open(folder), before = await session.current
        let version = try await staged(session, folder, Self.everything), wanted = try expected(folder, Self.everything)
        let updates = Listener(session.updatesForTest())
        let taken = try await take(session, version), applied = try XCTUnwrap(taken.applied, "\(taken)")
        let changed = Self.everything.keys.sorted()
        XCTAssertEqual(applied.paths, changed)
        XCTAssertEqual(try book(folder), wanted)
        XCTAssertEqual(try revision(folder), version.record.bookStateRevision, "the revision the version was named with")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path + "/template/old"), "nor the folder that is empty now")
        try assertConcluded(version)

        let now = await session.current
        XCTAssertEqual(now.snapshot.revision, applied.snapshot.revision)
        XCTAssertNotEqual(now.snapshot.revision, before.snapshot.revision)
        XCTAssertEqual(now.snapshot.documents["texts/new.md"], Data("New\n".utf8))
        XCTAssertNotNil(now.snapshot.resources["template/parts/new.tsx"])
        XCTAssertNil(now.snapshot.resources["template/old/gone.tsx"])
        XCTAssertFalse(now.hasUnsavedEdits)
        XCTAssertEqual(now.durability.durable, now.snapshot.revision)
        XCTAssertFalse(now.history.canUndo, "it is no step of Undo")
        let event = try await event(session) { if case .reloaded(let revision, let paths) = $0 { return (revision, paths) }; return nil }
        XCTAssertEqual(event.0, applied.snapshot.revision)
        XCTAssertEqual(event.1, changed)

        // The session goes on: nothing it left looks like a change from outside.
        await session.checkOutside()
        try await edit(session, ["texts/new.md": "Edited\n"])
        try await session.save()
        XCTAssertEqual(text(folder, "texts/new.md"), "Edited\n")
        await session.close()
        let revisions = Set(await updates.rest())
        XCTAssertEqual(revisions.count, 3, "opened, synced, edited: \(revisions)")
    }

    func testAVersionThatIsTheBookAlreadyIsOnlyRecorded() async throws {
        let folder = try syncedBook(), session = try await open(folder), before = await session.current.snapshot.revision, files = try contents(folder)
        let version = try await staged(session, folder, [:]), taken = try await take(session, version)
        XCTAssertEqual(taken.applied?.paths, [])
        XCTAssertEqual(taken.applied?.snapshot.revision, before)
        XCTAssertEqual(try contents(folder), files)
        try assertConcluded(version)
        await session.close()
    }

    /// What Electron keeps in the record, this store does not know. Its schemas are strict, so the marker has just its members.
    func testTheMarkerIsElectronsAndTheRestOfTheRecordStays() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        var version = try await staged(session, folder, Self.everything)
        version.previousCommit = "99999999-2222-3333-4444-555555555555"
        version.keepLocal = ["one"]
        let old = #"{"version":1,"enabled":true,"future":[1.50],"abandoned":{"commitId":"x"},"base":"b"}"#
        try BookClaim.put(Data(old.utf8), try stateFolder().path, "sync/sync.json")
        let marked = Box<Data?>(nil), record = try stateFolder().appendingPathComponent("sync/sync.json")
        await session.setProbe { if $0 == .pullMarked { marked.value = try Data(contentsOf: record) } }
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied)
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(marked.value)) as? [String: Any]), pull = try XCTUnwrap(file["pull"] as? [String: Any])
        // `syncStateSchema.pull` of desktop/sync-pull.ts.
        let members: Set<String> = ["targetCommit", "previousCommit", "stateDigest", "bookStateRevision", "templateChanged", "staleOriginals", "keepLocal", "localDigests", "localKeys"]
        XCTAssertEqual(Set(pull.keys), members)
        XCTAssertEqual(pull["targetCommit"] as? String, version.record.commitId)
        XCTAssertEqual(pull["templateChanged"] as? Bool, true)
        XCTAssertEqual(pull["keepLocal"] as? [String], ["one"])
        let after = try Data(contentsOf: record), text = String(decoding: after, as: UTF8.self)
        XCTAssertTrue(text.contains(#""future":[1.50]"#), text)
        let concluded = try XCTUnwrap(try syncRecord())
        XCTAssertEqual(Set(concluded.keys), ["version", "enabled", "future", "base", "lastSynced"])
        let marks = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: try stateFolder().appendingPathComponent("sync/sync-marks.json"))) as? [String: Any])
        XCTAssertEqual(marks["record"] as? String, BookFiles.digest(after), "the marks name their record")
        await session.close()
    }

    // MARK: - Waiting for the user

    func testItWaitsUntilNothingIsOpen() async throws {
        let folder = try syncedBook(), session = try await open(folder), files = try contents(folder)
        let version = try await staged(session, folder, Self.everything)
        let typing = try session.beginEdit(), crop = try session.beginEdit()
        let taking = Task { try await session.takeIn(version) }
        crop.end()
        crop.end()
        // Its turns were free all the time.
        for _ in 0..<50 { await session.checkOutside() }
        XCTAssertEqual(try contents(folder), files)
        XCTAssertNil(try syncRecord())
        typing.end()
        let taken = try await taking.value
        XCTAssertNotNil(taken.applied, "\(taken)")
        await session.close()
    }

    /// What the user typed while the version waited is in the book first, and not lost to it.
    func testWhatWasTypedMeanwhileMakesTheMergeStale() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let typing = try session.beginEdit()
        let taking = Task { try await session.takeIn(version) }
        try await edit(session, ["texts/intro.md": "Typed\n"])
        typing.end()
        let taken = try await taking.value, again = try XCTUnwrap(taken.mergeAgain, "\(taken)")
        XCTAssertEqual(again.snapshot.documents["texts/intro.md"], Data("Typed\n".utf8))
        XCTAssertEqual(again.revision, try revision(folder), "it is saved")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Typed\n")
        XCTAssertEqual(text(folder, "template/index.tsx"), "export default {};\n")
        XCTAssertNil(try syncRecord(), "nothing was marked")
        let history = await session.current.history
        XCTAssertTrue(history.canUndo)
        await session.close()
    }

    func testItCanBeCancelledWhileItWaits() async throws {
        let folder = try syncedBook(), session = try await open(folder), files = try contents(folder), version = try await staged(session, folder, Self.everything)
        let typing = try session.beginEdit()
        let taking = Task { try await session.takeIn(version) }
        for _ in 0..<20 { await Task.yield() }
        taking.cancel()
        do { XCTFail("\(try await taking.value)") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try contents(folder), files)
        XCTAssertNil(try syncRecord())
        typing.end()
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "it can be asked for again")
        await session.close()
    }

    /// The last moment to be cancelled is before the marker. After it, being cancelled changes nothing.
    func testBeingCancelledAtEachSide() async throws {
        for (step, isTaken) in [(SaveStep.pullPrepared, false), (.pullMarked, true)] {
            let folder = try syncedBook("\(step).imageflow"), session = try await open(folder), files = try contents(folder)
            let version = try await staged(session, folder, Self.everything), gate = Gate { $0 == step }
            await session.setProbe(gate.probe)
            let taking = Task { try await session.takeIn(version) }
            _ = try await gate.next()
            taking.cancel()
            gate.open()
            let result = await taking.result
            if isTaken {
                XCTAssertNotNil(try result.get().applied)
                try assertConcluded(version)
            } else {
                guard case .failure(let error) = result, error is CancellationError else { return XCTFail("\(result)") }
                XCTAssertEqual(try contents(folder), files, "also no staging file is left")
                XCTAssertNil(try syncRecord())
            }
            await session.close()
        }
    }

    func testClosingTheBookEndsTheWait() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), typing = try session.beginEdit()
        let taking = Task { try await session.takeIn(version) }
        for _ in 0..<20 { await Task.yield() }
        await session.close()
        let refusal = try await taking.value.refusal
        XCTAssertEqual(refusal, .book(.closed))
        typing.end()
    }

    func testAnEditIsOverWhenItsTokenIsLetGo() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, [:])
        do { _ = try session.beginEdit() }
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied)
        await session.close()
    }

    // MARK: - Edits and saves at the same time

    /// Whatever step the pull is at, an edit submitted then waits, and meets the new book.
    func testAnEditDuringTheHeldTurnMeetsTheNewBook() async throws {
        for step in [SaveStep.pullMarked, .pullPlaced("template/index.tsx"), .looked("project.json"), .pullSettled] {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), old = await session.current.snapshot.revision
            let version = try await staged(session, folder, Self.everything), gate = Gate { $0 == step }
            await session.setProbe(gate.probe)
            let taking = Task { try await session.takeIn(version) }
            _ = try await gate.next()
            let command = try command(["texts/intro.md": "Mine\n"])
            let editing = Task { try await session.apply(command, basedOn: old) }
            try await until("the edit waits") { await session.waiting.edits == 1 }
            gate.open()
            await assertThrows(.staleRevision) { try await editing.value }
            let taken = try await taking.value
            XCTAssertNotNil(taken.applied, "\(taken)")
            XCTAssertEqual(text(folder, "texts/intro.md"), "Synced\n")
            try await edit(session, ["texts/intro.md": "Mine now\n"])
            try await session.save()
            XCTAssertEqual(text(folder, "texts/intro.md"), "Mine now\n")
            await session.close()
        }
    }

    /// The version is staged and checked, and the user edits before the turn is held.
    func testAnEditJustBeforeTheMarkerMakesTheMergeStale() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let gate = Gate { $0 == .pullPrepared }
        await session.setProbe(gate.probe)
        let taking = Task { try await session.takeIn(version) }
        _ = try await gate.next()
        try await edit(session, ["texts/intro.md": "Mine\n"])
        gate.open()
        let taken = try await taking.value, again = try XCTUnwrap(taken.mergeAgain, "\(taken)")
        XCTAssertEqual(again.snapshot.documents["texts/intro.md"], Data("Mine\n".utf8))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine\n")
        XCTAssertNil(try syncRecord())
        await session.close()
    }

    /// Somebody begins to type then: the version waits again.
    func testATextOpenedJustBeforeTheMarkerIsWaitedFor() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let gate = Gate { $0 == .pullPrepared }
        await session.setProbe(gate.probe)
        let taking = Task { try await session.takeIn(version) }
        _ = try await gate.next()
        let typing = try session.beginEdit()
        gate.open()
        for _ in 0..<50 { await session.checkOutside() }
        XCTAssertNil(try syncRecord())
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        typing.end()
        let taken = try await taking.value
        XCTAssertNotNil(taken.applied, "\(taken)")
        await session.close()
    }

    /// A save is under way when the version arrives, and more is edited behind it.
    func testASaveThatEndsLate() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Saved late\n"])
        let gate = Gate { $0 == .synced }
        await session.setProbe(gate.probe)
        let saving = Task { try await session.save() }
        _ = try await gate.next()
        // As the merge would read it: the save has replaced the file already.
        let version = try await staged(session, folder, Self.everything)
        let taking = Task { try await session.takeIn(version) }
        try await until("it waits for the save") { await session.waiting.files == 1 }
        XCTAssertNil(try syncRecord())
        gate.open()
        _ = try await saving.value
        let taken = try await taking.value
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Synced\n")
        let now = await session.current
        XCTAssertFalse(now.hasUnsavedEdits, "the late end of the save did not make the synced text unsaved")
        XCTAssertEqual(now.snapshot.documents["texts/intro.md"], Data("Synced\n".utf8))
        await session.close()

        // And with an edit that the save does not have.
        let second = try syncedBook("Second.imageflow"), other = try await open(second), later = Gate { $0 == .synced }
        try await edit(other, ["texts/intro.md": "Saved late\n"])
        await other.setProbe(later.probe)
        let slow = Task { try await other.save() }
        _ = try await later.next()
        let stale = try await staged(other, second, Self.everything)
        try await edit(other, ["texts/old.md": "Behind it\n", "texts/intro.md": "Behind it\n"])
        let refused = Task { try await other.takeIn(stale) }
        try await until("it waits for the save") { await other.waiting.files == 1 }
        later.open()
        _ = try await slow.value
        let again = try await refused.value
        XCTAssertNotNil(again.mergeAgain, "\(again)")
        XCTAssertEqual(text(second, "texts/intro.md"), "Behind it\n", "it was saved first")
        await other.close()
    }

    func testUnsavedEditsAreSavedFirstAndAFailedSaveStopsIt() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        try await edit(session, ["texts/intro.md": "Unsaved\n"])
        let files = try contents(folder)
        await session.setProbe { if $0 == .checked { throw noSpace } }
        let taken = try await take(session, version)
        XCTAssertEqual(taken.refusal, .book(.diskFull), "\(taken)")
        XCTAssertEqual(try contents(folder), files)
        XCTAssertNil(try syncRecord())
        let now = await session.current
        XCTAssertEqual(now.snapshot.documents["texts/intro.md"], Data("Unsaved\n".utf8))
        XCTAssertTrue(now.hasUnsavedEdits)
        await session.setProbe { _ in }
        let again = try await take(session, version)
        XCTAssertNotNil(again.mergeAgain, "\(again)")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Unsaved\n")
        await session.close()
    }

    // MARK: - Undo

    func testStepsOfChangedFilesAreForgottenAndTheOthersStay() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        for (path, label) in [("texts/intro.md", "Intro 1"), ("texts/old.md", "Old 1"), ("texts/intro.md", "Intro 2"), ("texts/old.md", "Old 2"), ("texts/old.md", "Old 3")] {
            try await edit(session, [path: label], label: label)
        }
        try await session.save()
        let version = try await staged(session, folder, ["texts/intro.md": "Synced\n", "template/index.tsx": "new\n"])
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        var labels: [String?] = []
        while true {
            let history = await session.current.history
            guard history.canUndo else { break }
            labels.append(history.undo)
            _ = try await session.undo()
        }
        XCTAssertEqual(labels, ["Old 3", "Old 2"], "as after a change from outside: what lies beyond a forgotten step is not reachable")
        let now = await session.current.snapshot
        XCTAssertEqual(now.documents["texts/intro.md"], Data("Synced\n".utf8), "Undo does not take the synced text back")
        XCTAssertEqual(now.documents["texts/old.md"], Data("Old 1".utf8))
        await session.close()

        // Only the template: every step stays.
        let second = try syncedBook("Second.imageflow"), other = try await open(second)
        try await edit(other, ["texts/intro.md": "Mine\n"], label: "Mine")
        try await other.save()
        let template = try await staged(other, second, ["template/index.tsx": "new\n"])
        _ = try await take(other, template)
        let history = await other.current.history
        XCTAssertEqual(history.undo, "Mine")
        await other.close()
    }

    func testRevertToLastOpenedKeepsWhatWasSynced() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        try await edit(session, ["texts/old.md": "Mine\n"])
        try await session.save()
        let version = try await staged(session, folder, Self.everything), taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        _ = try await session.revert(to: .opened)
        let documents = await session.current.snapshot.documents
        XCTAssertEqual(documents["texts/intro.md"], Data("Synced\n".utf8))
        XCTAssertEqual(documents["texts/new.md"], Data("New\n".utf8))
        XCTAssertEqual(documents["texts/old.md"], Data("Old\n".utf8))
        await session.close()
    }

    // MARK: - Refused, and nothing changed

    func testWhatIsNotStagedIsRefusedBeforeTheMarker() async throws {
        for path in ["texts/intro.md", "template/index.tsx"] {
            for damage in ["missing", "other"] {
                let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), files = try contents(folder), before = await session.current.snapshot.revision
                let version = try await staged(session, folder, Self.everything), digest = try XCTUnwrap(version.book.content[path])
                let file = try await session.stagingFolder().appendingPathComponent(digest)
                if damage == "missing" { try FileManager.default.removeItem(at: file) } else { try Data("Damaged\n".utf8).write(to: file) }
                let taken = try await take(session, version)
                XCTAssertEqual(taken.refusal, .notStaged([path]), "\(taken)")
                XCTAssertEqual(try contents(folder), files)
                XCTAssertNil(try syncRecord())
                let now = await session.current
                XCTAssertEqual(now.snapshot.revision, before)
                try await edit(session, ["texts/intro.md": "The book is as usable as before"])
                await session.close()
            }
        }
    }

    func testAVersionThatIsNotWhatItSaysIsRefused() async throws {
        let folder = try syncedBook(), session = try await open(folder), files = try contents(folder)
        let good = try await staged(session, folder, Self.everything)
        var record = good.record
        record.bookStateRevision = BookFiles.digest(Data())
        let misnamed = StagedVersion(good.book, basedOn: good.basedOn, record: record)
        guard case .invalid? = try await take(session, misnamed).refusal else { return XCTFail("its revision is another one") }
        record = good.record
        record.commitId = "no id"
        guard case .invalid? = try await take(session, StagedVersion(good.book, basedOn: good.basedOn, record: record)).refusal else { return XCTFail("Electron could not read it") }

        let other = Self.newProject().replacingOccurrences(of: Self.id, with: UUID().uuidString.lowercased())
        let foreign = try await staged(session, folder, ["project.json": other])
        let refusal = try await take(session, foreign).refusal
        XCTAssertEqual(refusal, .otherBook)

        for path in ["../out.md", "photos/one.jpg", "texts/.DS_Store", "template//x", "project.json"] {
            var book = try XCTUnwrap(good.book as? TestVersion)
            book.content[path] = BookFiles.digest(Data())
            let refusal = try await take(session, StagedVersion(book, basedOn: good.basedOn, record: good.record)).refusal
            XCTAssertEqual(refusal, .cannotHold([path]))
        }
        // The rules of the app have the last word.
        let refused = try await staged(session, folder, ["project.json": Self.newProject("rules-refuse")])
        let taken = try await take(session, refused)
        XCTAssertNotNil(taken.refusal, "\(taken)")
        XCTAssertEqual(try contents(folder), files)
        XCTAssertNil(try syncRecord())
        await session.close()
    }

    func testNamesTheVolumeCannotHoldAreRefused() async throws {
        let folder = try syncedBook(), session = try await open(folder), files = try contents(folder)
        let folderAndFile = try await staged(session, folder, ["template/a": "file", "template/a/b": "in it"])
        let refusal = try await take(session, folderAndFile).refusal
        guard case .cannotHold? = refusal else { return XCTFail("\(String(describing: refusal))") }
        if pathconf(folder.path, _PC_CASE_SENSITIVE) != 1 {
            let twice = try await staged(session, folder, ["template/A.css": "1", "template/a.css": "2"])
            guard case .cannotHold? = try await take(session, twice).refusal else { return XCTFail("two names in one") }
        }
        XCTAssertEqual(try contents(folder), files)
        await session.close()
    }

    func testAConflictAndAReadOnlyBookAreRefused() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        try await edit(session, ["texts/intro.md": "Mine\n"])
        try write("Theirs\n", folder, "texts/intro.md")
        await session.checkOutside()
        let refusal = try await take(session, version).refusal
        XCTAssertEqual(refusal, .book(.unresolvedConflict(["texts/intro.md"])))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs\n")
        await session.abandon()
        let reader = try await open(folder, access: .readOnly), readOnly = try await take(reader, version).refusal
        XCTAssertEqual(readOnly, .book(.readOnly))
        await reader.close()
    }

    /// Without the text the book would look as if it had been deleted here.
    func testATextThatCannotBeReadStopsIt() async throws {
        let folder = try syncedBook()
        guard try keepsPermissions(), getuid() != 0 else { throw XCTSkip("everything can be read here") }
        let session = try await open(folder), version = try await staged(session, folder, Self.everything), file = folder.path + "/template/index.tsx"
        chmod(file, 0)
        let taken = try await take(session, version)
        chmod(file, 0o644)
        XCTAssertNotNil(taken.refusal, "\(taken)")
        XCTAssertNil(try syncRecord())
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        await session.close()
    }

    // MARK: - Missing is not deleted

    func testATextTheVersionRefersToAndLacksStays() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        let version = try await staged(session, folder, Self.everything, lacking: ["texts/intro.md"])
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n", "it was missing on the Mac that sent the version; that is no deletion")
        XCTAssertEqual(text(folder, "texts/new.md"), "New\n")
        await session.close()
    }

    /// On a volume that takes both names for one, the version refers to the file that is here.
    func testATextTheVersionLacksUnderAnotherCaseStays() async throws {
        let folder = try syncedBook()
        guard pathconf(folder.path, _PC_CASE_SENSITIVE) != 1 else { throw XCTSkip("this volume tells them apart") }
        let session = try await open(folder)
        let version = try await staged(session, folder, ["project.json": Self.newProject(texts: #""intro": "texts/Intro.md""#)], lacking: ["texts/Intro.md"])
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")
        await session.close()
    }

    func testATextTheVersionNoLongerRefersToGoes() async throws {
        let folder = try syncedBook(), session = try await open(folder)
        let version = try await staged(session, folder, ["project.json": Self.newProject(texts: #""new": "texts/new.md""#), "texts/new.md": "New\n"])
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertNil(text(folder, "texts/intro.md"))
        XCTAssertEqual(text(folder, "texts/old.md"), "Old\n", "one that the book did not refer to before is not the sync's")
        XCTAssertEqual(text(folder, "photos/one.jpg"), "not really a photo")
        let now = await session.current.snapshot
        XCTAssertNil(now.documents["texts/intro.md"])
        await session.close()
    }

    func testAStaleOriginalGoesOnlyIfItIsTheOneThatIsMeant() async throws {
        for isMeant in [true, false] {
            let folder = try syncedBook("\(isMeant).imageflow"), session = try await open(folder)
            var version = try await staged(session, folder, Self.everything)
            let known = isMeant ? "not really a photo" : "another photo"
            version.staleOriginals = ["photos/one.jpg": BookFiles.digest(Data(known.utf8))]
            version.pictureFacts = ["one": Data(#"{"width":1}"#.utf8)]
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.applied, "\(taken)")
            XCTAssertEqual(text(folder, "photos/one.jpg") == nil, isMeant)
            XCTAssertEqual(text(folder, "assets-meta.json")?.contains("width"), true)
            await session.close()
        }
    }

    func testANameThatOnlyChangesItsCase() async throws {
        let folder = try syncedBook()
        try write("css", folder, "template/Style.css")
        let session = try await open(folder)
        let version = try await staged(session, folder, ["template/Style.css": nil, "template/style.css": "css", "template/index.tsx": "new\n"])
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertEqual(try BookFiles.names(in: folder.path + "/template").filter { $0.lowercased() == "style.css" }, ["style.css"])
        XCTAssertEqual(try revision(folder), version.record.bookStateRevision)
        await session.close()
    }

    // MARK: - Another program at the same time

    /// Between the check and the marker: nothing is replaced, and the change is part of the next merge.
    func testAFileChangedOutsideBeforeTheMarker() async throws {
        for path in ["texts/intro.md", "template/index.tsx", "template/other.tsx"] {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything)
            let isFirst = Box(true)
            await session.setProbe {
                guard $0 == .pullPrepared, isFirst.value else { return }
                isFirst.value = false
                try Data("Theirs\n".utf8).write(to: folder.appendingPathComponent(path))
            }
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.mergeAgain, "\(path): \(taken)")
            XCTAssertEqual(text(folder, path), "Theirs\n")
            XCTAssertNil(try syncRecord())
            await session.close()
        }
    }

    /// After it the version is finished, at whatever instant the other program writes, and what it wrote is kept and said.
    func testAFileChangedOutsideDuringTheApplyIsKept() async throws {
        let cases: [(SaveStep, String)] = [(.pullMarked, "template/index.tsx"), (.pullMarked, "texts/intro.md"), (.pullMarked, "project.json"), (.pullMarked, "template/old/gone.tsx"),
                                           (.pullMarked, "texts/new.md"), (.pullMarked, "template/parts/new.tsx"), (.looked("texts/intro.md"), "texts/intro.md"),
                                           (.looked("texts/new.md"), "texts/new.md"), (.pullPlaced("template/index.tsx"), "template/index.tsx"),
                                           (.pullSaved, "texts/intro.md")]
        for (step, path) in cases {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything)
            let wanted = try expected(folder, Self.everything), isFirst = Box(true), theirs = Data(Self.project("Theirs").utf8)
            await session.setProbe {
                guard $0 == step, isFirst.value else { return }
                isFirst.value = false
                let file = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try theirs.write(to: file, options: .atomic)
            }
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.applied, "\(step) \(path): \(taken)")
            XCTAssertEqual(try book(folder), wanted, "\(step) \(path)")
            let kept = try await event(session) { if case .notice(.kept(let path, let place)) = $0 { return (path, place) }; return nil }
            XCTAssertEqual(kept.0, path)
            XCTAssertEqual(try Data(contentsOf: kept.1), theirs, "\(step) \(path)")
            await session.close()
            try await visit(folder)
            XCTAssertEqual(try Data(contentsOf: kept.1), theirs, "opening the book does not sweep it")
        }
    }
}

extension BookSession {
    /// The revision of each state.
    nonisolated func updatesForTest() -> AsyncStream<BookRevision> {
        let updates = self.updates
        return AsyncStream { listener in
            Task {
                for await update in updates { listener.yield(update.snapshot.revision) }
                listener.finish()
            }
        }
    }
}

/// A process that ends in the middle, and a disk that fails.
final class BookPullCrashTests: BookPullCase {
    /// The book as it is at every step, opened as if the process had ended there: the old book before the marker, the version after it.
    func testACrashAtEachStepIsFinishedForward() async throws {
        let folder = try syncedBook()
        try write("css", folder, "template/Style.css")
        var changes = Self.everything
        changes["template/Style.css"] = .some(nil)
        changes["template/style.css"] = "css"
        let session = try await open(folder), version = try await staged(session, folder, changes)
        let (old, new) = (try book(folder), try expected(folder, changes)), id = Self.id
        let crashes = Box<[(SaveStep, URL, BookLocations)]>([])
        await session.setProbe { [self] step in
            let (copy, places) = try afterACrash(of: folder, id: id, number: crashes.value.count)
            crashes.value.append((step, copy, places))
        }
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        XCTAssertEqual(try book(folder), new)
        await session.close()

        let steps = crashes.value.map(\.0)
        // The order that everything rests on.
        let order: [SaveStep] = [.pullPrepared, .pullSigned, .pullMarked, .pullPlaced("template/index.tsx"), .recorded, .replaced("project.json"), .pullSaved, .pullRemoved("template/old/gone.tsx"),
                                 .pullSettled, .pullRecorded]
        let places = order.map { steps.firstIndex(of: $0) }
        XCTAssertFalse(places.contains(nil), "\(steps)")
        XCTAssertEqual(places.compactMap { $0 }, places.compactMap { $0 }.sorted(), "\(steps)")
        XCTAssertGreaterThan(steps.count, 25)

        let marked = try XCTUnwrap(steps.firstIndex(of: .pullMarked))
        for (number, (step, copy, places)) in crashes.value.enumerated() {
            if number >= marked && step != .pullRecorded {
                let refusal = await error { try await BookSession.open(copy, locations: places, rules: TestRules(), access: .readOnly) }
                // On HFS+ a manifest that is just being exchanged is noticed first.
                if case .interruptedSave = refusal { XCTAssertFalse(try exchanges(work), "\(step)") } else { XCTAssertEqual(refusal, .unfinishedSync, "\(step)") }
            }
            let session = try await BookSession.open(copy, locations: places, rules: TestRules(), saving: .onRequest), now = await session.current.snapshot
            XCTAssertEqual(try book(copy), number < marked ? old : new, "\(number) \(step)")
            XCTAssertEqual(now.documents["texts/intro.md"], Data((number < marked ? "Hello\n" : "Synced\n").utf8), "\(step)")
            XCTAssertEqual(session.openNotices, [], "\(step)")
            if number < marked { XCTAssertNil(try syncRecord(places)) } else {
                try assertConcluded(version, step == .pullRecorded ? nil : places)
                XCTAssertEqual(try revision(copy), version.record.bookStateRevision)
            }
            let staging = try BookFiles.names(in: copy.path).filter { $0.hasPrefix(".imageflow") }
            XCTAssertEqual(staging, [], "\(step)")
            await session.close()
        }
    }

    /// On volumes that cannot exchange two files, or not even move one to a free name only.
    func testOnOtherVolumes() async throws {
        for way in BookSaver.Way.allCases {
            let folder = try syncedBook("\(way).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything)
            await session.setWay(way)
            let isBroken = Box(true)
            await session.setProbe { if $0 == .replaced("photos.json"), isBroken.value { throw Injected() } }
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.unfinished, "\(way): \(taken)")
            isBroken.value = false
            await session.checkOutside()
            XCTAssertEqual(try book(folder), new, "\(way)")
            try assertConcluded(version)
            await session.close()
        }
    }

    /// The opening that finishes it is cut off as well, at each of its own steps, and the next one goes on from there.
    func testACrashWhileItIsFinished() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything), id = Self.id
        let first = Box<(URL, BookLocations)?>(nil)
        await session.setProbe { [self] step in if step == .pullMarked { first.value = try afterACrash(of: folder, id: id, number: 1000) } }
        _ = try await take(session, version)
        await session.close()
        let (cut, places) = try XCTUnwrap(first.value)

        let count = Box(0)
        // Only counts: nothing of it reaches the disk that is used below.
        for stop in 0..<100 {
            let copy = work.appendingPathComponent("again-\(stop).imageflow"), books = states("again-\(stop)")
            try FileManager.default.copyItem(at: cut, to: copy)
            try FileManager.default.copyItem(at: places.books, to: books)
            let own = BookLocations(books: books), state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, own)))
            var home = try XCTUnwrap(try BookHome.read(state))
            (home.path, home.folder) = (copy.path, try FolderIdentity(copy.path))
            try home.write(state.path)
            count.value = 0
            // What the store does after an error in a run is just to stop, as a crash does, but for the save journal, which takes the files back.
            let resumed = Result {
                try PullRun.resume(copy.path, own) { _ in
                    count.value += 1
                    if count.value == stop + 1 { throw Injected() }
                }
            }
            let session = try await BookSession.open(copy, locations: own, rules: TestRules(), saving: .onRequest)
            XCTAssertEqual(try book(copy), new, "\(stop)")
            try assertConcluded(version, own)
            await session.close()
            if case .success = resumed, count.value <= stop {
                XCTAssertGreaterThan(stop, 15)
                return
            }
        }
        XCTFail("it never ended")
    }

    /// Each call of the system fails once, in turn (in a normal run, some of them). The answer always says how the book is: as before, or on its way.
    func testAnErrorOfTheDiskAtEachCall() async throws {
        var (refused, unfinished) = (0, 0)
        // It is not to be finished behind the test's back.
        var saving = BookSaving.onRequest
        saving.watches = false
        for number in stride(from: 0, to: 5000, by: isFullRun ? 3 : 41) {
            let folder = try syncedBook("\(number).imageflow"), session = try await open(folder, saving: saving), before = try book(folder)
            let version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything), seen = Box(0)
            let taken = try await BookFiles.$fault.withValue({ _, _ in
                seen.value += 1
                return seen.value == number + 1 ? EIO : nil
            }) { try await session.takeIn(version) }
            if taken.refusal != nil {
                refused += 1
                XCTAssertEqual(try book(folder), before, "\(number)")
                XCTAssertNil(try syncRecord()?["pull"], "\(number)")
                try await edit(session, ["texts/intro.md": "Goes on"])
                await session.close()
            } else if taken.unfinished != nil {
                unfinished += 1
                let marked = try PullPlan.marked(in: XCTUnwrap(StateFolder(existing: try stateFolder())))
                // Or it is recorded as done, and only that the disk has it is not known.
                XCTAssertTrue(try marked != nil || syncRecord()?["lastSynced"] != nil, "\(number)")
                let refused = await error { try await self.edit(session, ["texts/intro.md": "Not now"]) }
                guard case .syncStuck? = refused else { return XCTFail("\(number): \(String(describing: refused))") }
                // Half of them are finished by the session, the others by the next opening.
                if number.isMultiple(of: 2) { await session.checkOutside() }
                let now = await session.current
                if number.isMultiple(of: 2) { XCTAssertEqual(now.snapshot.documents["texts/new.md"], Data("New\n".utf8)) }
                await session.close()
                try await visit(folder)
                XCTAssertEqual(try book(folder), new, "\(number)")
                try assertConcluded(version)
            } else {
                XCTAssertNotNil(taken.applied, "\(number): \(taken)")
                XCTAssertEqual(try book(folder), new)
                await session.close()
                if seen.value <= number { break }
            }
        }
        XCTAssertGreaterThan(refused, 3)
        XCTAssertGreaterThan(unfinished, 3)
    }

    /// A session that saves by itself also finishes by itself, and takes no edit meanwhile.
    func testTheSessionTriesAgain() async throws {
        let folder = try syncedBook(), book = try await opened(folder), session = book.session, version = try await staged(session, folder, Self.everything)
        let old = await session.current.snapshot.revision, isBroken = Box(true)
        await session.setProbe { if case .pullPlaced = $0, isBroken.value { throw noSpace } }
        let taken = try await take(session, version)
        XCTAssertEqual(taken.unfinished, .diskFull, "\(taken)")
        let now = await session.current
        XCTAssertEqual(now.snapshot.revision, old, "the user still sees the book before")
        XCTAssertEqual(now.durability.problem, .syncStuck(.diskFull))
        XCTAssertNil(now.durability.durable)
        await assertThrows(.syncStuck(.diskFull)) { try await self.edit(session, ["texts/intro.md": "Not now"]) }
        await assertThrows(.syncStuck(.diskFull)) { try await session.copy(to: self.work.appendingPathComponent("Copy.imageflow")) }
        try await book.clock.sleeper(for: 2)
        book.clock.advance(2)
        try await book.clock.sleeper(for: 5)
        isBroken.value = false
        book.clock.advance(5)
        _ = try await book.events.first { if case .reloaded = $0 { return true }; return false }
        let after = await session.current
        XCTAssertEqual(after.snapshot.documents["texts/intro.md"], Data("Synced\n".utf8))
        XCTAssertNil(after.durability.problem)
        XCTAssertEqual(after.durability.durable, after.snapshot.revision)
        try assertConcluded(version)
        try await edit(session, ["texts/intro.md": "Now\n"])
        let closed = try await closes(session)
        XCTAssertEqual(closed, .closed)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Now\n")
    }

    /// A program changed files of the version while the book was closed half-way. The version is finished, and theirs is kept.
    func testAFileChangedAfterTheCrash() async throws {
        for path in ["texts/intro.md", "template/index.tsx", "project.json"] {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder, saving: stillClock), version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything)
            await session.setProbe { if $0 == .pullPlaced("template/index.tsx") { throw Injected() } }
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.unfinished, "\(taken)")
            await session.close()
            let theirs = Self.project("Theirs")
            try write(theirs, folder, path)
            let notices = try await visit(folder).notices
            XCTAssertEqual(try book(folder), new, path)
            guard case .kept(let named, let place)? = notices.first, notices.count == 1 else { XCTFail("\(notices)"); continue }
            XCTAssertEqual(named, path)
            XCTAssertEqual(try String(contentsOf: place, encoding: .utf8), theirs)
        }
    }

    /// A plan without its marker, left by a process that ended just before it, says nothing. Nor does it beside a marker of Electron's.
    func testAMarkerThatIsNotOursIsNotFinished() async throws {
        let folder = try syncedBook(), session = try await open(folder, saving: stillClock), version = try await staged(session, folder, Self.everything), files = try contents(folder)
        await session.setProbe { if $0 == .pullMarked { throw Injected() } }
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.unfinished)
        await session.close()
        let record = try stateFolder().appendingPathComponent("sync/sync.json"), ours = try Data(contentsOf: record)
        // The same pull, written by Electron: one more space is enough.
        try Data(String(decoding: ours, as: UTF8.self).replacingOccurrences(of: "\"pull\":{", with: "\"pull\":{ ").utf8).write(to: record)
        for access in [BookAccess.edit, .readOnly] { await assertThrows(.unfinishedSync) { try await self.open(folder, access: access) } }
        XCTAssertEqual(try contents(folder).filter { !$0.key.hasPrefix(BookPath.stagingPrefix) }, files)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try stateFolder().path + "/sync/staged"), "what Electron would finish it from")

        try Data("{\"version\":1}".utf8).write(to: record)
        try await visit(folder)
        XCTAssertEqual(try book(folder), files, "a plan alone")
        try ours.write(to: record)
        try await visit(folder)
        try assertConcluded(version)
    }

    /// The staged file is gone or damaged after the marker. The book is not shown as if it were whole.
    func testAStagedFileLostAfterTheMarker() async throws {
        let folder = try syncedBook(), session = try await open(folder, saving: stillClock), version = try await staged(session, folder, Self.everything)
        await session.setProbe { if $0 == .pullMarked { throw Injected() } }
        _ = try await take(session, version)
        await session.close()
        let digest = try XCTUnwrap(version.book.content["texts/intro.md"]), file = try stateFolder().appendingPathComponent("sync/staged/" + digest), bytes = try Data(contentsOf: file)
        try Data("Damaged\n".utf8).write(to: file)
        await assertThrows(.unfinishedSync) { try await self.open(folder) }
        try bytes.write(to: file)
        try await visit(folder)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Synced\n")
        try assertConcluded(version)
    }

    // MARK: - The folder without its state

    /// The book as a process that ended at `step` leaves it, and what it was and was to be.
    private func cut(_ step: SaveStep, _ name: String = UUID().uuidString) async throws -> (folder: URL, places: BookLocations, version: StagedVersion, old: [String: String], new: [String: String]) {
        let folder = try syncedBook(name + ".imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let (old, new) = (try book(folder), try expected(folder, Self.everything)), id = Self.id, first = Box<(URL, BookLocations)?>(nil), number = Int.random(in: 10_000...1_000_000_000)
        await session.setProbe { [self] at in if at == step, first.value == nil { first.value = try afterACrash(of: folder, id: id, number: number) } }
        _ = try await take(session, version)
        await session.close()
        let (copy, places) = try XCTUnwrap(first.value)
        return (copy, places, version, old, new)
    }
    private func open(_ folder: URL, at places: BookLocations, _ access: BookAccess = .edit) async throws -> BookSession {
        try await BookSession.open(folder, locations: places, rules: TestRules(), access: access, saving: .onRequest)
    }
    /// With some files of each version, and with none changed yet.
    private static let halfDone: [SaveStep] = [.pullPlaced("template/index.tsx"), .replaced("photos.json"), .pullSaved]

    /// The user moved the folder to another disk before opening it again: it is another folder there, and the old one is gone.
    func testAFolderThatWasMovedToAnotherDiskIsFinishedThere() async throws {
        guard try findsFolders() else { throw XCTSkip("it cannot be told here that the old folder is gone: this one is refused, as a copy is") }
        for step in Self.halfDone + [.pullMarked, .pullSettled] {
            let (folder, places, version, _, new) = try await cut(step), moved = work.appendingPathComponent("moved-\(UUID()).imageflow")
            try FileManager.default.copyItem(at: folder, to: moved)
            try FileManager.default.removeItem(at: folder)
            await assertThrows(.unfinishedSync) { if step != .pullMarked && step != .pullSettled { _ = try await self.open(moved, at: places, .readOnly) } else { throw BookError.unfinishedSync } }
            let session = try await open(moved, at: places), question = await session.question, id = await session.bookID
            // The one of every book that is new here, and not whether this is the book that was moved.
            XCTAssertEqual(question?.kind, .unseen, "\(step)")
            XCTAssertEqual(id, Self.id)
            XCTAssertEqual(try book(moved), new, "\(step)")
            XCTAssertNil(try PullSign.read(moved.path))
            try assertConcluded(version, places)
            await session.close()
        }
    }

    /// The state is the original's. A copy of the mixture is refused; one in which nothing was changed, or everything, is a book like any copy.
    func testACopyBesideTheOriginal() async throws {
        for step in Self.halfDone + [.pullMarked, .pullSettled] {
            let (folder, places, version, old, new) = try await cut(step), copy = work.appendingPathComponent("copy-\(UUID()).imageflow")
            try FileManager.default.copyItem(at: folder, to: copy)
            if Self.halfDone.contains(step) {
                for access in [BookAccess.readOnly, .edit, .edit] { await assertThrows(.unfinishedSync) { try await self.open(copy, at: places, access) } }
            } else {
                let session = try await open(copy, at: places), id = await session.bookID
                XCTAssertNotEqual(id, Self.id)
                XCTAssertEqual(try book(copy), step == .pullMarked ? old : new)
                XCTAssertNil(try PullSign.read(copy.path))
                await session.close()
            }
            // The original is finished as ever.
            let session = try await open(folder, at: places)
            XCTAssertEqual(try book(folder), new, "\(step)")
            try assertConcluded(version, places)
            await session.close()
        }
    }

    /// Another Mac, or one whose state was lost, knows only what is in the folder.
    func testAFolderOnAnotherMac() async throws {
        for step in Self.halfDone + [.pullSigned, .pullMarked, .pullSettled] {
            let (folder, _, _, old, new) = try await cut(step), elsewhere = BookLocations(books: states("other-mac-\(UUID())"))
            let files = try contents(folder)
            if Self.halfDone.contains(step) {
                for access in [BookAccess.readOnly, .edit, .edit] { await assertThrows(.unfinishedSync) { try await self.open(folder, at: elsewhere, access) } }
                XCTAssertEqual(try contents(folder), files, "nothing was changed")
            } else {
                let reader = try await open(folder, at: elsewhere, .readOnly)
                await reader.close()
                XCTAssertEqual(try contents(folder), files)
                let session = try await open(folder, at: elsewhere)
                XCTAssertEqual(try book(folder), step == .pullSettled ? new : old, "\(step)")
                XCTAssertNil(try PullSign.read(folder.path), "it is edited from here on")
                await session.close()
            }
        }
        // One that cannot be read says that something is wrong, and not what.
        let (folder, _, _, _, _) = try await cut(.pullMarked), elsewhere = BookLocations(books: states("other-mac"))
        try write("{", folder, PullSign.name)
        await assertThrows(.unfinishedSync) { try await self.open(folder, at: elsewhere) }
    }

    /// The process ended between the sign and the marker. Then the book is what it is, also if it was changed since.
    func testASignThatWasLeftOver() async throws {
        let (folder, places, _, _, _) = try await cut(.pullSigned)
        XCTAssertNotNil(try PullSign.read(folder.path))
        try write("Mine\n", folder, "texts/intro.md")
        let reader = try await open(folder, at: places, .readOnly)
        await reader.close()
        let session = try await open(folder, at: places)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Mine\n")
        XCTAssertNil(try PullSign.read(folder.path))
        await session.close()
    }

    /// `project.json` got its id from another Mac while the book was open, so the state on this one still has the name from before.
    func testABookThatGotItsIDWhileItWasOpen() async throws {
        let folder = try syncedBook(), id = Self.id
        try write(Self.project("Before", id: nil), folder, "project.json")
        let session = try await open(folder, saving: stillClock)
        try write(Self.project("Before", id: id), folder, "project.json")
        await session.checkOutside()
        let taken = await session.bookID
        XCTAssertEqual(taken, id)
        let version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything)
        await session.setProbe { if $0 == .pullSaved { throw Injected() } }
        let unfinished = try await take(session, version).unfinished
        XCTAssertNotNil(unfinished)
        await session.close()
        try await visit(folder)
        XCTAssertEqual(try book(folder), new)
        try assertConcluded(version)
    }

    // MARK: - A sign that is no longer true

    /// The mixture is another Mac's or this one's only as long as nobody knows better.
    private func assertOpensElsewhere(_ folder: URL, _ text: String, line: UInt = #line) async throws {
        let elsewhere = BookLocations(books: states("other-mac-\(UUID())"))
        for access in [BookAccess.readOnly, .edit] {
            let session = try await open(folder, at: elsewhere, access), found = await session.current.snapshot.documents["texts/intro.md"]
            XCTAssertEqual(found, Data(text.utf8), line: line)
            await session.close()
        }
    }

    /// The sign cannot be removed when the pull ends. The next save, look or close does it, before an edit makes the folder look like a mixture.
    func testASignThatCouldNotBeRemovedGoesLater() async throws {
        for way in ["save", "look", "close"] {
            let folder = try syncedBook(way + ".imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything), sign = folder.path + "/" + PullSign.name
            let taken = try await BookFiles.$fault.withValue({ call, path in call == .remove && path == sign ? EIO : nil }) { try await session.takeIn(version) }
            XCTAssertNotNil(taken.applied, "\(taken)")
            XCTAssertNotNil(try PullSign.read(folder.path))
            // What is staged for the next version stays.
            let next = try await session.stagingFolder().appendingPathComponent("next")
            try Data("next".utf8).write(to: next)
            var expected = "Synced\n"
            switch way {
            case "save":
                expected = "Edited\n"
                try await edit(session, ["texts/intro.md": expected])
                let isFirst = Box<Bool?>(nil)
                await session.setProbe { step in if isFirst.value == nil { isFirst.value = try PullSign.read(folder.path) == nil } }
                try await session.save()
                XCTAssertEqual(isFirst.value, true, "it goes before the edit is on the disk")
                await session.setProbe { _ in }
            case "look": await session.checkOutside()
            default: await session.close()
            }
            XCTAssertNil(try PullSign.read(folder.path), way)
            XCTAssertTrue(FileManager.default.fileExists(atPath: next.path), way)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try stateFolder().path + "/sync/pull-plan.json"), way)
            await session.close()
            try await assertOpensElsewhere(folder, expected)
        }
    }

    /// The process ended between the sign and the marker, a text was changed since, and the folder went to another disk.
    func testASignWithoutItsMarkerInAFolderThatWasMoved() async throws {
        guard try findsFolders() else { throw XCTSkip("it cannot be told here that the old folder is gone") }
        for access in [BookAccess.readOnly, .edit] {
            let (folder, places, _, _, _) = try await cut(.pullSigned), moved = work.appendingPathComponent("moved-\(UUID()).imageflow")
            try write("Mine\n", folder, "texts/intro.md")
            // While the old folder is there, the other is a copy, and could be one of a mixture.
            try FileManager.default.copyItem(at: folder, to: moved)
            await assertThrows(.unfinishedSync) { try await self.open(moved, at: places, access) }
            try FileManager.default.removeItem(at: folder)
            let session = try await open(moved, at: places, access), found = await session.current.snapshot.documents["texts/intro.md"]
            XCTAssertEqual(found, Data("Mine\n".utf8))
            XCTAssertEqual(try PullSign.read(moved.path) == nil, access == .edit)
            await session.close()
        }
    }

    /// The pull has ended and its plan is gone. Then something brings the sign back: a sync of files, a backup.
    func testASignThatComesBack() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), sign = Box<Data?>(nil), place = folder.appendingPathComponent(PullSign.name)
        await session.setProbe { if $0 == .pullMarked { sign.value = try Data(contentsOf: place) } }
        let taken = try await take(session, version)
        XCTAssertNotNil(taken.applied, "\(taken)")
        try await edit(session, ["texts/intro.md": "Edited\n"])
        try await session.save()
        let bytes = try XCTUnwrap(sign.value)
        try bytes.write(to: place)
        await session.checkOutside()
        XCTAssertNil(try PullSign.read(folder.path), "the open session takes it away")
        let problem = await session.current.durability.problem
        XCTAssertNil(problem)
        // Another version, so that it is not the last one.
        await session.setProbe { _ in }
        let next = try await staged(session, folder, ["texts/new.md": "Newer\n"]), again = try await take(session, next)
        XCTAssertNotNil(again.applied, "\(again)")
        await session.close()
        try bytes.write(to: place)
        for access in [BookAccess.readOnly, .edit] {
            let session = try await open(folder, access: access)
            await session.close()
        }
        XCTAssertNil(try PullSign.read(folder.path))
        XCTAssertEqual(text(folder, "texts/intro.md"), "Edited\n")
        try await assertOpensElsewhere(folder, "Edited\n")
    }

    /// A backup was made while the folder was half of each. The pull has ended since, and the backup is brought back: what it holds is no version, whatever this Mac knows of the pull.
    func testABackupOfAMixtureIsNoBook() async throws {
        for isNewFolder in [false, true] {
            let (folder, places, _, old, new) = try await cut(.pullSaved), backup = work.appendingPathComponent("backup-\(UUID())")
            let mixed = try book(folder), files = FileManager.default
            XCTAssertNotEqual(mixed, old)
            XCTAssertNotEqual(mixed, new)
            try files.copyItem(at: folder, to: backup)
            let first = try await open(folder, at: places)
            XCTAssertEqual(try book(folder), new)
            await first.close()
            if isNewFolder {
                try files.removeItem(at: folder)
                try files.copyItem(at: backup, to: folder)
            } else {
                for name in try files.contentsOfDirectory(atPath: folder.path) { try files.removeItem(at: folder.appendingPathComponent(name)) }
                for name in try files.contentsOfDirectory(atPath: backup.path) { try files.copyItem(at: backup.appendingPathComponent(name), to: folder.appendingPathComponent(name)) }
            }
            for access in [BookAccess.readOnly, .edit] { await assertThrows(.unfinishedSync) { try await self.open(folder, at: places, access) } }
            XCTAssertEqual(try book(folder), mixed)
            XCTAssertNotNil(try PullSign.read(folder.path))
            // With an edit since it is neither, as before.
            try write("Mine\n", folder, "texts/intro.md")
            let session = try await open(folder, at: places)
            XCTAssertNil(try PullSign.read(folder.path))
            await session.close()
        }
    }

    /// The backup is of the instant between the two renames of one file: the old one is aside, and nothing is in its place.
    func testABackupFromBetweenTwoRenamesIsNoBook() async throws {
        for isNewFolder in [false, true] {
            let (folder, places, _, _, new) = try await cut(.pullMarked), backup = work.appendingPathComponent("backup-\(UUID())"), files = FileManager.default
            let state = try XCTUnwrap(BookClaim.existing(folder.path, places)?.0), plan = try XCTUnwrap(PullPlan.kept(in: state))
            let file = try XCTUnwrap(plan.resources.first { file in
                guard file.before != nil, file.after != nil else { return false }
                return (try? BookContent.digest(of: folder.path + "/" + file.path)) == file.before
            })
            try files.moveItem(atPath: folder.path + "/" + file.path, toPath: folder.path + "/" + file.aside)
            let mixed = try book(folder)
            try files.copyItem(at: folder, to: backup)
            let first = try await open(folder, at: places)
            XCTAssertEqual(try book(folder), new)
            await first.close()
            if isNewFolder {
                try files.removeItem(at: folder)
                try files.copyItem(at: backup, to: folder)
            } else {
                for name in try files.contentsOfDirectory(atPath: folder.path) { try files.removeItem(at: folder.appendingPathComponent(name)) }
                for name in try files.contentsOfDirectory(atPath: backup.path) { try files.copyItem(at: backup.appendingPathComponent(name), to: folder.appendingPathComponent(name)) }
            }
            for access in [BookAccess.readOnly, .edit] { await assertThrows(.unfinishedSync) { try await self.open(folder, at: places, access) } }
            XCTAssertEqual(try book(folder), mixed)
            XCTAssertNotNil(try PullSign.read(folder.path))
        }
    }

    /// The same of a copy that was made during the pull, when the original is deleted later: this Mac knows that the pull of the original has ended, but not in this folder.
    func testACopyOfAMixtureWhoseOriginalIsGone() async throws {
        guard try findsFolders() else { throw XCTSkip("it cannot be told here that the old folder is gone") }
        let (folder, places, _, _, new) = try await cut(.pullSaved), copy = work.appendingPathComponent("copy-\(UUID()).imageflow")
        try FileManager.default.copyItem(at: folder, to: copy)
        let mixed = try book(copy), first = try await open(folder, at: places)
        XCTAssertEqual(try book(folder), new)
        await first.close()
        try FileManager.default.removeItem(at: folder)
        for access in [BookAccess.readOnly, .edit] { await assertThrows(.unfinishedSync) { try await self.open(copy, at: places, access) } }
        XCTAssertEqual(try book(copy), mixed)
        XCTAssertNotNil(try PullSign.read(copy.path))
    }

    /// Only how an accent is written changes in a name of the template. The folder is whole when the old spelling is gone.
    func testANameSpelledAnewIsNoMixture() async throws {
        let (old, new) = ("template/caf\u{e9}.css", "template/cafe\u{301}.css")
        let folder = try syncedBook()
        // Foundation would spell the name in its own way.
        func make(_ path: String) throws { try BookFiles.writeDurably(Data("css".utf8), to: folder.path + "/" + path, mode: 0o644) }
        try make(old)
        guard try PullRun.isListed(old, in: folder.path, exactly: true) else { throw XCTSkip("the volume has a spelling of its own") }
        // Swift takes the two names for one, so that this version is written down by hand.
        let digest = BookFiles.digest(Data("css".utf8)), text = BookFiles.digest(Data("Hello\n".utf8)), later = BookFiles.digest(Data("Synced\n".utf8))
        func file(_ path: String, _ before: String?, _ after: String?) -> PullPlan.File { PullPlan.File(path: path, before: before, after: after, aside: BookPath.kept()) }
        let record = SyncedRecord(commitId: Self.commit, bookId: nil, bookStateRevision: digest, stateDigest: digest)
        let plan = PullPlan(marker: digest, resources: [file(new, nil, digest), file(old, digest, nil)], documents: [file("texts/intro.md", text, later)], facts: [:], synced: record)
        try PullSign(plan, in: folder.path).write(to: folder.path)
        XCTAssertEqual(try PullSign.standing(of: folder.path, state: nil), .whole, "before")
        try write("Synced\n", folder, "texts/intro.md")
        XCTAssertEqual(try PullSign.standing(of: folder.path, state: nil), .mixed)
        XCTAssertTrue(BookFiles.remove(folder.path + "/" + old))
        XCTAssertEqual(try PullSign.standing(of: folder.path, state: nil), .mixed)
        try make(new)
        guard try PullRun.isListed(new, in: folder.path, exactly: true) else { throw XCTSkip("the volume has a spelling of its own") }
        XCTAssertEqual(try PullSign.standing(of: folder.path, state: nil), .whole, "after")
    }

    // MARK: - Where only the user can say more

    /// The state is here, and the disk of the folder it was begun in does not come back.
    func testAFolderWhoseOldPlaceIsUnknownIsFinishedWhenTheUserSaysSo() async throws {
        for step in Self.halfDone {
            let (folder, places, version, _, new) = try await cut(step), moved = work.appendingPathComponent("moved-\(UUID()).imageflow"), last = URL(fileURLWithPath: folder.path, isDirectory: true)
            try FileManager.default.moveItem(at: folder, to: moved)
            let state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(Self.id, places)))
            var home = try XCTUnwrap(try BookHome.read(state))
            home.folder = FolderIdentity(volume: "00000000-1111-2222-3333-444444444444", inode: home.folder.inode, birth: home.folder.birth)
            try home.write(state.path)
            let files = try contents(moved)
            for access in [BookAccess.readOnly, .edit] { await assertThrows(.unfinishedSyncElsewhere(last)) { try await self.open(moved, at: places, access) } }
            XCTAssertEqual(try contents(moved), files, "nothing was changed")
            XCTAssertNotNil(try PullPlan.marked(in: state))

            let session = try await BookSession.open(moved, locations: places, rules: TestRules(), finishingSyncHere: true, saving: .onRequest), id = await session.bookID
            XCTAssertEqual(id, Self.id)
            XCTAssertEqual(try book(moved), new, "\(step)")
            XCTAssertNil(try PullSign.read(moved.path))
            try assertConcluded(version, places)
            await session.close()
            // From here on it is a book like any other.
            let next = try await open(moved, at: places), question = await next.question
            XCTAssertNotEqual(question?.kind, .moved(lastSeen: last, diskConnected: false))
            await next.close()
        }
    }

    /// `finishingSyncHere` is for a folder that was moved. It takes nothing from an original that is there, and nothing from a book that needs no such thing.
    func testFinishingHereDoesNotTakeAnOriginalsState() async throws {
        let (folder, places, version, _, new) = try await cut(.pullSaved), copy = work.appendingPathComponent("copy.imageflow")
        try FileManager.default.copyItem(at: folder, to: copy)
        func finish(_ folder: URL) async throws -> BookSession { try await BookSession.open(folder, locations: places, rules: TestRules(), finishingSyncHere: true, saving: .onRequest) }
        await assertThrows(.unfinishedSync) { try await finish(copy) }
        let session = try await finish(folder)
        XCTAssertEqual(try book(folder), new)
        try assertConcluded(version, places)
        await session.close()
    }

    /// No Mac is left that can finish it: the mixture is opened as another book, and nothing of the folder is touched.
    func testACopyOfAFolderThatNobodyCanFinish() async throws {
        let (folder, places, _, _, _) = try await cut(.replaced("photos.json")), elsewhere = BookLocations(books: states("other-mac")), target = work.appendingPathComponent("Rescued.imageflow")
        // What the pull had moved aside, and not looked at yet.
        let aside = BookPath.kept()
        try write("the only one", folder, aside)
        let files = try contents(folder)
        await assertThrows(.unfinishedSync) { try await self.open(folder, at: elsewhere) }
        let left = try await BookSession.copyUnfinished(folder, to: target, locations: elsewhere)
        XCTAssertTrue(left.contains(target.appendingPathComponent(aside)), "\(left)")
        XCTAssertEqual(try contents(folder), files, "the original is as it was")
        let session = try await open(target, at: elsewhere), id = await session.bookID, question = await session.question
        XCTAssertNotEqual(id, Self.id)
        XCTAssertNil(question)
        XCTAssertEqual(try book(target).filter { $0.key != "project.json" }, try book(folder).filter { $0.key != "project.json" })
        XCTAssertEqual(text(target, aside), "the only one")
        XCTAssertNil(try StateFolder(existing: BookClaim.url(XCTUnwrap(id), elsewhere))?.sync(), "it does not sync")
        try await edit(session, ["texts/intro.md": "Goes on\n"])
        try await session.save()
        await session.close()
        try await assertOpensElsewhere(target, "Goes on\n")
        // Never over something, and not of a book that opens.
        let error = await error { try await BookSession.copyUnfinished(folder, to: target, locations: elsewhere) }
        XCTAssertNil(error, "an error of the system")
        await assertThrows(.nothingToAnswer) { try await BookSession.copyUnfinished(target, to: self.work.appendingPathComponent("None.imageflow"), locations: elsewhere) }
        // The Mac that began it still can.
        let original = try await open(folder, at: places)
        XCTAssertEqual(text(folder, "texts/intro.md"), "Synced\n")
        await original.close()
    }

    /// The process ends when the pull is over, right before the note that the state has a new folder would have been written after it.
    func testACrashAtTheEndInTheNewPlace() async throws {
        guard try findsFolders() else { throw XCTSkip("it cannot be told here that the old folder is gone") }
        let (folder, places, version, _, new) = try await cut(.pullSaved), moved = work.appendingPathComponent("moved-\(UUID()).imageflow")
        try FileManager.default.copyItem(at: folder, to: moved)
        try FileManager.default.removeItem(at: folder)
        let after = states("after"), books = places.books
        _ = try PullRun.resume(moved.path, places) { if $0 == .pullRecorded { try FileManager.default.copyItem(at: books, to: after) } }
        let own = BookLocations(books: after), session = try await open(moved, at: own), question = await session.question, id = await session.bookID
        XCTAssertEqual(id, Self.id)
        XCTAssertEqual(question?.kind, .unseen, "and not that another book was here")
        XCTAssertEqual(try book(moved), new)
        XCTAssertEqual((try syncRecord(own)?["lastSynced"] as? [String: Any])?["commitId"] as? String, version.record.commitId)
        await session.close()
    }

    // MARK: - Files that cannot be changed

    /// Locked in Finder, in a folder without permission, or kept by an access list: refused as long as nothing has been changed, by the name of the file.
    func testAFileThatIsLockedIsRefusedBeforeTheMarker() async throws {
        guard try keepsPermissions() else { throw XCTSkip("nothing is locked here") }
        // By the end the file may be gone.
        func lock(_ path: String, _ isLocked: Bool) { XCTAssertTrue(chflags(path, isLocked ? UInt32(UF_IMMUTABLE) : 0) == 0 || !isLocked) }
        func permit(_ path: String, _ mode: mode_t) { XCTAssertTrue(chmod(path, mode) == 0 || mode == 0o755) }
        let cases: [(name: String, says: String, set: (String) -> Void, undo: (String) -> Void)] = [
            ("template/index.tsx", "template/index.tsx", { lock($0, true) }, { lock($0, false) }),
            ("template/old/gone.tsx", "template/old/gone.tsx", { lock($0, true) }, { lock($0, false) }),
            ("texts/intro.md", "texts/intro.md", { lock($0, true) }, { lock($0, false) }),
            ("template/old", "template/old/gone.tsx", { permit($0, 0o555) }, { permit($0, 0o755) }),
            ("template", "template/index.tsx", { lock($0, true) }, { lock($0, false) }),
        ]
        for (name, says, set, undo) in cases {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything), before = try book(folder), place = folder.path + "/" + name
            set(place)
            defer { undo(place) }
            let refused = try await take(session, version)
            XCTAssertEqual(refused.refusal, .book(.notWritable(says)), "\(name): \(refused)")
            XCTAssertEqual(try book(folder), before)
            XCTAssertNil(try syncRecord()?["pull"])
            XCTAssertNil(try PullSign.read(folder.path))
            try session.beginEdit().end()
            undo(place)
            let applied = try await take(session, version)
            XCTAssertNotNil(applied.applied, "\(applied)")
            await session.close()
        }
    }

    /// It is locked when the marker is there already. Everybody is told which file, and the pull ends when it is unlocked.
    func testAFileThatIsLockedAfterTheMarkerIsNamed() async throws {
        guard try keepsPermissions() else { throw XCTSkip("nothing is locked here") }
        for path in ["template/index.tsx", "texts/intro.md"] {
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything), place = folder.path + "/" + path
            await session.setProbe { if $0 == .pullMarked { chflags(place, UInt32(UF_IMMUTABLE)) } }
            defer { chflags(place, 0) }
            let taken = try await take(session, version), stuck = BookError.syncStuck(.notWritable(path))
            XCTAssertEqual(taken.unfinished, .notWritable(path), "\(taken)")
            await session.setProbe { _ in }
            let problem = await session.current.durability.problem
            XCTAssertEqual(problem, stuck)
            XCTAssertThrowsError(try session.beginEdit()) { XCTAssertEqual($0 as? BookError, stuck) }
            await assertThrows(stuck) { try await self.edit(session, ["texts/intro.md": "Not now"]) }
            await assertThrows(stuck) { try await session.copy(to: self.work.appendingPathComponent("Copy.imageflow")) }
            XCTAssertTrue(stuck.errorDescription?.contains(path) == true && stuck.recoverySuggestion?.contains("Locked") == true)
            await session.close()
            await assertThrows(stuck) { try await self.open(folder) }
            chflags(place, 0)
            try await visit(folder)
            XCTAssertEqual(try book(folder), new, path)
            try assertConcluded(version)
        }
    }

    // MARK: - What a run may not lose

    /// The staged file is damaged after the marker: the old one stays where it is, however often the book is opened.
    func testAResourceLostAfterTheMarkerDoesNotCostTheOldOne() async throws {
        let (folder, places, version, _, new) = try await cut(.pullMarked), digest = try XCTUnwrap(version.book.content["template/index.tsx"])
        let file = BookClaim.url(Self.id, places).appendingPathComponent("sync/staged/" + digest), bytes = try Data(contentsOf: file), before = try book(folder)
        try Data("Damaged\n".utf8).write(to: file)
        for _ in 0..<3 { await assertThrows(.unfinishedSync) { try await self.open(folder, at: places) } }
        XCTAssertEqual(try book(folder), before, "nothing was touched")
        try bytes.write(to: file)
        let session = try await open(folder, at: places)
        XCTAssertEqual(try book(folder), new)
        await session.close()

        // And where an earlier run had moved it aside already.
        let (second, others, again, _, _) = try await cut(.pullMarked), state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(Self.id, others)))
        let plan = try XCTUnwrap(try PullPlan.marked(in: state)), old = try XCTUnwrap(plan.resources.first { $0.path == "template/index.tsx" })
        try FileManager.default.moveItem(atPath: second.path + "/" + old.path, toPath: second.path + "/" + old.aside)
        try Data("Damaged\n".utf8).write(to: URL(fileURLWithPath: state.path + "/sync/staged/" + XCTUnwrap(again.book.content[old.path])))
        for _ in 0..<2 { await assertThrows(.unfinishedSync) { try await self.open(second, at: others) } }
        XCTAssertEqual(text(second, old.aside), "export default {};\n")
    }

    /// The version only writes a name in another case, and its file is damaged. The volume finds the old file under the new name: that is not the new one.
    func testAFileIsNotMovedForASuccessorThatIsLost() async throws {
        let folder = try syncedBook()
        try write("css", folder, "template/Style.css")
        let changes: [String: String?] = ["template/Style.css": nil, "template/style.css": "css"]
        let session = try await open(folder, saving: stillClock), version = try await staged(session, folder, changes)
        await session.setProbe { if $0 == .pullMarked { throw Injected() } }
        _ = try await take(session, version)
        await session.close()
        let digest = BookFiles.digest(Data("css".utf8)), file = try stateFolder().appendingPathComponent("sync/staged/" + digest)
        try Data("Damaged\n".utf8).write(to: file)
        for _ in 0..<2 { await assertThrows(.unfinishedSync) { try await self.open(folder) } }
        XCTAssertTrue(try PullRun.isListed("template/Style.css", in: folder.path, exactly: true), "the only one stays where it is")
        try Data("css".utf8).write(to: file)
        try await visit(folder)
        XCTAssertTrue(try PullRun.isListed("template/style.css", in: folder.path, exactly: true))
        try assertConcluded(version)
    }

    /// Two openings keep what another program wrote, and only the last one gets as far as to tell the user.
    func testWhatWasKeptIsSaidByTheOpeningThatSucceeds() async throws {
        let (folder, places, _, _, new) = try await cut(.pullPlaced("template/index.tsx"))
        let theirs = ["texts/intro.md": "Their text\n", "template/index.tsx": "their code\n"]
        for (path, text) in theirs { try write(text, folder, path) }
        XCTAssertThrowsError(try PullRun.resume(folder.path, places) { if $0 == .pullSettled { throw noSpace } })
        // The pull is finished here, and the rules refuse the book.
        let silent = TestRules(silent: { true })
        await assertThrows(.rulesSilent) { try await BookSession.open(folder, locations: places, rules: silent, rulesPatience: 0.05, saving: .onRequest) }
        let session = try await open(folder, at: places)
        XCTAssertEqual(try book(folder), new)
        var kept: [String: String] = [:]
        for case .kept(let path, let place) in session.openNotices { kept[path] = try String(contentsOf: place, encoding: .utf8) }
        XCTAssertEqual(kept, theirs)
        XCTAssertEqual(session.openNotices.count, 2)
        await session.close()
        let next = try await open(folder, at: places)
        XCTAssertEqual(next.openNotices, [], "it is said once")
        await next.close()
    }

    /// Writing the marker fails, and so does the look whether it is there. Nothing is replaced before it is.
    func testNoFileIsReplacedWithoutTheMarker() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), before = try book(folder), new = try expected(folder, Self.everything)
        let isBroken = Box(false), record = try stateFolder().path + "/sync/sync.json", state = try XCTUnwrap(try StateFolder(existing: try stateFolder()))
        await session.setProbe {
            if $0 == .pullSigned { isBroken.value = true }
            if case .pullPlaced = $0 { XCTAssertNotNil(try PullPlan.marked(in: state)) }
            if case .pullRemoved = $0 { XCTAssertNotNil(try PullPlan.marked(in: state)) }
        }
        let taken = try await BookFiles.$fault.withValue({ _, path in isBroken.value && path == record ? EIO : nil }) { try await session.takeIn(version) }
        XCTAssertNotNil(taken.unfinished, "\(taken)")
        XCTAssertEqual(try book(folder), before)
        XCTAssertNil(try PullPlan.marker(in: state))
        await session.checkOutside()
        XCTAssertEqual(try book(folder), new)
        try assertConcluded(version)
        await session.close()
    }

    /// The facts are derived. A file that cannot take them must not keep the book closed.
    func testPictureFactsThatCannotBeWritten() async throws {
        for kind in ["link", "folder"] {
            let folder = try syncedBook(kind + ".imageflow"), session = try await open(folder)
            if kind == "link" { try FileManager.default.createSymbolicLink(atPath: folder.path + "/assets-meta.json", withDestinationPath: "nowhere") }
            else { try FileManager.default.createDirectory(atPath: folder.path + "/assets-meta.json", withIntermediateDirectories: true) }
            var version = try await staged(session, folder, Self.everything)
            version.pictureFacts = ["one": Data(#"{"width":1}"#.utf8)]
            let taken = try await take(session, version)
            XCTAssertNotNil(taken.applied, "\(kind): \(taken)")
            try assertConcluded(version)
            await session.close()
        }
    }

    /// Somebody reads the book while the session that edits it cannot end a pull.
    func testAReaderKeepsTheBookItHas() async throws {
        let folder = try syncedBook(), session = try await open(folder), reader = try await open(folder, access: .readOnly), before = await reader.current.snapshot
        let version = try await staged(session, folder, Self.everything), isBroken = Box(true), target = work.appendingPathComponent("Copy.imageflow")
        await session.setProbe { if $0 == .pullSaved, isBroken.value { throw Injected() } }
        let unfinished = try await take(session, version).unfinished
        XCTAssertNotNil(unfinished)
        await reader.checkOutside()
        let during = await reader.current
        XCTAssertEqual(during.snapshot.documents, before.documents)
        XCTAssertEqual(during.snapshot.resources, before.resources)
        await assertThrows(.unfinishedSync) { try await reader.copy(to: target) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        isBroken.value = false
        await session.checkOutside()
        await reader.checkOutside()
        let after = await reader.current.snapshot
        XCTAssertEqual(after.documents["texts/new.md"], Data("New\n".utf8))
        await reader.close()
        await session.close()
    }

    /// When a later try of the session ends the pull, whoever begins to type finds the new text.
    func testTypingBeginsOnTheNewText() async throws {
        let folder = try syncedBook(), session = try await open(folder, saving: stillClock), version = try await staged(session, folder, Self.everything), seen = Box<[String]>([])
        await session.setProbe { if $0 == .pullSaved { throw Injected() } }
        let unfinished = try await take(session, version).unfinished
        XCTAssertNotNil(unfinished)
        await session.setProbe { _ in }
        await session.setWhenLetGo {
            // It is called by the session itself.
            session.assumeIsolated { seen.value.append(String(decoding: $0.current.snapshot.documents["texts/intro.md"] ?? Data(), as: UTF8.self)) }
        }
        await session.checkOutside()
        XCTAssertEqual(seen.value, ["Synced\n"])
        await session.setWhenLetGo(nil)
        await session.close()
    }

    /// Nobody can begin to type between the last look and the end of the pull, also when that takes several tries.
    func testNoTextIsOpenedUntilTheVersionIsInPlace() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), gate = Gate { $0 == .pullSigned }
        await session.setProbe(gate.probe)
        let taking = Task { try await session.takeIn(version) }
        _ = try await gate.next()
        XCTAssertThrowsError(try session.beginEdit()) { XCTAssertEqual($0 as? BookError, .syncing) }
        await session.setProbe { if $0 == .pullSaved { throw Injected() } }
        gate.release(failing: nil)
        _ = try await taking.value
        try session.beginEdit().end()

        // A second version cannot be put in place at first.
        let next = try await staged(session, folder, ["texts/intro.md": "Once more\n"])
        let unfinished = try await take(session, next).unfinished
        XCTAssertNotNil(unfinished)
        let problem = await session.current.durability.problem
        guard case .syncStuck? = problem else { return XCTFail("\(String(describing: problem))") }
        XCTAssertThrowsError(try session.beginEdit()) { XCTAssertEqual($0 as? BookError, problem, "it says why, and not to try again in a moment") }
        await session.setProbe { _ in }
        await session.checkOutside()
        XCTAssertEqual(text(folder, "texts/intro.md"), "Once more\n")
        try session.beginEdit().end()
        // Nor does a refusal keep it closed.
        await session.setProbe { if $0 == .pullSigned { throw Injected() } }
        let refused = try await take(session, try await staged(session, folder, ["texts/intro.md": "Refused\n"]))
        XCTAssertNotNil(refused.refusal, "\(refused)")
        XCTAssertNil(try PullSign.read(folder.path))
        try session.beginEdit().end()
        await session.close()
    }

    /// The disk at the instant before each file gets a name or loses it, of the pull and of an opening that finishes it: more than the steps of the probe, and as a process
    /// that ends leaves it, without the way back that an error takes.
    func testTheDiskBeforeEachRename() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let (old, new) = (try book(folder), try expected(folder, Self.everything)), id = Self.id, cuts = Box<[(URL, BookLocations)]>([])
        @Sendable func snapshots(of folder: URL, _ take: @escaping @Sendable () throws -> Void) -> @Sendable (BookFiles.Call, String) -> Int32? {
            { call, _ in
                if call == .rename || call == .remove { BookFiles.$fault.withValue(nil) { do { try take() } catch { XCTFail("\(error)") } } }
                return nil
            }
        }
        let cut: @Sendable () throws -> Void = { [self] in cuts.value.append(try afterACrash(of: folder, id: id, number: cuts.value.count)) }
        let taken = try await BookFiles.$fault.withValue(snapshots(of: folder, cut)) { try await session.takeIn(version) }
        XCTAssertNotNil(taken.applied, "\(taken)")
        await session.close()
        XCTAssertGreaterThan(cuts.value.count, 20)

        var again: (URL, BookLocations)?
        for (number, (copy, places)) in cuts.value.enumerated() {
            // Without its state it is one version or the other, or refused.
            let lone = BookLocations(books: states("lone-\(number)")), other = work.appendingPathComponent("lone-\(number).imageflow")
            try FileManager.default.copyItem(at: copy, to: other)
            do {
                let session = try await open(other, at: lone)
                let files = try book(other)
                XCTAssertTrue(files == old || files == new, "\(number)")
                await session.close()
            } catch { XCTAssertEqual(error as? BookError, .unfinishedSync, "\(number)") }
            if number == cuts.value.count / 2 {
                let spare = work.appendingPathComponent("spare.imageflow"), books = states("spare")
                try FileManager.default.copyItem(at: copy, to: spare)
                try FileManager.default.copyItem(at: places.books, to: books)
                again = (spare, BookLocations(books: books))
            }
            let session = try await open(copy, at: places), files = try book(copy)
            XCTAssertTrue(files == old || files == new, "\(number)")
            XCTAssertEqual(session.openNotices, [], "\(number)")
            await session.close()
        }

        // The same of an opening that goes on from the middle.
        let (middle, places) = try XCTUnwrap(again), seconds = Box<[(URL, BookLocations)]>([])
        let state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, places)))
        var home = try XCTUnwrap(try BookHome.read(state))
        (home.path, home.folder) = (middle.path, try FolderIdentity(middle.path))
        try home.write(state.path)
        let second: @Sendable () throws -> Void = { [self] in
            let number = seconds.value.count, copy = work.appendingPathComponent("second-\(number).imageflow"), books = states("second-\(number)")
            try FileManager.default.copyItem(at: middle, to: copy)
            try FileManager.default.copyItem(at: places.books, to: books)
            let own = BookLocations(books: books), state = try XCTUnwrap(try StateFolder(existing: BookClaim.url(id, own)))
            var home = try XCTUnwrap(try BookHome.read(state))
            (home.path, home.folder) = (copy.path, try FolderIdentity(copy.path))
            try home.write(state.path)
            seconds.value.append((copy, own))
        }
        _ = try BookFiles.$fault.withValue(snapshots(of: middle, second)) { try PullRun.resume(middle.path, places) }
        XCTAssertEqual(try book(middle), new)
        XCTAssertGreaterThan(seconds.value.count, 10)
        for (number, (copy, own)) in seconds.value.enumerated() {
            let session = try await open(copy, at: own)
            XCTAssertEqual(try book(copy), new, "\(number)")
            await session.close()
        }
    }

    /// What must be on the disk, and not only in the system's memory, before the marker says that the pull can be finished from it.
    func testEverythingIsFlushedBeforeTheMarker() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
        let done = Box<[String]>([]), prepared = Box(0), sync = try stateFolder().path + "/sync"
        await session.setProbe { if $0 == .pullPrepared { prepared.value = done.value.count } }
        _ = try await BookFiles.$fault.withValue({ call, path in
            let name = path.hasSuffix(".tmp") ? "new file" : path
            if call == .flush { done.value.append("flush " + name) }
            if call == .rename { done.value.append("rename " + name) }
            return nil
        }) { try await session.takeIn(version) }
        let before = done.value.prefix(prepared.value), after = Array(done.value.dropFirst(prepared.value).prefix(9))
        let written = Self.everything.keys.filter { !BookPath.manifests.contains($0) }.compactMap { version.book.content[$0] }
        for digest in written { XCTAssertTrue(before.contains("flush " + sync + "/staged/" + digest), digest) }
        XCTAssertTrue(before.contains("flush " + sync + "/staged"))
        // First the plan, then the sign in the book folder, then the marker, and then the book.
        let plan = ["flush new file", "rename " + sync + "/pull-plan.json", "flush " + sync]
        let marker = ["flush new file", "rename " + sync + "/sync.json", "flush " + sync]
        let sign = ["flush new file", "rename " + folder.path + "/" + PullSign.name, "flush " + folder.path]
        XCTAssertEqual(after, plan + sign + marker)
        await session.close()
    }
}
