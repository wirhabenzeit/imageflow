import XCTest
@testable import ImageFlowBook

/// Which folder a book's state on this Mac belongs to: copies, moves, ids that come and go.
final class BookHomeTests: BookTestCase {
    // MARK: - Copies

    func testAFinderCopyGetsItsOwnIDWithItsFirstSave() async throws {
        let folder = try makeBook()
        let first = Self.id
        let session = try await open(folder)
        try mark(first, "first")
        let duplicate = try copy(folder, "Book copy.imageflow")
        let before = try contents(folder)

        // Also while the original is open.
        let other = try await open(duplicate)
        XCTAssertEqual(other.openNotices, [.newID(previous: first, original: folder)])
        let (given, place) = (await other.bookID, await other.stateFolder)
        let second = try XCTUnwrap(given)
        XCTAssertNotEqual(second, first)
        XCTAssertNil(mark(second))
        XCTAssertEqual(place, BookClaim.url(second, locations))
        var state = await other.current
        XCTAssertNil(state.history.undo)
        XCTAssertFalse(state.hasUnsavedEdits)
        try await other.save()
        XCTAssertEqual(try contents(duplicate), before, "a book that is only looked at was written")
        await other.close()

        // The next opening knows it, and says nothing again.
        let visit = try await visit(duplicate)
        XCTAssertEqual(visit.id, second)
        XCTAssertEqual(visit.notices, [])

        let again = try await open(duplicate)
        try await edit(again, ["texts/intro.md": "Mine"])
        _ = try await again.undo()
        state = await again.current
        XCTAssertFalse(state.hasUnsavedEdits, "the id is no edit")
        _ = try await again.redo()
        try await again.save()
        XCTAssertEqual(text(duplicate, "project.json"), Self.project("Before", id: second), "only the id changed")
        XCTAssertEqual(text(duplicate, "texts/intro.md"), "Mine")
        await again.close()
        await session.close()
        XCTAssertEqual(try contents(folder), before)
        for (folder, expected) in [(duplicate, second), (folder, first)] {
            let visit = try await self.visit(folder)
            XCTAssertEqual(visit.notices, [])
            XCTAssertEqual(visit.id, expected)
        }
    }

    /// A checkout or a restore brings the older `project.json` of a copy back, with the id of the original.
    func testACopyWhoseFileGoesBackToTheOriginalsIDKeepsItsOwn() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let duplicate = try copy(folder, "Copy.imageflow")
        let second = try await visit(duplicate).id
        try await change(duplicate, "Mine")
        try mark(second, "second")
        for _ in 1...2 {
            try write(Self.project("Older", id: first), duplicate, "project.json")
            let visit = try await visit(duplicate)
            XCTAssertEqual(visit.id, second)
            XCTAssertEqual(mark(second), "second")
            XCTAssertEqual(try names(), [first, second].sorted())
        }
        try await change(duplicate, "Mine again")
        XCTAssertEqual(try id(duplicate), second)

