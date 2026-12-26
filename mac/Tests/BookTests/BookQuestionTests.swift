import XCTest
@testable import ImageFlowBook

/// The cases the user is asked about: what the store does until then, and what each answer does.
final class BookQuestionTests: BookTestCase {
    private var picture: String { "photos/one.jpg" }

    // MARK: - The original cannot be found

    func testACopyOfABookThatIsOffline() async throws {
        for (round, volume) in ["00000000-1111-2222-3333-444444444444", nil].enumerated() {
            let folder = try makeBook("Original \(round).imageflow")
            let first = Self.id
            try await visit(folder)
            try mark(first, "first")
            let duplicate = try copy(folder, "Copy \(round).imageflow")
            let here = try XCTUnwrap(try home(first)).folder
            try FileManager.default.moveItem(at: folder, to: work.appendingPathComponent("Offline \(round)"))
            try disconnect(first, volume: volume)
            // The question stays until it is answered.
            var second = ""
            for _ in 1...2 {
                let visit = try await visit(duplicate)
                XCTAssertEqual(visit.question?.kind, .moved(lastSeen: folder, diskConnected: false))
                XCTAssertEqual(visit.question?.id, first)
                XCTAssertNotEqual(visit.id, first)
                XCTAssertNil(mark(visit.id))
                second = visit.id
            }
            // The disk is back: the original is what it was, and nothing is left to ask.
            var home = try XCTUnwrap(try home(first))
            home.folder = here
            try home.write(try stateFolder(first).path)
            try FileManager.default.moveItem(at: work.appendingPathComponent("Offline \(round)"), to: folder)
            let original = try await visit(folder)
            XCTAssertEqual(original.id, first)
            XCTAssertEqual(mark(first), "first")
            let copied = try await visit(duplicate)
            XCTAssertNil(copied.question)
            XCTAssertEqual(copied.id, second)
        }
    }

