import XCTest
@testable import ImageFlowBook
@testable import ImageFlowLegacyImport

/// The import of what the Electron app kept of books, at the start of the app and without the books (`LegacyImport.importBooks`), and what is left for the opening of each.
final class LegacyImportBooksTests: BookTestCase {
    private var local: URL { locations.books.deletingLastPathComponent() }
    private var importer: LegacyImport { LegacyImport(userData: local, settings: local, books: locations.books) }
    private var record: ImportRecord { ImportRecord(locations) }
    private let line = "{\"version\":1,\"checkpoint\":\"one\"}\n"
    private let approvals = "{\"trust:book\":{\"path\":\"trusted\"}}"

    /// The key of a folder on a disk that is not connected.
    private func away(_ inode: Int = Int.random(in: 1000...999_999)) -> String { "volume-00000000-1111-2222-3333-444444444444-\(inode)-6" }

    /// What the Electron app has under `key`: history, approvals, the index of previews, and a sync record with these members.
    @discardableResult
    private func leave(_ key: String, sync: String?...) throws -> URL {
        let state = locations.electronState!.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: state.appendingPathComponent("sync"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: state.appendingPathComponent("history"), withIntermediateDirectories: true)
        try write(line, state, "history/ledger.jsonl")
        let members = sync.compactMap { $0 }
        if !members.isEmpty { try write("{\((["\"version\":1"] + members).joined(separator: ","))}\n", state, "sync/sync.json") }
        for (place, text) in [(locations.electronApprovals!, approvals), (locations.electronSources!, "{\"photo:one\":{\"snapshot\":\"s\"}}")] {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try write(text, place, key + ".json")
        }
        return state
    }
    private static let remote = "\"remoteId\":\"r\""
    private func synced(_ id: String) -> String { "\"lastSynced\":{\"commitId\":\"c\",\"bookId\":\"\(id)\"}" }

    private func scan(upTo limit: Int = .max) -> [String] {
        let lines = Box<[String]>([])
        importer.importBooks(upTo: limit) { lines.value.append($0) }
        return lines.value
    }
    private func entry(_ key: String) throws -> ImportRecord.Entry? { try record.entry(ImportRecord.book(key)) }
    /// Everything under the app's folder, the Electron app's and this one's, but not when a record was written.
    private func everything() throws -> [String: String] { try contents(local) }

    // MARK: - Without the book

    /// The state of a book whose disk is away is made from the folder's identity alone, which the key names and `home.json` records.
    func testABookOnADiskThatIsAwayIsImported() async throws {
        let id = BookFiles.newName(), key = away(), old = try leave(key, sync: Self.remote, synced(id))
        let before = try contents(locations.electronState!)
        XCTAssertEqual(scan().count, 1)
        let state = try stateFolder(id), home = try XCTUnwrap(try home(id))
        XCTAssertEqual(home.folder, FolderIdentity(electronKey: key))
        XCTAssertEqual(home.formerKey, key)
        XCTAssertFalse(home.assigned)
        for name in ["history/ledger.jsonl", "sync/sync.json"] { XCTAssertEqual(text(state, name), text(old, name), name) }
        XCTAssertEqual(text(state, "approvals.json"), approvals)
        XCTAssertNotNil(text(state, "sources.json"))
        XCTAssertEqual(try entry(key)?.taken, true)
        XCTAssertEqual(try entry(key)?.waiting, .bookNotSeen)
        XCTAssertEqual(try contents(locations.electronState!), before, "the Electron app's folder was changed")
        XCTAssertEqual(importer.leftOver(), [], "a book that is away holds nothing back")
        // And where it was last seen, if the Electron app's list of recent books has the id once.
        let listed = BookFiles.newName(), other = away()
        try leave(other, sync: Self.remote, synced(listed))
        try write("[{\"id\":\"\(BookFiles.newName())\",\"path\":\"/Volumes/Away/Listed.imageflow\",\"title\":\"L\",\"openedAt\":\"2026-05-06T07:08:09.123Z\",\"bookId\":\"\(listed)\"}]", local, "recent-documents.json")
        _ = scan()
        XCTAssertEqual(try self.home(listed)?.path, "/Volumes/Away/Listed.imageflow")
        XCTAssertEqual(try self.home(id)?.path, "")
    }

    /// A second run changes nothing, not even a file's bytes.
    func testRunningItTwiceChangesNothing() async throws {
        let folder = try makeBook()
        try leave(try FolderIdentity.electronKey(of: folder.path), sync: Self.remote, synced(Self.id))
        try leave(away(), sync: Self.remote, synced(BookFiles.newName()))
        try leave(away(), sync: Self.remote)
        try leave(away(), sync: nil)
        XCTAssertEqual(scan().count, 4)
        let once = try everything()
        XCTAssertEqual(scan(), [], "nothing to say the second time")
        XCTAssertEqual(try everything(), once)
        XCTAssertEqual(try names().count, 2)
    }

    /// Cut off after any number of books, or between a book's state and its record, the next run ends as one that was never cut off.
    func testAnImportThatIsCutOffGoesOn() async throws {
        let ids = (0..<3).map { _ in BookFiles.newName() }, keys = [away(1001), away(1002), away(1003)]
        func fresh() throws {
            for place in [locations.books, locations.electronState!] { try? FileManager.default.removeItem(at: place) }
            for (key, id) in zip(keys, ids) { try leave(key, sync: Self.remote, synced(id)) }
            try leave(away(1004), sync: Self.remote)
        }
        func outcome() throws -> [String] { try names() + ((try record.all()).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.taken) \($0.value.waiting?.rawValue ?? "done")" }) }
        try fresh()
        _ = scan()
        let whole = try outcome()
        XCTAssertEqual(whole.count, 3 + 4)
        for stop in 0...4 {
            try fresh()
            XCTAssertEqual(scan(upTo: stop).count, stop)
            XCTAssertEqual(try names().count, min(stop, 3))
            _ = scan()
            XCTAssertEqual(try outcome(), whole, "cut off after \(stop)")
        }
        // Killed after the state was renamed into its place and before the record had it.
        try fresh()
        _ = scan()
        try FileManager.default.removeItem(at: record.folder.appendingPathComponent(ImportRecord.book(keys[1]) + ".json"))
        let before = try contents(try stateFolder(ids[1]))
        _ = scan()
        XCTAssertEqual(try outcome(), whole)
        XCTAssertEqual(try contents(try stateFolder(ids[1])), before)
    }

    // MARK: - What waits for the book

    func testWhatNeedsTheBookWaitsWithItsReason() async throws {
        let pull = away(), save = away(), noID = away(), never = away(), damaged = away(), device = "16777234-77-6"
        try leave(pull, sync: Self.remote, synced(BookFiles.newName()), "\"pull\":{}")
        try write("{}", try leave(save, sync: Self.remote, synced(BookFiles.newName())), "pending-save.json")
        try leave(noID, sync: Self.remote, "\"lastSynced\":{\"commitId\":\"c\"}")
        try leave(never, sync: nil)
        try write("damaged", try leave(damaged, sync: Self.remote), "sync/sync.json")
        try leave(device, sync: Self.remote, synced(BookFiles.newName()))
        _ = scan()
        XCTAssertEqual(try names(), [], "no state is made of any of them")
        for (key, reason) in [(pull, ImportRecord.Waiting.stagedPull), (save, .interruptedSave), (noID, .idInBook), (never, .idInBook), (damaged, .unreadable), (device, .folderUnknown)] {
            XCTAssertEqual(try entry(key)?.waiting, reason, key)
            XCTAssertEqual(try entry(key)?.taken, false)
        }
        let items = importer.items()
        XCTAssertEqual(items.filter { !$0.isDone && !$0.needsBook }.map(\.name), [ImportRecord.book(damaged)])
        XCTAssertEqual(importer.leftOver(), [ImportRecord.book(damaged)])
        XCTAssertEqual(importer.leftOver(retried: true), [], "no start reads it, so no update waits for it")
    }

    /// The opening of a book that was imported without it finds the state by the folder, and from then on nothing of the Electron app is asked of it: not its lock either.
    func testOpeningTheBookSettlesIt() async throws {
        let folder = try makeBook(), key = try FolderIdentity.electronKey(of: folder.path)
        let old = try leave(key, sync: Self.remote, synced(Self.id))
        _ = scan()
        XCTAssertEqual(try entry(key)?.waiting, .bookNotSeen)
        XCTAssertEqual(try home()?.path, folder.path)
        // A lock of the kind that names only its process, which is this one: the Electron app has the book open.
        try write("{\"version\":1,\"pid\":\(getpid()),\"token\":\"t\"}", old, "writer.lock")
        await assertThrows(.alreadyOpen) { try await self.open(folder) }
        XCTAssertEqual(try entry(key)?.waiting, .bookNotSeen)
        try FileManager.default.removeItem(at: old.appendingPathComponent("writer.lock"))

        let visit = try await visit(folder)
        XCTAssertNil(visit.question)
        XCTAssertEqual(visit.id, Self.id)
        XCTAssertEqual(text(try stateFolder(), "sync/sync.json"), text(old, "sync/sync.json"))
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), approvals)
        XCTAssertEqual(try home()?.assigned, true)
        XCTAssertEqual(try entry(key)?.isDone, true)
        XCTAssertEqual(try names(), [Self.id])
        // Settled: the lock is not looked for again, and what the Electron app writes later is not read.
        try write("{\"version\":1,\"pid\":\(getpid()),\"token\":\"t\"}", old, "writer.lock")
        try write("{}", locations.electronApprovals!, key + ".json")
        try await self.visit(folder)
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), approvals)
        XCTAssertEqual(scan(), [])
        XCTAssertEqual(try entry(key)?.isDone, true)
    }

    /// A book that never synced is known only by the book: its opening takes its state over, as ever, and says so in the record.
    func testABookWithoutAnIDInItsRecordIsTakenOverWhenItIsOpened() async throws {
        let folder = try makeBook(), key = try FolderIdentity.electronKey(of: folder.path)
        try leave(key, sync: nil)
        _ = scan()
        XCTAssertEqual(try entry(key)?.waiting, .idInBook)
        XCTAssertEqual(try names(), [])
        try await visit(folder)
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), approvals)
        XCTAssertEqual(text(try stateFolder(), "history/ledger.jsonl"), line)
        XCTAssertEqual(try entry(key)?.isDone, true)
        XCTAssertEqual(scan(), [])
    }

    /// The book has another id than the Electron app's record of its folder: which book it is, is for the claim.
    func testABookThatIsThereSaysWhetherItStillHasTheID() async throws {
        let folder = try makeBook(), key = try FolderIdentity.electronKey(of: folder.path)
        try leave(key, sync: Self.remote, synced(BookFiles.newName()))
        _ = scan()
        XCTAssertEqual(try entry(key)?.waiting, .idInBook)
        XCTAssertEqual(try names(), [])
    }

    // MARK: - Two folders with one id

    func testOfTwoFoldersWithOneIDTheOneThatSyncsIsImported() async throws {
        let id = BookFiles.newName(), book = away(), copy = away()
        try leave(book, sync: Self.remote, synced(id))
        try leave(copy, sync: Self.remote, "\"enabled\":false", synced(id))
        _ = scan()
        XCTAssertEqual(try home(id)?.formerKey, book)
        XCTAssertEqual(try entry(copy)?.waiting, .idInUse)
        XCTAssertEqual(try names(), [id])
        // Where both say the same, the one that is opened first is the book: nothing is decided without them.
        let other = BookFiles.newName(), first = away(), second = away()
        for key in [first, second] { try leave(key, sync: Self.remote, synced(other)) }
        _ = scan()
        for key in [first, second] { XCTAssertEqual(try entry(key)?.waiting, .idInUse) }
        XCTAssertEqual(try names(), [id])
    }

    // MARK: - Beside a record of this app

    /// State that this app has of the book already is never replaced, whatever the Electron app has: an import that an earlier build began, by its marker or without one.
    func testElectronDataBesideStateOfThisApp() async throws {
        // Taken over by a build from before the record: its marker counts, and nothing is read again.
        let folder = try makeBook("Marked.imageflow"), key = try FolderIdentity.electronKey(of: folder.path), marked = Self.id
        try leave(key, sync: Self.remote, synced(marked))
        try await visit(folder)
        try FileManager.default.removeItem(at: record.folder)
        try BookClaim.put(Data(), locations.books.path, "taken-over/" + key)
        try write("{}", try stateFolder(marked), "approvals.json")
        _ = scan()
        XCTAssertEqual(try entry(key)?.isDone, true)
        XCTAssertEqual(text(try stateFolder(marked), "approvals.json"), "{}")

        // The id has state here, of another folder: a book of this app, or one whose claim was cut off.
        let taken = BookFiles.newName(), elsewhere = away()
        try FileManager.default.createDirectory(at: try stateFolder(taken), withIntermediateDirectories: true)
        try write("mine", try stateFolder(taken), "approvals.json")
        try leave(elsewhere, sync: Self.remote, synced(taken))
        _ = scan()
        XCTAssertEqual(try entry(elsewhere)?.waiting, .idInUse)
        XCTAssertEqual(text(try stateFolder(taken), "approvals.json"), "mine")

        // The folder has state here under another id.
        let own = try makeBook("Own.imageflow"), ownKey = try FolderIdentity.electronKey(of: own.path), ownID = Self.id
        try await visit(own)
        try FileManager.default.removeItem(at: record.folder.appendingPathComponent(ImportRecord.book(ownKey) + ".json"))
        var home = try XCTUnwrap(try self.home(ownID))
        home.formerKey = nil
        try home.write(try stateFolder(ownID).path)
        try leave(ownKey, sync: Self.remote, synced(BookFiles.newName()))
        _ = scan()
        XCTAssertEqual(try entry(ownKey)?.taken, false)
        XCTAssertEqual(try names().filter { $0 != taken }.sorted(), [marked, ownID].sorted())
    }

    /// A Mac restored from a backup: the Electron app's data, and beside it a record of this app from an earlier day. What the record calls done stays done, though the
    /// state it was done into is not there; what the Electron app left unfinished since is found again.
    func testAMacRestoredFromABackup() async throws {
        let folder = try makeBook(), key = try FolderIdentity.electronKey(of: folder.path)
        let old = try leave(key, sync: Self.remote, synced(Self.id))
        try await visit(folder)
        XCTAssertEqual(try entry(key)?.isDone, true)
        // The state is lost, the record is not: the Electron app's approvals do not come back.
        try FileManager.default.removeItem(at: try stateFolder())
        XCTAssertEqual(scan(), [])
        XCTAssertEqual(try names(), [])
        let session = try await open(folder)
        let allowed = await session.approvals
        XCTAssertNil(allowed)
        await session.close()

        // The Electron app was used again and left a pull unfinished: the record says so at the next start, and the book is refused until that is finished.
        try write("{\"version\":1,\(Self.remote),\(synced(Self.id)),\"pull\":{}}\n", old, "sync/sync.json")
        XCTAssertEqual(scan().count, 1)
        XCTAssertEqual(try entry(key)?.waiting, .stagedPull)
        XCTAssertEqual(try entry(key)?.taken, true, "what was taken stays taken")
        await assertThrows(.unfinishedSync) { try await self.open(folder) }

        // And a backup with the Electron app's data alone: everything is as at a first start.
        try FileManager.default.removeItem(at: locations.books)
        try write("{\"version\":1,\(Self.remote),\(synced(Self.id))}\n", old, "sync/sync.json")
        _ = scan()
        XCTAssertEqual(try entry(key)?.waiting, .bookNotSeen)
        let visit = try await visit(folder)
        XCTAssertEqual(visit.id, Self.id)
        XCTAssertEqual(text(try stateFolder(), "approvals.json"), approvals)
    }
}