        // Of a third book, which it never came from: that is said once.
        let third = try makeBook("Third.imageflow")
        try await visit(third)
        try write(Self.project("Older"), duplicate, "project.json")
        for notices in [[BookNotice.idKept(second, found: Self.id)], []] {
            let visit = try await visit(duplicate)
            XCTAssertEqual(visit.id, second)
            XCTAssertEqual(visit.notices, notices)
        }
        // And a copy of the copy does not take its place while its file has the wrong id.
        try write(Self.project("Mine", id: second), try copy(duplicate, "Copy 2.imageflow"), "project.json")
        let visit = try await visit(work.appendingPathComponent("Copy 2.imageflow"))
        XCTAssertNotEqual(visit.id, second)
        XCTAssertEqual(visit.notices, [.newID(previous: second, original: duplicate)])
    }

    /// A Finder copy of a duplicate that was never opened.
    func testACopyOfACopyDoesNotTakeItsState() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        try write("{\"photo:one\":{}}", try stateFolder(), "approvals.json")
        let duplicate = work.appendingPathComponent("Duplicate.imageflow", isDirectory: true)
        try await session.copy(to: duplicate)
        await session.close()
        let given = try XCTUnwrap(try id(duplicate))
        let finder = try copy(duplicate, "Finder.imageflow")
        let visit = try await visit(finder)
        XCTAssertEqual(visit.notices, [.newID(previous: given, original: duplicate)])
        let own = try await self.visit(duplicate)
        XCTAssertEqual(own.id, given)
        XCTAssertNil(own.question)
        XCTAssertNotNil(text(try stateFolder(given), "approvals.json"))
    }

    /// Killed while `copy(to:)` was at work, or just after the copy had its name.
    func testACopyThatWasCutShortIsRemoved() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let id = BookFiles.newName(), target = work.path + "/Copy.imageflow", staged = work.path + "/" + BookCopy.prefix + BookFiles.newName()
        try FileManager.default.copyItem(atPath: folder.path, toPath: staged)
        do {
            let (_, lock) = try BookClaim.begin(id, at: target, in: staged, approvals: nil, locations)
            // While it is at work nobody touches it.
            try await visit(try makeBook("Other.imageflow"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: staged + "/project.json"))
            withExtendedLifetime(lock) {}
        }
        try await visit(try makeBook("Third.imageflow"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged))
        XCTAssertFalse(try names().contains(id))

        try FileManager.default.copyItem(atPath: folder.path, toPath: staged)
        _ = try BookClaim.begin(id, at: target, in: staged, approvals: nil, locations)
        rename(staged, target)
        try await visit(try makeBook("Fourth.imageflow"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target))
        XCTAssertNil(try XCTUnwrap(try home(id)).creating)
        await session.close()
    }

    /// Two folders with one id cannot both find it free.
    func testOpeningWaitsForAnotherOpening() async throws {
        let folder = try makeBook()
        try FileManager.default.createDirectory(at: locations.books, withIntermediateDirectories: true)
        var turn: FileLock? = try FileLock(locations.books.path + "/claims.lock")
        let done = Box(false), tries = Box(0), place = locations.books.path + "/claims.lock"
        let opening = BookFiles.$fault.withValue({ call, path in
            if call == .lock && path == place { tries.value += 1 }
            return nil
        }) { Task { let session = try await self.open(folder); done.value = true; await session.close() } }
        // It has asked for its turn, was refused, and asks again.
        try await until("it waits") { tries.value >= 3 || done.value }
        XCTAssertFalse(done.value)
        XCTAssertEqual(try names(), [])
        withExtendedLifetime(turn) {}
        turn = nil
        try await opening.value
        XCTAssertEqual(try names(), [Self.id])
    }

    // MARK: - Moves

    func testARenamedBookKeepsItsState() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        try mark(first, "first")
        let parent = work.appendingPathComponent("Elsewhere")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let moved = parent.appendingPathComponent("Renamed.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        // An older version of it that is opened before does not take its place.
        let backup = try copy(moved, "Backup.imageflow")
        try write(Self.project("Older"), backup, "project.json")
        let other = try await visit(backup)
        XCTAssertNotEqual(other.id, first)
        if try findsFolders() {
            XCTAssertEqual(other.notices, [.newID(previous: first, original: moved)])
        } else {
            XCTAssertEqual(other.question?.kind, .moved(lastSeen: folder, diskConnected: true))
        }
        let visit = try await visit(moved)
        XCTAssertEqual(visit.notices, [])
        XCTAssertEqual(visit.id, first)
        XCTAssertEqual(mark(first), "first")
        XCTAssertEqual(try home(first)?.path, moved.path)
        // Now it is known where the original is, and there is nothing left to ask.
        let again = try await self.visit(backup)
        XCTAssertNil(again.question)
        XCTAssertEqual(again.id, other.id)
    }

    /// Finder moves to another disk by copying and deleting: another folder with the same content, and the first is gone.
    func testABookMovedToAnotherDiskKeepsItsState() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say that a folder is gone") }
        let folder = try makeBook()
        let first = Self.id
        let session = try await open(folder)
        try await edit(session, ["project.json": Self.project("Edited"), "texts/new.md": "New"])
        try await session.save()
        try mark(first, "first")
        let moved = try copy(folder, "Other disk.imageflow")
        try FileManager.default.removeItem(at: folder)
        // The session was not closed in time, and holds the state.
        await assertThrows(.alreadyOpen) { try await self.open(moved) }
        await session.abandon()
        let visit = try await visit(moved)
        XCTAssertEqual(visit.notices, [])
        XCTAssertEqual(visit.question?.kind, .unseen, "nothing new to ask")
        XCTAssertEqual(mark(first), "first")
        XCTAssertEqual(try home(first)?.path, moved.path)
        XCTAssertEqual(try home(first)?.folder, try FolderIdentity(moved.path))
    }

    /// The home follows a session that is told of a move to another disk, so that the old folder does not count when it returns.
    func testTheStateBelongsToTheFolderTheSessionMovedTo() async throws {
        let folder = try makeBook()
        let session = try await open(folder)
        let moved = try copy(folder, "Moved.imageflow")
        let hidden = try copy(folder, "Hidden.imageflow")
        try FileManager.default.removeItem(at: folder)
        try await session.moved(to: moved, confirmed: try !findsFolders())
        XCTAssertEqual(try home()?.folder, try FolderIdentity(moved.path))
        await session.close()
        XCTAssertEqual(try home()?.folder, try FolderIdentity(moved.path))
        let visit = try await visit(hidden)
        XCTAssertEqual(visit.notices, [.newID(previous: Self.id, original: moved)])
    }

    // MARK: - Ids

    /// The home folder has become another book, so the id is free again.
    func testAnIDWhoseFolderBecameAnotherBookIsFree() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let moved = try copy(folder, "Moved.imageflow")
        let other = UUID().uuidString.lowercased()
        try write(Self.project("Another", id: other), folder, "project.json")
        try await visit(folder)
        let visit = try await visit(moved)
        XCTAssertEqual(visit.notices, [])
        XCTAssertEqual(visit.id, first)
    }

    func testAnOlderBookGetsAnIDWithItsFirstSaveThatUndoDoesNotTake() async throws {
        let folder = try makeBook()
        try write(Self.project("Before", id: nil), folder, "project.json")
        let before = try contents(folder)
        for _ in 1...2 { try await visit(folder) }
        XCTAssertEqual(try contents(folder), before, "a book that is only looked at was written")
        XCTAssertEqual(try names().count, 1)
        let session = try await open(folder)
        let own = await session.bookID
        let given = try XCTUnwrap(own)
        XCTAssertEqual(try names(), [given])
        // Also with an edit that does not touch the file.
        try await edit(session, ["texts/intro.md": "Edited"])
        try await session.save()
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before", id: given))
        try await edit(session, ["project.json": Self.project("After", id: nil)])
        _ = try await session.undo()
        _ = try await session.undo()
        let nothing = try await session.undo()
        XCTAssertNil(nothing)
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("Before", id: given).utf8))
        await session.close()

        // Taken away while the book is closed, as by an older version from git: it is still that book.
        try mark(given, "given")
        try write(Self.project("Older", id: nil), folder, "project.json")
        let visit = try await visit(folder)
        XCTAssertEqual(visit.id, given)
        XCTAssertEqual(mark(given), "given")
    }

    /// In a synced folder another Mac was first to save the book, and gave it an id. Both then have that one.
    func testAnIDFromAnotherMacIsTakenBeforeTheFirstSave() async throws {
        for open in [false, true] {
            let folder = try makeBook("Open \(open).imageflow")
            try write(Self.project("Before", id: nil), folder, "project.json")
            let theirs = Self.id
            let first = try await visit(folder).id
            try mark(first, "state")
            if open {
                let session = try await self.open(folder)
                try await edit(session, ["project.json": Self.project("Mine", id: nil)])
                try write(Self.project("Before", id: theirs), folder, "project.json")
                await session.checkOutside()
                let (id, state) = (await session.bookID, await session.current)
                XCTAssertEqual(id, theirs)
                XCTAssertNil(state.outsideChange, "an id is no conflict")
                XCTAssertTrue(state.hasUnsavedEdits)
                try await session.save()
                XCTAssertEqual(text(folder, "project.json"), Self.project("Mine", id: theirs))
                await session.close()
            } else {
                try write(Self.project("Before", id: theirs), folder, "project.json")
            }
            let visit = try await visit(folder)
            XCTAssertEqual(visit.id, theirs)
            XCTAssertNil(visit.question)
            XCTAssertEqual(mark(theirs), "state")
            XCTAssertFalse(try names().contains(first))
        }
    }

    func testAnIDThatIsNoneIsRefused() async throws {
        let folder = try makeBook()
        for bad in ["../../outside", "x", ""] {
            try write(Self.project("Before", id: bad), folder, "project.json")
            await assertThrows(.unreadable(file: "project.json", reason: "Its book ID is not valid.")) { try await self.open(folder) }
        }
        XCTAssertEqual(try names(), [])
        // The same id, however it is written.
        try write(Self.project("Before", id: Self.id.uppercased()), folder, "project.json")
        try await visit(folder)
        try await change(folder, "Edited")
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before", id: Self.id.uppercased()))
        XCTAssertEqual(try names(), [Self.id])
    }

    // MARK: - Folders that cannot be written

    func testABookThatCannotBeWrittenSaysSoAndOpensReadOnly() async throws {
        guard try keepsPermissions() else { throw XCTSkip("the volume keeps no permissions") }
        let original = try makeBook()
        try await visit(original)
        let copied = try copy(original, "Copy.imageflow")
        let old = try makeBook("Old.imageflow")
        try write(Self.project("Before", id: nil), old, "project.json")
        let known = try names()
        for folder in [original, copied, old] {
            chmod(folder.path, 0o555)
            defer { chmod(folder.path, 0o755) }
            await assertThrows(.notWritable(folder.lastPathComponent)) { try await self.open(folder) }
            XCTAssertEqual(try names(), known, "a failed opening left state")
            let session = try await open(folder, access: .readOnly)
            let project = await session.current.snapshot.project
            XCTAssertFalse(project.isEmpty)
            await session.close()
        }
        // Locked in Finder, and a folder of texts that is not the user's.
        chflags(original.path + "/project.json", UInt32(UF_IMMUTABLE))
        await assertThrows(.notWritable("project.json")) { try await self.open(original) }
        chflags(original.path + "/project.json", 0)
        chmod(original.path + "/texts", 0o555)
        await assertThrows(.notWritable("texts")) { try await self.open(original) }
        chmod(original.path + "/texts", 0o755)
        // While it is open.
        let session = try await open(original)
        try await edit(session, ["project.json": Self.project("Edited")])
        chmod(original.path, 0o555)
        await assertThrows(.notWritable(original.lastPathComponent)) { try await session.save() }
        chmod(original.path, 0o755)
        try await session.save()
        await session.close()
    }

    // MARK: - Clones

    /// A disk that was restored or cloned has the folder with the same numbers, in an older version.
    func testAnOlderVersionInTheSameFolderIsReported() async throws {
        let folder = try makeBook()
        try await visit(folder)
        var home = try XCTUnwrap(try home())
        (home.content, home.changed) = ("later", home.changed + 1_000_000_000)
        try home.write(try stateFolder().path)
        for notices in [[BookNotice.olderBook], []] {
            let visit = try await visit(folder)
            XCTAssertEqual(visit.notices, notices)
            XCTAssertEqual(visit.id, Self.id)
        }
        // A change while the book was closed is nothing special.
        try write(Self.project("Changed"), folder, "project.json")
        let visit = try await visit(folder)
        XCTAssertEqual(visit.notices, [])
    }
}
