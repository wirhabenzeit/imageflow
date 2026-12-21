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

    /// The disk was connected between the question and the answer; or the other one is open.
    func testAnAnswerDoesNotTakeABookThatIsThere() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let duplicate = try copy(folder, "Copy.imageflow")
        let here = try XCTUnwrap(try home(first))
        try disconnect(first)
        let session = try await open(duplicate)
        let second = await session.bookID
        try here.write(try stateFolder(first).path)
        await assertThrows(.stillThere(folder)) { try await session.answer(.same) }
        let original = try await open(folder)
        await assertThrows(.alreadyOpen) { try await session.answer(.same) }
        await original.close()
        let (id, question) = (await session.bookID, await session.question)
        XCTAssertEqual(id, second)
        XCTAssertNotNil(question)
        try await session.answer(.separate)
        await session.close()
        let visit = try await visit(folder)
        XCTAssertEqual(visit.id, first)
        XCTAssertEqual(visit.notices, [])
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

    func testAKnownFolderWithAForeignID() async throws {
        for answer in [BookAnswer.same, .separate] {
            let folder = try makeBook("Book \(answer).imageflow")
            let known = Self.id, foreign = BookFiles.newName()
            try await visit(folder)
            try mark(known, "known")
            // A save this book left is not finished in what may be another one.
            let change = FileChange(path: "texts/intro.md", before: Data("Hello\n".utf8), after: Data("Never seen".utf8))
            _ = try PendingSave.publish([change], slots: [:], state: XCTUnwrap(try StateFolder(existing: try stateFolder())))
            try write(Self.project("Theirs", id: foreign), folder, "project.json")
            let visit = try await visit(folder)
            XCTAssertEqual(visit.question?.kind, .otherID)
            XCTAssertEqual(visit.question?.id, known)
            XCTAssertEqual(visit.id, foreign)
            XCTAssertNil(mark(foreign))
            XCTAssertEqual(text(folder, "texts/intro.md"), "Hello\n")

            let answered = try await self.visit(folder, answer: answer).id
            XCTAssertEqual(answered, answer == .same ? known : foreign)
            // The other Mac may write its id again: that was decided.
            try write(Self.project("Theirs again", id: foreign), folder, "project.json")
            let again = try await self.visit(folder)
            XCTAssertEqual(again.id, answered)
            XCTAssertNil(again.question)
            XCTAssertEqual(mark(known), "known")
        }
    }

    /// As for a book that sync or a person brought. Nothing that was allowed another folder is allowed it.
    func testABookThatWasNeverSeen() async throws {
        for answer in [BookAnswer.same, .separate] {
            let folder = try makeBook("Book \(answer).imageflow")
            let approvals = try XCTUnwrap(locations.electronApprovals)
            try FileManager.default.createDirectory(at: approvals, withIntermediateDirectories: true)
            try write("{\"trust:book\":{\"path\":\"trusted\"}}", approvals, "volume-00000000-1111-2222-3333-444444444444-5-6.json")
            for _ in 1...2 {
                let visit = try await visit(folder)
                XCTAssertEqual(visit.question?.kind, .unseen)
                XCTAssertEqual(visit.id, Self.id)
                XCTAssertEqual(visit.notices, [])
            }
            XCTAssertNil(text(try stateFolder(), "approvals.json"))
            let session = try await open(folder)
            try await session.answer(answer)
            let id = await session.bookID
            XCTAssertEqual(id == Self.id, answer == .same)
            try await edit(session, ["texts/intro.md": "Edited"])
            try await session.save()
            XCTAssertEqual(try self.id(folder), id)
            await session.close()
            let again = try await visit(folder)
            XCTAssertNil(again.question)
            XCTAssertEqual(again.id, id)
        }
    }

    // MARK: - A disk that is disconnected while the book is open

    /// A disk image, connected and removed again.
    private final class Disk {
        private let place = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-book-disk-" + UUID().uuidString)
        private var image: String { place.path + "/disk.dmg" }
        var mount: String { place.path + "/mount" }

        init(_ kind: String) throws {
            try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
            try run("create", "-size", "20m", "-fs", kind, "-volname", "BOOKTEST", image)
            try connect()
        }
        func connect() throws { try run("attach", "-nobrowse", "-mountpoint", mount, image) }
        func disconnect() throws { try run("detach", "-force", mount) }
        deinit {
            try? disconnect()
            try? FileManager.default.removeItem(at: place)
        }

        private func run(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments + ["-quiet"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw XCTSkip("no disk image here (\(arguments[0]))") }
        }
    }

    /// exFAT cannot say where a folder went: a book that was moved to another folder must not count as gone.
    func testAMovedBookOnExFATKeepsItsStateFromABackup() async throws {
        let disk = try Disk("ExFAT")
        let source = try makeBook(), first = Self.id
        let root = URL(fileURLWithPath: try BookFiles.realPath(disk.mount), isDirectory: true)
        let folder = root.appendingPathComponent("Book.imageflow", isDirectory: true), moved = root.appendingPathComponent("Books/Book.imageflow", isDirectory: true)
        try FileManager.default.copyItem(at: source, to: folder)
        try await change(folder, "Newer")
        try mark(first, "first")
        try FileManager.default.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        let backup = try await visit(source)
        XCTAssertEqual(backup.question?.kind, .moved(lastSeen: folder, diskConnected: true))
        XCTAssertNotEqual(backup.id, first)
        let visit = try await visit(moved)
        XCTAssertEqual(visit.id, first)
        XCTAssertEqual(mark(first), "first")
    }

    func testADiskThatIsDisconnectedAndComesBack() async throws {
        let disk = try Disk("HFS+")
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
