import ImageFlowConcurrency
import XCTest
@testable import ImageFlowBook

/// What `BookDurability` promises a document in front of the session (docs/development/document-save-contract.md), and that the folder stays the one it was: by its number, which the document,
/// the Finder and iCloud Drive know it by.
final class BookDurabilityContractTests: BookTestCase {
    /// Of the book made last.
    private static var edits: [String: String?] { ["project.json": project("After"), "photos.json": "{ \"two\": {} }\n", "texts/intro.md": "Changed\n"] }
    private struct Stopped: Error {}

    private func assertHolds(_ folder: URL, _ there: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for (path, expected) in Self.edits { XCTAssertEqual(text(folder, path), expected, "\(there) \(path)", file: file, line: line) }
    }
    private func number(_ folder: URL) throws -> UInt64 { try FolderIdentity(folder.path).inode }

    func testAFailedSaveClaimsNothingAndItsRetryIsThereWhenTheBookIsOpenedAgain() async throws {
        let folder = try makeBook(), identity = try number(folder), session = try await open(folder), opened = await session.current.snapshot.revision
        // Late in the save: what was replaced goes back.
        await session.setProbe { if $0 == .replaced("project.json") { throw noSpace } }
        let edited = try await edit(session, Self.edits)
        await assertThrows(.diskFull) { try await session.save() }
        let failed = await session.current.durability
        XCTAssertEqual(failed, BookDurability(current: edited.snapshot.revision, durable: opened, writing: nil, pending: Self.edits.keys.sorted(), hasUnsavedEdits: true, problem: .diskFull))
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before"))

        await session.setProbe { _ in }
        let saved = try await session.save(), recovered = await session.current.durability
        XCTAssertEqual(saved.revision, edited.snapshot.revision)
        XCTAssertEqual(recovered, BookDurability(current: saved.revision, durable: saved.revision, writing: nil, pending: [], hasUnsavedEdits: false, problem: nil))
        let end = await session.close()
        XCTAssertEqual(end, .closed)
        let again = try await open(folder), documents = await again.current.snapshot.documents
        XCTAssertEqual(documents, edited.snapshot.documents)
        XCTAssertEqual(try number(folder), identity)
    }

