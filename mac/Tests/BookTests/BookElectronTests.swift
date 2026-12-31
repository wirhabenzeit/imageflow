import XCTest
import ImageFlowBookCore
@testable import ImageFlowBook
@testable import ImageFlowLegacyImport

/// What ImageFlow 1.0 left on this Mac, and the bridge (1.1) while it still runs.
final class BookElectronTests: BookTestCase {
    private let line = "{\"version\":1,\"checkpoint\":\"one\"}\n"
    private static let remote = "\"remoteId\":\"r\""
    private static func synced(_ id: String?) -> String { "\"lastSynced\":{\"commitId\":\"c\"" + (id.map { ",\"bookId\":\"\($0)\"" } ?? "") + "}" }

    /// History, a sync record with its companions, approvals, the index of previews, and what is not taken over.
    @discardableResult
    private func leaveState(_ folder: URL, sync: String...) throws -> URL {
        let state = try electronFolder(folder), key = try FolderIdentity.electronKey(of: folder.path)
        for name in ["history", "sync/staged"] { try FileManager.default.createDirectory(at: state.appendingPathComponent(name), withIntermediateDirectories: true) }
        try write(line, state, "history/ledger.jsonl")
        try write("{\(([" \"version\":1"] + sync).joined(separator: ", "))}\n", state, "sync/sync.json")
        try write("{\"version\":1,\"record\":\"digest\"}\n", state, "sync/sync-marks.json")
        try write("{\"version\":1}\n", state, "sync/sync-cover.json")
        try write("x", state, "sync/staged/blob")
        try write("{}", state, "writer.lock")
        for (place, text) in [(locations.electronApprovals!, "{\"photo:one\":{\"path\":\"/x/one.jpg\"},\"trust:book\":{\"path\":\"trusted\"}}"),
                              (locations.electronSources!, "{\"photo:one\":{\"snapshot\":\"s\"}}")] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try write(text, place, key + ".json")
        }
        return state
    }

    private static let taken = ["history/ledger.jsonl", "sync/sync.json", "sync/sync-marks.json", "sync/sync-cover.json"]

    // MARK: - Taking over

    func testStateIsTakenOver() async throws {
        let folder = try makeBook()
        let old = try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
        let key = try FolderIdentity.electronKey(of: folder.path)
        let (before, access) = (try contents(old), try contents(locations.electronApprovals!))
        for round in 1...2 {
            let visit = try await visit(folder)
            XCTAssertNil(visit.question)
            XCTAssertEqual(visit.id, Self.id)
            let state = try stateFolder()
            for name in Self.taken where round == 1 || name != Self.taken[0] { XCTAssertEqual(text(state, name), text(old, name), name) }
            XCTAssertEqual(try contents(state).keys.sorted(), (Self.taken + ["approvals.json", "sources.json", "home.json", "writer.lock"]).sorted())
            XCTAssertEqual(text(state, "approvals.json"), text(locations.electronApprovals!, key + ".json"))
            XCTAssertEqual(text(state, "sources.json"), text(locations.electronSources!, key + ".json"))
            // The second opening does not bring the old state back over the new.
            try write(line + line, state, Self.taken[0])
        }
        XCTAssertEqual(text(try stateFolder(), Self.taken[0]), line + line)
        XCTAssertEqual(try contents(old), before, "1.0's folder was changed")
        XCTAssertEqual(try contents(locations.electronApprovals!), access)
    }

    /// What was changed since does not come back from 1.0 when the state here is lost, or the book gets another id.
    func testStateIsTakenOverOnlyOnce() async throws {
        for damage in ["home", "id"] {
            let folder = try makeBook(damage + ".imageflow")
            try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
            try await visit(folder)
            try write("{}", try stateFolder(), "approvals.json")
            if damage == "home" { try write("damaged", try stateFolder(), "home.json") } else {
                Self.id = BookFiles.newName()
                try write(Self.project("Another"), folder, "project.json")
            }
            let session = try await open(folder)
            let (approvals, question) = (await session.approvals, await session.question)
            XCTAssertNil(approvals, damage)
            XCTAssertEqual(question?.kind, damage == "home" ? .restored(unfinishedSave: false) : .otherID)
            XCTAssertNil(text(try stateFolder(), "sync/sync.json"))
            await session.close()
            try? FileManager.default.removeItem(at: locations.books.appendingPathComponent(Self.id))
            let reader = try await open(folder, access: .readOnly)
            let read = await reader.approvals
            XCTAssertNotEqual(read.map { String(decoding: $0, as: UTF8.self).contains("trust:book") }, true)
            await reader.close()
        }
        // Killed between the state and the note that it was taken: made up for with the next opening.
        let folder = try makeBook()
        try leaveState(folder, sync: Self.remote)
        try await visit(folder)
        try FileManager.default.removeItem(at: locations.books.appendingPathComponent("legacy-import"))
        try await visit(folder)
        XCTAssertTrue(try ElectronState(folder.path, locations).isTaken)
        XCTAssertTrue(try ElectronState(folder.path, locations).isSettled)
    }

    /// Nor does the history: with its file lost here, 1.0's old one is not shown in its place.
    func testTheHistoryIsTakenOverOnlyOnce() async throws {
        let folder = try makeBook()
        try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
        let reader = try await open(folder, access: .readOnly), before = try await reader.savedHistory()
        XCTAssertEqual(before.lines, Data(line.utf8), "not taken over yet")
        await reader.close()
        try await visit(folder)
        try FileManager.default.removeItem(at: try stateFolder().appendingPathComponent("history/ledger.jsonl"))
        let session = try await open(folder), after = try await session.savedHistory()
        XCTAssertEqual(after.lines, Data())
        await session.close()
    }

    /// Stopped anywhere, the next opening ends the same way: one state folder, complete.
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
                if kind == .noID { try leaveState(book, sync: Self.remote) } else { try leaveState(book, sync: Self.remote, Self.synced(first)) }
                let before = try contents(book)
                let count = Box(0)
                var stopped = false
                do {
                    // Made in here: it goes with the interruption, as in `BookSession.open` and as with the process. While it lives it holds the
                    // lock across the apps, and the book is rightly refused.
                    var claim = BookClaim(book.path, locations) { _ in
                        defer { count.value += 1 }
                        if count.value == stop { throw Injected() }
                    }
                    _ = try claim.settle()
                } catch is Injected { stopped = true }
                let id = try await visit(book).id, state = try stateFolder(id)
                XCTAssertEqual(id == first, kind == .same, "\(kind) \(stop)")
                XCTAssertEqual(text(state, "history/ledger.jsonl"), line)
                XCTAssertNotNil(text(state, "approvals.json"))
                XCTAssertEqual(text(state, "sync/sync.json") != nil, kind != .copy, "a copy does not go on with the sync of the original")
                XCTAssertEqual(try home(id)?.folder, try FolderIdentity(book.path))
                XCTAssertEqual(try names(), kind == .copy ? [first, id].sorted() : [id], "\(kind) \(stop)")
                XCTAssertEqual(try contents(book), before)
                if !stopped { stops = stop; break }
            }
            XCTAssertEqual(stops, 2)
        }
    }

    /// Releases before ADR 0010 kept the history inside the book.
    func testHistoryInsideTheBookIsTakenOver() async throws {
        let folder = try makeBook()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".imageflow/history"), withIntermediateDirectories: true)
        try write(line, folder, ".imageflow/history/ledger.jsonl")
        try await visit(folder)
        XCTAssertEqual(text(try stateFolder(), "history/ledger.jsonl"), line)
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

    func testReadOnlyShowsWhatTheUserAllowedIn1_0() async throws {
        let folder = try makeBook()
        try leaveState(folder, sync: Self.remote)
        let session = try await open(folder, access: .readOnly)
        let approvals = await session.approvals
        XCTAssertEqual(approvals.map { String(decoding: $0, as: UTF8.self) },
                       text(locations.electronApprovals!, try FolderIdentity.electronKey(of: folder.path) + ".json"))
        await session.close()
        XCTAssertEqual(try names(), [])
        // Taken over, only what is here counts.
        try await visit(folder)
        try write("{}", try stateFolder(), "approvals.json")
        let later = try await open(folder, access: .readOnly)
        let now = await later.approvals
        XCTAssertEqual(now, Data("{}".utf8))
        await later.close()
    }

    // MARK: - Two folders with one id

    /// Which of the two is the book, by what their sync records say, whichever is opened first.
    func testTheCopyThatSyncsIsTheBook() async throws {
        guard try findsFolders() else { throw XCTSkip("the volume cannot say where the other folder is") }
        let stopped = "\"enabled\":false"
        // What the sync records of the book and of the other folder say, given the id.
        let cases: [(String, (String) -> [String], (String) -> [String]?)] = [
            ("never synced", { [Self.remote, Self.synced($0)] }, { _ in nil }),
            ("Sync This Copy Instead", { [Self.remote, "\"enabled\":true", Self.synced($0)] }, { [Self.remote, stopped, Self.synced($0)] }),
            ("before its first sync", { _ in [Self.remote, "\"enabled\":true"] }, { [Self.remote, stopped, Self.synced($0)] }),
            ("a record without an id", { _ in [Self.remote, Self.synced(nil)] }, { _ in nil }),
            ("a stopped one is still the one that synced", { [Self.remote, stopped, Self.synced($0)] }, { _ in nil }),
            ("a record of another book says nothing", { _ in [stopped, Self.synced(nil)] }, { _ in [Self.remote, Self.synced(UUID().uuidString)] }),
        ]
        for (name, book, other) in cases {
            for bookFirst in [true, false] {
                let folder = try makeBook("\(name) \(bookFirst).imageflow"), first = Self.id
                let duplicate = try copy(folder, "\(name) \(bookFirst) copy.imageflow")
                try leaveState(folder, sync: book(first).joined(separator: ","))
                if let records = other(first) { try leaveState(duplicate, sync: records.joined(separator: ",")) }
                for folder in bookFirst ? [folder, duplicate] : [duplicate, folder] { try await visit(folder) }
                let (mine, theirs) = (try await visit(folder), try await visit(duplicate))
                XCTAssertEqual(mine.id, first, "\(name), book first: \(bookFirst)")
                XCTAssertNotEqual(theirs.id, first)
                XCTAssertEqual(text(try stateFolder(first), "sync/sync.json"), text(try electronFolder(folder), "sync/sync.json"))
                let kept = text(try stateFolder(theirs.id), "sync/sync.json")
                XCTAssertEqual(kept, other(first)?.contains(stopped) == true ? "{\"enabled\":false,\"version\":1}" : nil, "what the user chose for the copy")
            }
        }
    }

    /// The book that syncs is on a disk that is not connected, and was never open in this app.
    func testACopyOfASyncedBookThatIsOffline() async throws {
        for answer in [BookAnswer.same, .separate] {
            let folder = try makeBook("\(answer).imageflow")
            let state = try leaveState(folder, sync: Self.remote, Self.synced(Self.id))
            let duplicate = try copy(folder, "\(answer) copy.imageflow")
            try FileManager.default.removeItem(at: folder)
            let key = "volume-00000000-1111-2222-3333-444444444444-\(Int.random(in: 1000...9999))-6"
            for place in [locations.electronApprovals!, locations.electronSources!] {
                for name in try BookFiles.names(in: place.path) { try FileManager.default.moveItem(at: place.appendingPathComponent(name), to: place.appendingPathComponent(key + ".json")) }
            }
            try FileManager.default.moveItem(at: state, to: state.deletingLastPathComponent().appendingPathComponent(key))
            let visit = try await visit(duplicate)
            XCTAssertEqual(visit.question?.kind, .moved(lastSeen: nil, diskConnected: false))
            XCTAssertNotEqual(visit.id, Self.id)
            XCTAssertNil(text(try stateFolder(visit.id), "sync/sync.json"))
            let answered = try await self.visit(duplicate, answer: answer).id
            XCTAssertEqual(answered == Self.id, answer == .same)
            XCTAssertEqual(text(BookClaim.url(answered, locations), "sync/sync.json") != nil, answer == .same)
            XCTAssertEqual(text(BookClaim.url(answered, locations), "approvals.json") != nil, answer == .same)
            for place in [locations.electronState!, locations.electronApprovals!, locations.electronSources!] { try FileManager.default.removeItem(at: place) }
        }
    }

    /// And 1.0 was cut off in a pull of it. Its state is half one version's, and only its own folder can be finished.
    func testACopyOfAnOfflineBookWithAnUnfinishedSync() async throws {
        let folder = try makeBook()
        let state = try leaveState(folder, sync: Self.remote, Self.synced(Self.id), "\"pull\":{}")
        let duplicate = try copy(folder, "Copy.imageflow")
        try FileManager.default.removeItem(at: folder)
        let place = state.deletingLastPathComponent().appendingPathComponent("volume-00000000-1111-2222-3333-444444444444-1234-6")
        try FileManager.default.moveItem(at: state, to: place)
        let before = try contents(place), session = try await open(duplicate)
        let question = await session.question
        XCTAssertEqual(question?.kind, .moved(lastSeen: nil, diskConnected: false))
        await assertThrows(.unfinishedSync) { try await session.answer(.same) }
        await session.close()
        XCTAssertEqual(try contents(place), before)
        let id = try await visit(duplicate, answer: .separate).id
        XCTAssertNotEqual(id, Self.id)
        XCTAssertNil(text(try stateFolder(id), "sync/sync.json"))
    }

    /// The choices of a copy that gets an id of its own: how it starts to sync, and where its originals already are.
    func testWhatACopyKeepsOfItsSyncRecord() async throws {
        let folder = try makeBook()
        try await visit(folder)
        for (record, kept) in [(["\"startWith\":\"s\"", "\"copiedFrom\":{\"bookId\":\"b\"}"], "{\"copiedFrom\":{\"bookId\":\"b\"},\"startWith\":\"s\",\"version\":1}"),
                               ([Self.remote, Self.synced(Self.id), "\"abandoned\":{}"], nil), ([Self.remote], nil)] {
            let duplicate = try copy(folder, "Copy \(BookFiles.newName()).imageflow")
            try leaveState(duplicate, sync: record.joined(separator: ","))
            let id = try await visit(duplicate).id
            XCTAssertEqual(text(try stateFolder(id), "sync/sync.json"), kept)
            XCTAssertNil(text(try stateFolder(id), "sync/sync-marks.json"))
        }
    }

    func testAnUnfinishedSyncIsRefusedAlsoWhenItIsInOurState() async throws {
        let folder = try makeBook()
        try await visit(folder)
        try BookClaim.put(Data("{\"version\":1,\"pull\":{}}".utf8), try stateFolder().path, "sync/sync.json")
        await assertThrows(.unfinishedSync) { try await self.open(folder) }
        await assertThrows(.unfinishedSync) { try await self.open(folder, access: .readOnly) }
    }

    // MARK: - The Electron app is running

    /// The record that an Electron app writes of itself is not asked any more, whoever it names: here a process that runs, in each place such a record can be.
    /// What keeps the bridge out is the lock of the kernel, which it holds as well.
    func testOnlyTheLockOfBothAppsSaysThatABookIsOpenThere() async throws {
        let folder = try makeBook(), state = try electronFolder(folder)
        try FileManager.default.createDirectory(at: state.appendingPathComponent("writer-lock-acquire"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".imageflow"), withIntermediateDirectories: true)
        for (place, name) in [(state, "writer.lock"), (state, "writer-lock-acquire/owner.json"), (folder, ".imageflow/writer.lock")] {
            try write("{\"version\":1,\"pid\":\(getpid()),\"token\":\"t\"}", place, name)
        }
        let before = try contents(folder), theirs = try contents(state), bridge = try Bridge(try lockFile(folder))
        XCTAssertTrue(bridge.holds)
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        XCTAssertEqual(try contents(folder), before)
        XCTAssertEqual(try names(), [])
        bridge.end()
        let session = try await open(folder)
        XCTAssertFalse(try Bridge(try lockFile(folder)).holds)
        await session.close()
        XCTAssertEqual(try contents(state), theirs)
    }

    /// Reads nothing of a pull, and says when it is asked to.
    private struct Reader: StagedStateReader {
        struct Hopeless: Error {}
        let asked: @Sendable () -> Void
        func state(_ bytes: Data, digest: String) throws -> any StagedState { asked(); throw Hopeless() }
        func check(project: Data, photos: Data) throws {}
        func ownedFiles(_ project: Data) throws -> [String] { [] }
        func stateRevision(project: Data, photos: Data, files: [String: FileReading], template: [String: FileReading]) throws -> String { throw Hopeless() }
    }
    /// A pull that Electron marked and did not finish, whose staged state is there.
    private func leavePull(_ folder: URL) throws -> URL {
        let digest = BookFiles.digest(Data("state".utf8))
        let state = try leaveState(folder, sync: Self.remote, Self.synced(Self.id),
                                   "\"pull\":{\"targetCommit\":\"\(BookFiles.newName())\",\"stateDigest\":\"\(digest)\",\"bookStateRevision\":\"\(digest)\",\"templateChanged\":false}")
        try write("state", state, "sync/staged/" + digest)
        return state
    }

    /// While the bridge may be at a pull of its own, it is not ended here; and while it is ended here, the bridge does not get the book.
    func testAStagedPullIsEndedOnlyWithTheLockOfBothApps() async throws {
        let folder = try makeBook(), state = try leavePull(folder), file = try lockFile(folder), locations = self.locations
        let before = (try contents(folder), try contents(state)), asked = Box(0)
        let bridge = try Bridge(file)
        XCTAssertTrue(bridge.holds)
        XCTAssertThrowsError(try FolderLock(FolderIdentity(folder.path), locations)) { XCTAssertEqual($0 as? BookError, .alreadyOpen) }
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        // Nor with the lock of another folder.
        let other = try makeBook("Other.imageflow"), wrong = try FolderLock(FolderIdentity(other.path), locations), reader = Reader { asked.value += 1 }
        XCTAssertThrowsError(try ElectronPull.resume(folder.path, locations, holding: wrong, reader: reader) { _ in }) { XCTAssertEqual($0 as? BookError, .busy) }
        XCTAssertThrowsError(try PullRun.resume(folder.path, locations, holding: wrong, reader: reader)) { XCTAssertEqual($0 as? BookError, .busy) }
        XCTAssertEqual(asked.value, 0)
        XCTAssertEqual(try contents(folder), before.0)
        XCTAssertEqual(try contents(state), before.1)
        bridge.end()

        let refused = Box(0)
        let held = try FolderLock(FolderIdentity(folder.path), locations)
        // The staged state cannot be read, so the pull is given up, as Electron does.
        _ = try PullRun.resume(folder.path, locations, holding: held, reader: Reader { if (try? Bridge(file).holds) == false { refused.value += 1 } })
        XCTAssertEqual(refused.value, 1)
        XCTAssertNil(try ElectronState(folder.path, locations).sync()?.unfinished == true ? "unfinished" : nil)
        withExtendedLifetime(held) {}
    }

    /// The folder was moved to another disk. A bridge that had it open then still writes to the record under the old key, which is not taken from it.
    func testTheRecordOfAMovedFolderIsNotTakenFromTheBridge() async throws {
        let old = try makeBook(), state = try leavePull(old), key = try FolderIdentity.electronKey(of: old.path), file = try lockFile(old)
        let home = BookHome(path: old.path, folder: try FolderIdentity(old.path)), folder = try copy(old, "Moved.imageflow")
        try FileManager.default.removeItem(at: old)
        let held = try FolderLock(FolderIdentity(folder.path), locations), before = try contents(state), bridge = try Bridge(file)
        XCTAssertTrue(bridge.holds)
        XCTAssertThrowsError(try ElectronPull.follow(folder.path, from: key, home, locations, holding: held)) { XCTAssertEqual($0 as? BookError, .alreadyOpen) }
        XCTAssertEqual(try contents(state), before)
        bridge.end()
        let wrong = try FolderLock(home.folder, locations)
        XCTAssertThrowsError(try ElectronPull.follow(folder.path, from: key, home, locations, holding: wrong)) { XCTAssertEqual($0 as? BookError, .busy) }
        XCTAssertEqual(try contents(state), before)
    }
    /// And without the bridge it goes to the new key.
    func testTheRecordOfAMovedFolderFollowsIt() async throws {
        let old = try makeBook(), state = try leavePull(old), key = try FolderIdentity.electronKey(of: old.path), before = try contents(state)
        let home = BookHome(path: old.path, folder: try FolderIdentity(old.path)), folder = try copy(old, "Moved.imageflow")
        try FileManager.default.removeItem(at: old)
        try ElectronPull.follow(folder.path, from: key, home, locations, holding: FolderLock(FolderIdentity(folder.path), locations))
        XCTAssertFalse(FileManager.default.fileExists(atPath: state.path))
        XCTAssertEqual(try contents(try electronFolder(folder)), before)
    }
}