    func testTheUserSaysItIsTheSameBookMoved() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        try mark(first, "first")
        try write("{\"photo:one\":{}}", try stateFolder(first), "approvals.json")
        let moved = try copy(folder, "Moved.imageflow")
        try disconnect(first)
        let session = try await open(moved)
        try await edit(session, ["project.json": Self.project("Edited")])
        let second = await session.bookID
        try await session.answer(.same)
        let (id, question, approvals) = (await session.bookID, await session.question, await session.approvals)
        XCTAssertEqual(id, first)
        XCTAssertNil(question)
        XCTAssertEqual(approvals, Data("{\"photo:one\":{}}".utf8))
        await assertThrows(.nothingToAnswer) { try await session.answer(.same) }
        // Edits and Undo stay, and the state is held.
        try await session.save()
        XCTAssertEqual(text(moved, "project.json"), Self.project("Edited", id: first))
        await assertThrows(.alreadyOpen) { try await self.open(moved) }
        _ = try await session.undo()
        try await session.save()
        await session.close()
        XCTAssertEqual(mark(first), "first")
        XCTAssertFalse(try names().contains(second!), "what it replaced is not found again")
        // The old folder is the copy now.
        let old = try await visit(folder)
        XCTAssertEqual(old.notices, [.newID(previous: first, original: moved)])
        let again = try await visit(moved)
        XCTAssertEqual(again.id, first)
        XCTAssertNil(again.question)
    }

    func testTheUserSaysItIsACopy() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let duplicate = try copy(folder, "Copy.imageflow")
        try disconnect(first)
        let second = try await visit(duplicate, answer: .separate).id
        XCTAssertNotEqual(second, first)
        let again = try await visit(duplicate)
        XCTAssertNil(again.question)
        XCTAssertEqual(again.id, second)
        XCTAssertNotNil(try home(first))
    }

    // MARK: - The original is gone, and this is another version

    /// Also in the Trash, and also where only a template or a picture differs. A crash between setting the old state aside
    /// and making the new, which leaves only the first, does not hide it.
    func testABackupKeepsTheIDAndAsks() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say that a folder is gone") }
        for (round, change) in ["project.json", "template/index.tsx", picture, "crash", "trash"].enumerated() {
            let folder = try makeBook("Book \(round).imageflow")
            let first = Self.id
            let backup = try copy(folder, "Backup \(round).imageflow")
            try write(change.contains("/") ? "something else" : Self.project("Newer"), folder, change.contains("/") ? change : "project.json")
            try await visit(folder)
            try mark(first, "first")
            if change == "trash" {
                try FileManager.default.createDirectory(at: work.appendingPathComponent(".Trash"), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: folder, to: work.appendingPathComponent(".Trash/Book.imageflow"))
            } else {
                try FileManager.default.removeItem(at: folder)
            }
            if change == "crash" { rename(try stateFolder(first).path, try stateFolder(first).path + "-set-aside-" + BookFiles.newName()) }
            for _ in 1...2 {
                let visit = try await visit(backup)
                XCTAssertEqual(visit.question?.kind, .restored(unfinishedSave: false), change)
                XCTAssertEqual(visit.id, first)
                XCTAssertNil(mark(first), "the state of a later version was used")
            }
            // The answers.
            let same = round % 2 == 0
            let id = try await visit(backup, answer: same ? .same : .separate).id
            XCTAssertEqual(id == first, same, change)
            XCTAssertEqual(mark(id), same ? "first" : nil)
            let again = try await visit(backup)
            XCTAssertNil(again.question)
            XCTAssertEqual(again.id, id)
        }
    }

    /// The state that is set aside has a save in it that never ended: it is of the version that is gone.
    func testAnUnfinishedSaveInStateThatIsSetAside() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say that a folder is gone") }
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let backup = try copy(folder, "Backup.imageflow")
        let change = FileChange(path: "project.json", before: Data(Self.project("Before").utf8), after: Data(Self.project("Never seen").utf8))
        _ = try PendingSave.publish([change], slots: [:], state: XCTUnwrap(try StateFolder(existing: try stateFolder())))
        try FileManager.default.removeItem(at: folder)
        // The same content, but the save would change it.
        let session = try await open(backup)
        let question = await session.question
        XCTAssertEqual(question?.kind, .restored(unfinishedSave: true))
        XCTAssertEqual(text(backup, "project.json"), Self.project("Before"))
        try await session.answer(.same)
        let record: URL = try await event(session) { if case .notice(.saveSetAside(["project.json"], let url)) = $0 { return url } else { return nil } }
        XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
        XCTAssertNil(try pending(first))
        try await session.save()
        await session.close()
        XCTAssertEqual(text(backup, "project.json"), Self.project("Before"))
    }

    /// Put back from the Trash after a backup took its place.
    func testABookThatReturnsAfterABackupTookItsPlace() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say that a folder is gone") }
        for answer in [BookAnswer.same, .separate] {
            let folder = try makeBook("Book \(answer).imageflow")
            let first = Self.id
            let backup = try copy(folder, "Backup \(answer).imageflow")
            try await change(folder, "Newer")
            try mark(first, "first")
            try write("{\"photo:one\":{}}", try stateFolder(first), "approvals.json")
            let trash = work.appendingPathComponent(".Trash/\(answer).imageflow", isDirectory: true)
            try FileManager.default.createDirectory(at: trash.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: folder, to: trash)
            try await visit(backup)
            try FileManager.default.moveItem(at: trash, to: folder)

            let session = try await open(folder)
            let (question, approvals, id) = (await session.question, await session.approvals, await session.bookID)
            XCTAssertEqual(question?.kind, .displaced(by: backup))
            XCTAssertNotEqual(id, first)
            XCTAssertEqual(approvals, Data("{\"photo:one\":{}}".utf8), "what the user allowed this very folder")
            let other = try await open(backup)
            if answer == .same { await assertThrows(.alreadyOpen) { try await session.answer(.same) } }
            await other.close()
            try await session.answer(answer)
            await session.close()
            let (mine, theirs) = (try await visit(folder), try await visit(backup))
            XCTAssertNil(mine.question)
            XCTAssertEqual(mine.id == first, answer == .same)
            XCTAssertEqual(theirs.id == first, answer == .separate)
            XCTAssertEqual(mark(first), answer == .same ? "first" : nil)
        }
        // With the backup gone again there is nothing to decide.
        let folder = try makeBook()
        let backup = try copy(folder, "Backup.imageflow"), hidden = work.appendingPathComponent(".Trash/x")
        try await change(folder, "Newer")
        try mark(Self.id, "first")
        try FileManager.default.moveItem(at: folder, to: hidden)
        try await visit(backup)
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.moveItem(at: hidden, to: folder)
        let visit = try await visit(folder)
        XCTAssertEqual(visit.question?.kind, .unseen, "nothing new to ask")
        XCTAssertEqual(mark(Self.id), "first")
    }

    // MARK: - Ids that were never seen

    // MARK: - A disk that is disconnected while the book is open

    func testADiskThatIsDisconnectedAndComesBack() async throws {
        let disk = try TestDisk("HFS+")
        let source = try makeBook(), folder = URL(fileURLWithPath: try BookFiles.realPath(disk.mount) + "/Book.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: folder)
        let session = try await open(folder)
        try await edit(session, ["texts/intro.md": "Unsaved"])

        try disk.disconnect()
        await session.checkOutside()
        await assertThrows(.missing) { try await session.save() }
        // An equal copy may be one: the user is asked.
        await assertThrows(.mayReturn(folder)) { try await session.moved(to: source) }
        // The edits are not lost with the disk.
        let rescued = work.appendingPathComponent("Rescued.imageflow", isDirectory: true)
        let lacking = try await session.rescue(to: rescued)
        XCTAssertEqual(lacking, ["photos/one.jpg", "template/index.tsx"])
        XCTAssertEqual(text(rescued, "texts/intro.md"), "Unsaved")
        XCTAssertNotEqual(try id(rescued), Self.id)
        let copied = try await visit(rescued)
        XCTAssertNil(copied.question)

        try disk.connect()
        // By itself, without anyone asking.
        let found: URL = try await event(session) { if case .found(let url) = $0 { return url } else { return nil } }
        XCTAssertEqual(found.path, folder.path)
        await assertThrows(.stillThere(folder)) { _ = try await session.rescue(to: rescued) }
        try await session.save()
        XCTAssertEqual(text(folder, "texts/intro.md"), "Unsaved")
        // It is watched again.
        try write("Theirs", folder, "texts/old.md")
        _ = try await event(session) { if case .reloaded(_, ["texts/old.md"]) = $0 { return true } else { return nil } }
        await session.close()
    }
}