    /// The folder is renamed by another program while the save stands at each of its steps.
    func testAFolderThatIsMovedDuringASaveIsSavedWhereItIs() async throws {
        try XCTSkipUnless(findsFolders(), "this volume cannot say where a folder went")
        let steps: [SaveStep] = [.checked, .staged("photos.json"), .recording, .recorded, .replaced("photos.json"), .replaced("texts/intro.md"), .synced]
        for (index, step) in steps.enumerated() {
            let place = try makeBook("Before \(index).imageflow"), moved = work.appendingPathComponent("After \(index).imageflow", isDirectory: true), identity = try number(place)
            let session = try await open(place), hasMoved = Box(false)
            await session.setProbe { now in
                guard now == step, !hasMoved.value else { return }
                hasMoved.value = true
                guard rename(place.path, moved.path) == 0 else { throw BookFiles.failure("Moving", place.path) }
            }
            let edited = try await edit(session, Self.edits)
            // This one may fail. It may not say that something is safe which is not, nor lose the edit.
            let first = await error { try await session.save() }, now = await session.current.durability
            XCTAssertTrue(hasMoved.value, "\(step)")
            XCTAssertEqual(now.current, edited.snapshot.revision, "\(step)")
            XCTAssertEqual(now.hasUnsavedEdits, first != nil, "\(step): \(String(describing: first))")
            if first != nil {
                XCTAssertNotNil(now.problem, "\(step)")
                XCTAssertNotEqual(now.durable, edited.snapshot.revision, "\(step)")
            }
            try await session.moved(to: moved)
            try await session.save()
            let after = await session.current
            XCTAssertEqual([after.durability.durable, after.durability.current], [edited.snapshot.revision, edited.snapshot.revision], "\(step)")
            XCTAssertNil(after.durability.problem, "\(step)")
            XCTAssertEqual(after.snapshot.folder.path, moved.path, "\(step)")
            assertHolds(moved, "\(step)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.path), "\(step): something was written at the old place")
            XCTAssertEqual(try number(moved), identity, "\(step)")
            await session.close()
            let again = try await open(moved), documents = await again.current.snapshot.documents
            XCTAssertEqual(documents, edited.snapshot.documents, "\(step)")
            XCTAssertEqual(try contents(moved).keys.filter { $0.contains(".tmp") }, [], "\(step)")
            await again.close()
        }
    }

    /// A program that coordinates waits for the end of a save that has replaced only some of its files.
    func testAReaderThatCoordinatesNeverSeesHalfASave() async throws {
        let folder = try makeBook(), session = try await open(folder), gate = Gate { $0 == .replaced("photos.json") }, got = Box<[String?]?>(nil)
        await session.setProbe(gate.probe)
        try await edit(session, Self.edits)
        let saving = Task { try await session.save() }
        _ = try await gate.next()
        XCTAssertEqual([text(folder, "photos.json"), text(folder, "project.json")], ["{ \"two\": {} }\n", Self.project("Before")], "The save is half done")
        let reading = Task { [folder, got] in
            try await offMain {
                var problem: NSError?
                NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &problem) { url in
                    got.value = ["photos.json", "project.json"].map { BookTestCase.text(url, $0) }
                }
                if let problem { throw problem }
            }
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(got.value, "It has not waited")
        gate.open()
        _ = try await saving.value
        try await reading.value
        XCTAssertEqual(got.value, ["{ \"two\": {} }\n", Self.project("After")])
    }

    /// Another program replaces a file in one step, for which macOS has a second one beside it for a moment. A look at just that time found a text come, and the next one found it gone.
    func testAFileThatIsJustBeingReplacedIsNoTextOfTheBook() async throws {
        let folder = try makeBook()
        for path in ["texts/intro.md.sb-f135ea8b-DXAeQl", "photos/one.jpg.sb-00000000-abc123"] { try Data("Half".utf8).write(to: folder.appendingPathComponent(path)) }
        let session = try await open(folder), book = await session.current.snapshot
        XCTAssertEqual(book.documents.keys.sorted(), ["photos.json", "project.json", "texts/intro.md", "texts/old.md"])
        XCTAssertEqual(book.resources.keys.sorted(), ["photos/one.jpg", "template/index.tsx"])
        await session.close()
        for name in ["intro.sb-notes.md", "a.sb-f135ea8b-DXAeQl.md", "a.sb-f135ea8-DXAeQlm", "a.sb-F135EA8B-DXAeQl", "a.sb-f135ea8b-DXA-Ql", ".sb-f135ea8b-DXAeQl"] { XCTAssertFalse(BookPath.ignores(name), name) }
    }

    func testAConflictIsNoRevisionOnTheDiskUntilOneIsChosen() async throws {
        for side in [BookSession.Side.mine, .outside] {
            let folder = try makeBook("\(side).imageflow"), identity = try number(folder), session = try await open(folder)
            let edited = try await edit(session, ["texts/intro.md": "Mine"])
            try write("Theirs", folder, "texts/intro.md")
            let problem = BookError.unresolvedConflict(["texts/intro.md"])
            await assertThrows(problem) { try await session.save() }
            let state = await session.current
            // A refused save makes no new revision. Only a look that finds that another program touched a picture, if only its change time, makes
            // one, of the same documents.
            if state.snapshot.resources == edited.snapshot.resources { XCTAssertEqual(state.snapshot.revision, edited.snapshot.revision) }
            XCTAssertEqual(state.snapshot.documents, edited.snapshot.documents)
            XCTAssertEqual(state.durability, BookDurability(current: state.snapshot.revision, durable: nil, writing: nil, pending: ["texts/intro.md"], hasUnsavedEdits: true, problem: problem))
            // Neither closing nor another try writes over it.
            let end = await session.close()
            XCTAssertEqual(end, .notSaved(problem))
            XCTAssertEqual(text(folder, "texts/intro.md"), "Theirs")

            _ = try await session.resolve(XCTUnwrap(state.outsideChange).id, keeping: side)
            let decided = await session.current.durability
            XCTAssertNil(decided.problem)
            XCTAssertEqual(decided.hasUnsavedEdits, side == .mine, "Mine is chosen, and still to be saved")
            try await session.save()
            let saved = await session.current.durability
            XCTAssertEqual(saved.durable, saved.current)
            XCTAssertEqual(text(folder, "texts/intro.md"), side == .mine ? "Mine" : "Theirs")
            XCTAssertEqual(try number(folder), identity)
            await session.close()
        }
    }

    /// The save stops half-way and cannot be taken back, closing is refused, and the app ends all the same. The next opening finishes it from the record.
    func testAnInterruptedSaveRefusesToCloseAndIsFinishedByTheNextOpening() async throws {
        try XCTSkipUnless(keepsPermissions(), "the disk cannot be made to refuse")
        let folder = try makeBook(), identity = try number(folder), session = try await open(folder)
        await session.setProbe { step in
            guard step == .replaced("photos.json") else { return }
            chmod(folder.path, 0o555)
            throw Stopped()
        }
        let edited = try await edit(session, Self.edits), end = await session.close()
        chmod(folder.path, 0o755)
        guard case .notSaved(.saveInterrupted) = end else { return XCTFail("\(end)") }
        let state = await session.current, now = state.durability
        XCTAssertEqual([now.current, now.writing], [edited.snapshot.revision, edited.snapshot.revision])
        XCTAssertTrue(now.hasUnsavedEdits)
        XCTAssertEqual(state.snapshot.documents, edited.snapshot.documents, "The book in memory is whole")
        let takesEdits = await session.takesEdits()
        XCTAssertTrue(takesEdits)
        XCTAssertNotNil(try pending())
        XCTAssertEqual([text(folder, "photos.json"), text(folder, "project.json")], ["{ \"two\": {} }\n", Self.project("Before")], "The disk has some of each")

        await session.abandon()
        XCTAssertNotNil(try pending())
        let again = try await open(folder), recovered = await again.current
        XCTAssertEqual(recovered.snapshot.documents, edited.snapshot.documents)
        XCTAssertEqual([recovered.durability.durable, recovered.durability.hasUnsavedEdits ? nil : recovered.durability.current], [recovered.snapshot.revision, recovered.snapshot.revision])
        XCTAssertNil(try pending())
        assertHolds(folder)
        XCTAssertEqual(try number(folder), identity)
    }
}
