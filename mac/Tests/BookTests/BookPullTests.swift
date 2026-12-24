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
        try contents(folder).filter { !$0.key.hasPrefix(BookPath.stagingPrefix) && $0.key != "assets-meta.json" }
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
        let typing = session.beginEdit(), crop = session.beginEdit()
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
        let typing = session.beginEdit()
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
        let typing = session.beginEdit()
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
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), typing = session.beginEdit()
        let taking = Task { try await session.takeIn(version) }
        for _ in 0..<20 { await Task.yield() }
        await session.close()
        let refusal = try await taking.value.refusal
        XCTAssertEqual(refusal, .book(.closed))
        typing.end()
    }

    func testAnEditIsOverWhenItsTokenIsLetGo() async throws {
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, [:])
        do { _ = session.beginEdit() }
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
        let typing = session.beginEdit()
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
        let order: [SaveStep] = [.pullPrepared, .pullMarked, .pullPlaced("template/index.tsx"), .recorded, .replaced("project.json"), .pullSaved, .pullRemoved("template/old/gone.tsx"),
                                 .pullSettled, .pullRecorded]
        let places = order.map { steps.firstIndex(of: $0) }
        XCTAssertFalse(places.contains(nil), "\(steps)")
        XCTAssertEqual(places.compactMap { $0 }, places.compactMap { $0 }.sorted(), "\(steps)")
        XCTAssertGreaterThan(steps.count, 25)

        let marked = try XCTUnwrap(steps.firstIndex(of: .pullMarked))
        for (number, (step, copy, places)) in crashes.value.enumerated() {
            if number >= marked && step != .pullRecorded {
                await assertThrows(.unfinishedSync) { try await BookSession.open(copy, locations: places, rules: TestRules(), access: .readOnly) }
            }
            let session = try await BookSession.open(copy, locations: places, rules: TestRules(), saving: .onRequest), now = await session.current.snapshot
            XCTAssertEqual(try book(copy), number < marked ? old : new, "\(number) \(step)")
            XCTAssertEqual(now.documents["texts/intro.md"], Data((number < marked ? "Hello\n" : "Synced\n").utf8), "\(step)")
            XCTAssertEqual(session.openNotices, [], "\(step)")
            if number < marked { XCTAssertNil(try syncRecord(places)) } else {
                try assertConcluded(version, step == .pullRecorded ? nil : places)
                XCTAssertEqual(try revision(copy), version.record.bookStateRevision)
            }
            let staging = try BookFiles.names(in: copy.path).filter { $0.hasPrefix(BookPath.stagingPrefix) }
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
            let copy = work.appendingPathComponent("again-\(stop).imageflow"), books = work.appendingPathComponent("again-\(stop)")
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
                await assertThrows(.unfinishedSync) { try await self.edit(session, ["texts/intro.md": "Not now"]) }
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
        XCTAssertEqual(now.durability.problem, .unfinishedSync)
        XCTAssertNil(now.durability.durable)
        await assertThrows(.unfinishedSync) { try await self.edit(session, ["texts/intro.md": "Not now"]) }
        await assertThrows(.unfinishedSync) { try await session.copy(to: self.work.appendingPathComponent("Copy.imageflow")) }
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
            let folder = try syncedBook("\(UUID()).imageflow"), session = try await open(folder), version = try await staged(session, folder, Self.everything), new = try expected(folder, Self.everything)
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
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything), files = try contents(folder)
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
        let folder = try syncedBook(), session = try await open(folder), version = try await staged(session, folder, Self.everything)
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
        let before = done.value.prefix(prepared.value), after = Array(done.value.dropFirst(prepared.value).prefix(6))
        let written = Self.everything.keys.filter { !BookPath.manifests.contains($0) }.compactMap { version.book.content[$0] }
        for digest in written { XCTAssertTrue(before.contains("flush " + sync + "/staged/" + digest), digest) }
        XCTAssertTrue(before.contains("flush " + sync + "/staged"))
        // First the plan, then the marker, and then the book.
        let plan = ["flush new file", "rename " + sync + "/pull-plan.json", "flush " + sync]
        let marker = ["flush new file", "rename " + sync + "/sync.json", "flush " + sync]
        XCTAssertEqual(after, plan + marker)
        await session.close()
    }
}
