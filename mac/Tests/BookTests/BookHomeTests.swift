import XCTest
@testable import ImageFlowBook

/// Which folder a book's state on this Mac belongs to: copies, moves, backups, and what Electron left.
final class BookHomeTests: BookTestCase {
    private func id(_ folder: URL) throws -> String? { BookFormat.id(of: try Data(contentsOf: folder.appendingPathComponent("project.json"))) }

    /// Opens and closes a book, and returns what was reported.
    @discardableResult
    private func visit(_ folder: URL) async throws -> [BookNotice] {
        let session = try await open(folder)
        await session.close()
        return session.openNotices
    }

    private func copy(_ folder: URL, _ name: String) throws -> URL {
        let copy = work.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: copy)
        return copy
    }

    /// A mark in a state folder, to see where the state goes.
    private func mark(_ id: String, _ text: String) throws { try write(text, try stateFolder(id), "mark") }
    private func mark(_ id: String) -> String? { text(BookClaim.url(id, locations), "mark") }

    private func names() throws -> [String] { try BookFiles.names(in: locations.books.path).filter { $0 != "claims.lock" }.sorted() }

    // MARK: - One folder after another

    func testAFinderCopyGetsItsOwnID() async throws {
        let folder = try makeBook()
        let first = Self.id
        let session = try await open(folder)
        try mark(first, "first")
        let duplicate = try copy(folder, "Book copy.imageflow")
        let before = try contents(folder)

        // Also while the original is open.
        let other = try await open(duplicate)
        XCTAssertEqual(other.openNotices, [.newID(previous: first, original: .at(folder))])
        let second = try XCTUnwrap(try id(duplicate))
        XCTAssertNotEqual(second, first)
        XCTAssertNil(mark(second))
        XCTAssertEqual(other.stateFolder, BookClaim.url(second, locations))
        // No edit, so nothing to undo and nothing to save.
        let state = await other.current
        XCTAssertNil(state.history.undo)
        XCTAssertFalse(state.hasUnsavedEdits)
        XCTAssertEqual(text(duplicate, "project.json"), Self.project("Before", id: second), "only the id changed")
        await other.close()
        await session.close()
        XCTAssertEqual(try contents(folder), before)

        for (folder, expected) in [(duplicate, second), (folder, first)] {
            let notices = try await visit(folder)
            XCTAssertEqual(notices, [])
            XCTAssertEqual(try id(folder), expected)
        }
    }

    func testARenamedBookKeepsItsState() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        try mark(first, "first")
        let parent = work.appendingPathComponent("Elsewhere")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let moved = parent.appendingPathComponent("Renamed.imageflow", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        // A copy that is opened before the renamed original does not take its place where the volume can find a folder by
        // its number. exFAT cannot; there the two change roles, and still share nothing.
        if try fileSystem() != "exfat" {
            let duplicate = try copy(moved, "Copy.imageflow")
            let notices = try await visit(duplicate)
            XCTAssertEqual(notices, [.newID(previous: first, original: .at(moved))])
        }
        let notices = try await visit(moved)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(try id(moved), first)
        XCTAssertEqual(mark(first), "first")
        XCTAssertEqual(try home(first)?.path, moved.path)
    }

    private func fileSystem() throws -> String {
        var info = statfs()
        guard statfs(work.path, &info) == 0 else { throw BookFiles.failure("Reading", work.path) }
        return withUnsafePointer(to: &info.f_fstypename) { $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) } }
    }

    /// Finder moves to another disk by copying and deleting: another folder with the same content, and the first is gone.
    func testABookMovedToAnotherDiskKeepsItsState() async throws {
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
        await session.close()
        let notices = try await visit(moved)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(mark(first), "first")
        XCTAssertEqual(try home(first)?.path, moved.path)
        XCTAssertEqual(try home(first)?.folder, try FolderIdentity(moved.path))
    }

    /// The first is gone and this is another version: the same book, but its sync and history are of a later one.
    func testABackupKeepsTheIDAndStartsWithNewState() async throws {
        for change in ["project.json", "template/index.tsx"] {
            let folder = try makeBook()
            let first = Self.id
            let backup = try copy(folder, "Backup.imageflow")
            try write(change == "project.json" ? Self.project("Newer") : "export default 2;", folder, change)
            try await visit(folder)
            try mark(first, "first")
            try FileManager.default.removeItem(at: folder)
            // Restored to the same place, too.
            try FileManager.default.moveItem(at: backup, to: folder)
            let notices = try await visit(folder)
            guard case .stateSetAside(let aside)? = notices.first, notices.count == 1 else { return XCTFail("\(notices)") }
            XCTAssertEqual(text(aside, "mark"), "first", "the old state is kept")
            XCTAssertNil(mark(first))
            XCTAssertEqual(try id(folder), first)
            let again = try await visit(folder)
            XCTAssertEqual(again, [])
            try FileManager.default.removeItem(at: folder)
        }
    }

    /// Its disk is not connected. Whether this is that book, moved, cannot be known, so it is a copy.
    func testACopyOfABookThatIsOfflineGetsItsOwnID() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        try mark(first, "first")
        let duplicate = try copy(folder, "Copy.imageflow")
        var away = try XCTUnwrap(try home(first))
        let here = away.folder
        let hidden = work.appendingPathComponent("Offline.imageflow")
        try FileManager.default.moveItem(at: folder, to: hidden)
        for volume in ["00000000-1111-2222-3333-444444444444", nil] {
            away.folder = FolderIdentity(volume: volume, inode: here.inode, birth: here.birth)
            try away.write(try stateFolder(first).path)
            try write(Self.project("Before", id: first), duplicate, "project.json")
            let notices = try await visit(duplicate)
            XCTAssertEqual(notices, [.newID(previous: first, original: .offline(folder))])
            XCTAssertNotEqual(try id(duplicate), first)
        }
        // The disk is back: the original is what it was.
        away.folder = here
        try away.write(try stateFolder(first).path)
        try FileManager.default.moveItem(at: hidden, to: folder)
        let notices = try await visit(folder)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(mark(first), "first")
    }

    /// The first time a `bookId` is seen on a Mac, as for a book that sync or a person brought: it keeps it.
    func testAReceivedBookKeepsItsIDAndClaimsNothing() async throws {
        let folder = try makeBook()
        let approvals = try XCTUnwrap(locations.electronApprovals)
        try FileManager.default.createDirectory(at: approvals, withIntermediateDirectories: true)
        try write("{\"trust:book\":{\"path\":\"trusted\"}}", approvals, "volume-00000000-1111-2222-3333-444444444444-5-6.json")
        let notices = try await visit(folder)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(try id(folder), Self.id)
        XCTAssertNil(text(try stateFolder(), "approvals.json"))
    }

    /// The home folder has become another book, so the id is free again.
    func testAnIDWhoseFolderBecameAnotherBookIsFree() async throws {
        let folder = try makeBook()
        let first = Self.id
        try await visit(folder)
        let moved = try copy(folder, "Moved.imageflow")
        let other = UUID().uuidString.lowercased()
        try write(Self.project("Another", id: other), folder, "project.json")
        try await visit(folder)
        XCTAssertEqual(try id(folder), other)
        let notices = try await visit(moved)
        XCTAssertEqual(notices, [])
        XCTAssertEqual(try id(moved), first)
    }

    // MARK: - Books without an id

    func testAnOlderBookGetsAnIDThatUndoDoesNotTake() async throws {
        let folder = try makeBook()
        try write(Self.project("Before", id: nil), folder, "project.json")
        let reader = try await open(folder, access: .readOnly)
        await reader.close()
        XCTAssertNil(try id(folder))
        let session = try await open(folder)
        let given = try XCTUnwrap(try id(folder))
        XCTAssertEqual(session.openNotices, [])
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before", id: given))
        try await edit(session, ["project.json": Self.project("After", id: nil)])
        _ = try await session.undo()
        let nothing = try await session.undo()
        XCTAssertNil(nothing)
        let project = await session.current.snapshot.project
        XCTAssertEqual(project, Data(Self.project("Before", id: given).utf8))
        await session.close()

        // Taken away while the book is closed, as by an older version from git: it is still that book.
        try mark(given, "given")
        try write(Self.project("Older", id: nil), folder, "project.json")
        try await visit(folder)
        XCTAssertEqual(try id(folder), given)
        XCTAssertEqual(mark(given), "given")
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
        XCTAssertEqual(text(folder, "project.json"), Self.project("Before", id: Self.id.uppercased()))
        XCTAssertEqual(try names(), [Self.id])
    }

    // MARK: - What Electron left

    private let line = "{\"version\":1,\"checkpoint\":\"one\"}\n"

    /// History, a sync record with its companions, approvals, and what is not taken over.
    private func leaveState(_ folder: URL, syncedAs id: String?, approvals: String = "{\"photo:one\":{\"path\":\"/x/one.jpg\"},\"trust:book\":{\"path\":\"trusted\"}}") throws -> URL {
        let state = try electronFolder(folder)
        for name in ["history", "sync/staged"] { try FileManager.default.createDirectory(at: state.appendingPathComponent(name), withIntermediateDirectories: true) }
        try write(line, state, "history/ledger.jsonl")
        let synced = id.map { ",\"lastSynced\":{\"commitId\":\"c\",\"bookId\":\"\($0)\"}" } ?? ""
        try write("{\"version\":1, \"remoteId\":\"r\"\(synced)}\n", state, "sync/sync.json")
        try write("{\"version\":1,\"record\":\"digest\"}\n", state, "sync/sync-marks.json")
        try write("{\"version\":1}\n", state, "sync/sync-cover.json")
        try write("x", state, "sync/staged/blob")
        try write("{}", state, "writer.lock")
        let access = try XCTUnwrap(locations.electronApprovals)
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        try write(approvals, access, try FolderIdentity.electronKey(of: folder.path) + ".json")
        return state
    }

    private static let taken = ["history/ledger.jsonl", "sync/sync.json", "sync/sync-marks.json", "sync/sync-cover.json"]

    func testElectronsStateIsTakenOverOnce() async throws {
        let folder = try makeBook()
        let old = try leaveState(folder, syncedAs: Self.id)
        let (before, access) = (try contents(old), try contents(locations.electronApprovals!))
        for round in 1...2 {
            try await visit(folder)
            let state = try stateFolder()
            for name in Self.taken where round == 1 || name != Self.taken[0] { XCTAssertEqual(text(state, name), text(old, name), name) }
            XCTAssertEqual(try contents(state).keys.sorted(), (Self.taken + ["approvals.json", "home.json", "writer.lock"]).sorted())
            XCTAssertEqual(text(state, "approvals.json"), text(locations.electronApprovals!, try FolderIdentity.electronKey(of: folder.path) + ".json"))
            // The second opening does not bring the old state back over the new.
            try write(line + line, state, Self.taken[0])
        }
        XCTAssertEqual(text(try stateFolder(), Self.taken[0]), line + line)
        XCTAssertEqual(try contents(old), before, "Electron's folder was changed")
        XCTAssertEqual(try contents(locations.electronApprovals!), access)
    }

    /// Stopped anywhere, the next opening ends the same way: one state folder, complete, under the id the book has.
    func testTakingOverCanBeInterruptedAnywhere() async throws {
        enum Kind: CaseIterable { case same, noID, copy }
        for kind in Kind.allCases {
            var stops = 0
            for stop in 0... {
                try? FileManager.default.removeItem(at: locations.books)
                let folder = try makeBook("\(kind)-\(stop).imageflow")
                let first = Self.id
                var book = folder
                if kind == .noID { try write(Self.project("Before", id: nil), folder, "project.json") }
                if kind == .copy {
                    try await visit(folder)
                    book = try copy(folder, "\(kind)-\(stop)-copy.imageflow")
                }
                _ = try leaveState(book, syncedAs: kind == .noID ? nil : first)
                let count = Box(0)
                var claim = BookClaim(book.path, locations) { _ in
                    defer { count.value += 1 }
                    if count.value == stop { throw Injected() }
                }
                var stopped = false
                // An error at the write of the project undoes it. A crash does not, which the copy of the store's folder shows.
                do { _ = try claim.settle() } catch is Injected { stopped = true }
                if stopped {
                    let session = try await open(book)
                    await session.close()
                }
                let id = try XCTUnwrap(try id(book)), state = try stateFolder(id)
                XCTAssertEqual(id == first, kind == .same, "\(kind) \(stop)")
                XCTAssertEqual(text(state, "history/ledger.jsonl"), line)
                XCTAssertNotNil(text(state, "approvals.json"))
                XCTAssertEqual(text(state, "sync/sync.json") != nil, kind != .copy, "a copy does not go on with the sync of the original")
                XCTAssertEqual(try home(id)?.folder, try FolderIdentity(book.path))
                XCTAssertEqual(try names(), kind == .copy ? [first, id].sorted() : [id], "\(kind) \(stop)")
                XCTAssertEqual(try contents(book).keys.filter { $0.contains(".tmp") }, [])
                if !stopped { stops = stop; break }
            }
            XCTAssertGreaterThanOrEqual(stops, kind == .same ? 3 : 7)
        }
    }

    /// Killed after the book has its new id, before its state has its name.
    func testStateThatWaitsForItsNameIsUsed() async throws {
        let folder = try makeBook()
        try await visit(folder)
        try mark(Self.id, "first")
        try write("half", try stateFolder("new-" + UUID().uuidString.lowercased()), "mark")
        rename(try stateFolder().path, locations.books.path + "/new-" + Self.id)
        try await visit(folder)
        XCTAssertEqual(mark(Self.id), "first")
        XCTAssertEqual(try names(), [Self.id], "what was never complete is removed")
    }

    /// In Electron a copy and its original each had state of their own under one id. The one that syncs under it keeps it,
    /// also when the copy is opened first.
    func testACopyOpenedFirstDoesNotTakeTheIDOfTheSyncedBook() async throws {
        guard try fileSystem() != "exfat" else { throw XCTSkip("exFAT cannot say whether the other folder exists") }
        let folder = try makeBook()
        let first = Self.id
        _ = try leaveState(folder, syncedAs: first)
        let duplicate = try copy(folder, "Copy.imageflow")
        let notices = try await visit(duplicate)
        XCTAssertEqual(notices, [.newID(previous: first, original: .at(folder))])
        XCTAssertNotEqual(try id(duplicate), first)
        let own = try await visit(folder)
        XCTAssertEqual(own, [])
        XCTAssertEqual(try id(folder), first)
        XCTAssertNotNil(text(try stateFolder(first), "sync/sync.json"))
    }

    /// Before the volume's UUID, Electron used the device number, which changes with a restart. Entries that contradict
    /// each other allow nothing.
    func testOlderApprovalsAreMerged() async throws {
        let folder = try makeBook()
        guard FolderIdentity.volume(folder.path) != nil else { throw XCTSkip("a volume without a UUID") }
        let access = try XCTUnwrap(locations.electronApprovals), identity = try FolderIdentity(folder.path)
        try FileManager.default.createDirectory(at: access, withIntermediateDirectories: true)
        let end = "-\(identity.inode)-\(identity.birth).json"
        try write("{\"photo:a\":{\"path\":\"/a\"},\"photo:b\":{\"path\":\"/b\"}}", access, "16777234" + end)
        try write("{\"photo:b\":{\"path\":\"/other\"},\"photo:c\":{\"path\":\"/c\"}}", access, "16777235" + end)
        try write("{\"photo:d\":{\"path\":\"/d\"}}", access, "16777234-\(identity.inode)-1.json")
        try write("damaged", access, "16777236" + end)
        try await visit(folder)
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), "{\"photo:a\":{\"path\":\"/a\"},\"photo:c\":{\"path\":\"/c\"}}")
    }
}
