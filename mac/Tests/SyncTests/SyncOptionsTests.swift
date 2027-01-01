import XCTest
@testable import ImageFlowBook
import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// Sync automatically and Keep originals on this Mac, and what is done with books that are not open.
final class SyncOptionsTests: ScheduleTestCase {
    func testWithoutSyncingAutomaticallyOnlyTheUserSyncs() async throws {
        let (one, other) = try await pair(), app = app(one)
        await app.scheduler.syncsAutomatically(false)
        try await app.open()
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        clock.wait(1)
        _ = one.store.requests()
        try await app.mac.caption("segla", "Mine")
        try await app.save()
        await pass(600, app)
        XCTAssertEqual(one.store.requests().filter { !$0.contains("remote.json") }, [], "nothing is asked of the storage")
        await eventually("it says so") { await app.status.hasEdits }

        await app.scheduler.syncNow(app.id)
        await eventually("synced") { await app.isInSync }
        await app.rest()
        XCTAssertEqual(try one.title(), "Theirs")
        await eventually("nothing is left to send") { await !app.status.hasEdits }
        // What it took in was saved, and is no edit.
        try await one.session.save()
        let hasEdits = await app.status.hasEdits
        XCTAssertFalse(hasEdits)
        // Neither does closing, nor a launch.
        let versions = try await commits().count
        try await app.title("Mine, too")
        await app.close()
        await app.scheduler.syncClosed([one.folder])
        var now = try await commits().count
        XCTAssertEqual(now, versions)
        let waiting = await app.scheduler.waitingFolders
        XCTAssertEqual(waiting.count, 1)
        // Turned on again, it makes up for that.
        await app.scheduler.syncsAutomatically(true)
        await eventually("sent") { (try? await self.commits().count) == versions + 1 }
        now = try await commits().count
        XCTAssertEqual(now, versions + 1)
    }

    /// The other Mac adds a photo; its original comes here without being asked for, or only its preview.
    func testOriginalsAreKeptHereUnlessTurnedOff() async throws {
        for keeps in [true, false] {
            try await begin()
            let (one, other) = try await pair(), app = app(one)
            await app.scheduler.keepsOriginals(keeps)
            try await app.open()
            await app.rest()
            _ = try await add("segla", "an original", to: other)
            try await other.title("With a photo")
            try await inSync(other.engine.sync())
            await app.scheduler.syncNow(app.id)
            await eventually("the version") { (try? one.title()) == "With a photo" }
            await app.rest()
            let photos = try Value(parsing: Data(contentsOf: one.folder.appendingPathComponent("photos.json"))).record
            let path = try XCTUnwrap(PushedFacts.place(of: photos?["segla"]?.record))
            func isHere() -> Bool { FileManager.default.fileExists(atPath: one.folder.appendingPathComponent(path).path) }
            if keeps { await eventually("the original") { isHere() } } else {
                await pass(60, app)
                XCTAssertFalse(isHere())
                _ = try await app.scheduler.fetchOriginals(app.id)
                XCTAssertTrue(isHere(), "asked for")
            }
        }
    }

    // MARK: A book that is not trusted any more

    /// Signed out, or with the connection still being made: its sync ends all the same, and does not begin again once there is a storage.
    func testASyncEndsHereWithoutAStorage() async throws {
        let (one, _) = try await pair(), app = try await running(one), count = try await commits().count
        await app.scheduler.use(.none(reason: "Nobody is signed in."))
        await eventually("no storage") { if case .unavailable = await app.state { return true }; return false }
        try await app.scheduler.endHere(app.id)
        let record = try await one.session.syncRecord()
        XCTAssertEqual(record.isEnabled, false)
        XCTAssertNotNil(record.lastSynced, "what it was stays known")
        await app.scheduler.use(.ready(SyncRemote(one.store), account: "one"))
        await eventually("off") { if case .off(.stopped) = await app.state { return true }; return false }
        try await app.title("Not sent")
        app.signals.send(.woke)
        await pass(600, app)
        let now = try await commits().count
        XCTAssertEqual(now, count)
    }
    func testASyncThatRunsEndsHere() async throws {
        let (one, _) = try await pair(), app = try await running(one), gate = hold(one, "get remote")
        app.signals.send(.woke)
        await eventually("a sync is under way") { gate.count == 1 }
        try await app.scheduler.endHere(app.id)
        guard case .off(.stopped) = await app.state else { return XCTFail("it syncs still") }
        one.store.step = { _, _ in }
        _ = one.store.requests()
        await pass(600, app)
        XCTAssertEqual(one.store.requests(), [])
        try await inSync(app.scheduler.turnOn(app.id, on: app.scheduler.asked))
    }
    func testABookThatNeverSyncedStaysOne() async throws {
        let one = try await first(), app = app(one)
        try await app.open()
        try await app.scheduler.endHere(app.id)
        guard case .off(.neverStarted) = await app.state else { return XCTFail("another state") }
        let record = try await one.session.syncRecord()
        XCTAssertNil(record.isEnabled)
    }

    // MARK: Books without a window

    func testAClosedBookIsStoppedAndDeleted() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        await app.close()
        let warning = try await app.scheduler.deletionWarning(closed: one.folder, on: app.scheduler.asked)
        XCTAssertEqual(warning.originalsNotHere, [])
        try await app.scheduler.turnOff(closed: one.folder, on: app.scheduler.asked)
        var known = try await BookSession.known(Self.bookID, locations: one.locations)
        XCTAssertEqual(known?.record.isEnabled, false)
        XCTAssertEqual(known?.folder.resolvingSymlinksInPath().path, one.folder.resolvingSymlinksInPath().path)
        let overview = await app.scheduler.current
        XCTAssertTrue(overview.closed.isEmpty)
        // One that this Mac has open is not touched from here.
        try await app.open()
        do {
            try await app.scheduler.turnOff(closed: one.folder, on: app.scheduler.asked)
            XCTFail("an open book")
        } catch { XCTAssertEqual(error as? BookError, .alreadyOpen) }
        try await inSync(app.scheduler.turnOn(app.id, on: app.scheduler.asked))
        await app.close()
        try await app.scheduler.deleteFromRemote(closed: one.folder, after: app.scheduler.deletionWarning(closed: one.folder, on: app.scheduler.asked), on: app.scheduler.asked)
        let commits = try await commits(), marker = try await SyncRemote(store).deletionMarker(Self.bookID)
        XCTAssertTrue(commits.isEmpty)
        XCTAssertNotNil(marker)
        XCTAssertTrue(FileManager.default.fileExists(atPath: one.folder.path))
        known = try await BookSession.known(Self.bookID, locations: one.locations)
        XCTAssertEqual(known?.record.isEnabled, false)
        guard case .deleted = try await other.engine.sync().result else { return XCTFail("not deleted for the other") }
        let none = try await BookSession.known(UUID().uuidString.lowercased(), locations: one.locations)
        XCTAssertNil(none)
    }

    /// The state of a book says that it syncs and which folder it is, so a move that nobody saw does not lose it.
    func testTheBooksThatSyncAreFoundWhereverTheyAre() async throws {
        let (one, _) = try await pair(), app = try await running(one), files = FileManager.default
        func syncing() async -> [BookSession.Syncing] { await BookSession.syncing(locations: one.locations) }
        func path(_ folder: URL?) -> String? { folder?.resolvingSymlinksInPath().path }
        await app.close()
        var found = await syncing()
        XCTAssertEqual(found.map(\.bookID), [Self.bookID])
        XCTAssertEqual(path(found.first?.folder), path(one.folder))

        let moved = one.folder.deletingLastPathComponent().appendingPathComponent("Moved meanwhile", isDirectory: true)
        try files.moveItem(at: one.folder, to: moved)
        found = await syncing()
        XCTAssertEqual(found.map(\.isFound), [true])
        XCTAssertEqual(path(found.first?.folder), path(moved))

        // Gone: it is still said, until the user does not want to hear of it any more. That it syncs stays known.
        let trash = one.folder.deletingLastPathComponent().appendingPathComponent(".Trash", isDirectory: true)
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        try files.moveItem(at: moved, to: trash.appendingPathComponent("Book"))
        found = await syncing()
        XCTAssertEqual(found.map(\.isFound), [false])
        try await BookSession.unlist(Self.bookID, locations: one.locations)
        found = await syncing()
        XCTAssertEqual(found, [])

        try files.moveItem(at: trash.appendingPathComponent("Book"), to: one.folder)
        let record = try await BookSession.known(Self.bookID, locations: one.locations)?.record
        XCTAssertEqual([record?.isUnlisted, record?.syncsHere], [true, true])
        XCTAssertNotNil(record?.lastSynced)
        try await app.scheduler.turnOff(closed: one.folder, on: app.scheduler.asked)
        found = await syncing()
        XCTAssertEqual(found, [])
    }

    /// The other Mac syncs while the user reads the question: they are asked again, about that, too. The same for a book that is open, closed, and not on this Mac.
    func testWhatCameAfterTheWarningIsNotDeleted() async throws {
        let (one, other) = try await pair(), app = try await running(one), scheduler = app.scheduler, storage = await scheduler.asked
        try await scheduler.turnOff(app.id, on: storage)
        func newer(_ title: String) async throws {
            clock.wait(1)
            try await other.title(title)
            try await inSync(other.engine.sync())
        }
        func isOutdated(line: UInt = #line, _ delete: () async throws -> Void) async throws {
            do { try await delete(); XCTFail("deleted", line: line) } catch { XCTAssertEqual(error as? SyncEngineError, .warningOutdated, "\(error)", line: line) }
            let marker = try await SyncRemote(store).deletionMarker(Self.bookID)
            XCTAssertNil(marker, line: line)
        }
        let open = try await scheduler.deletionWarning(app.id, on: storage)
        try await newer("Second")
        try await isOutdated { try await scheduler.deleteFromRemote(app.id, after: open, on: storage) }
        await app.close()
        let closed = try await scheduler.deletionWarning(closed: one.folder, on: storage), away = try await scheduler.deletionWarning(of: Self.bookID, on: storage)
        try await newer("Third")
        try await isOutdated { try await scheduler.deleteFromRemote(closed: one.folder, after: closed, on: storage) }
        try await isOutdated { try await scheduler.deleteFromRemote(Self.bookID, after: away, on: storage) }
        let now = try await scheduler.deletionWarning(closed: one.folder, on: storage)
        XCTAssertEqual(now.versionsNotHere.map(\.title), ["Third"])
        // What cannot be read is no reason to say that all is here.
        one.store.step = { _, _ in throw SyncStoreError(.offline) }
        await assertThrows(.offline) { try await scheduler.deletionWarning(closed: one.folder, on: storage) }
        await assertThrows(.offline) { try await scheduler.deletionWarning(of: Self.bookID, on: storage) }
        one.store.step = { _, _ in }
        try await scheduler.deleteFromRemote(closed: one.folder, after: now, on: storage)
        let marker = try await SyncRemote(store).deletionMarker(Self.bookID)
        XCTAssertNotNil(marker)
    }
    /// The user chooses another storage while they are asked. It has the same book, which nobody spoke of.
    func testNothingIsDoneWithAnotherStorageThanTheUserWasAskedAbout() async throws {
        let (one, _) = try await pair(), app = try await running(one), scheduler = app.scheduler, first = await scheduler.asked
        // The same book there, from a third Mac.
        let second = MemoryStore(), folder = try scratch().appendingPathComponent("Copy")
        try await one.session.save()
        try FileManager.default.copyItem(at: one.folder, to: folder)
        let there = Mac("There", folder, try scratch(), second, clock, one.rules)
        try await there.open()
        try await inSync(there.engine.start())
        let plan = try await scheduler.planCleanUp(on: first), open = try await scheduler.deletionWarning(app.id, on: first), away = try await scheduler.deletionWarning(of: Self.bookID, on: first)

        await scheduler.use(.ready(SyncRemote(second), account: "one"))
        await eventually("the other storage") { if case .off = await app.state { return true }; return false }
        func isRefused(line: UInt = #line, _ action: () async throws -> Void) async {
            do { try await action(); XCTFail("done", line: line) } catch { XCTAssertEqual(error as? SyncScheduleError, .changedMeanwhile, "\(error)", line: line) }
        }
        await isRefused { _ = try await scheduler.cleanUp(plan, on: first) }
        await isRefused { try await scheduler.deleteFromRemote(app.id, after: open, on: first) }
        await isRefused { try await scheduler.deleteFromRemote(Self.bookID, after: away, on: first) }
        await isRefused { try await scheduler.turnOff(app.id, on: first) }
        await isRefused { try await scheduler.turnOn(app.id, on: first) }
        await isRefused { try await scheduler.startAnew(app.id, asAnotherBook: false, on: first) }
        await app.close()
        await isRefused { try await scheduler.deleteFromRemote(closed: one.folder, after: open, on: first) }
        await isRefused { try await scheduler.turnOff(closed: one.folder, on: first) }
        let marker = try await SyncRemote(second).deletionMarker(Self.bookID), known = try await BookSession.known(Self.bookID, locations: one.locations)
        XCTAssertNil(marker)
        XCTAssertNotNil(known?.record.lastSynced)
        XCTAssertNotEqual(known?.record.isEnabled, false)

        // Asked about that one, the book here says that it is none of its own, and still syncs where it did.
        let now = await scheduler.asked, warning = try await scheduler.deletionWarning(closed: one.folder, on: now)
        XCTAssertFalse(warning.isSyncedHere)
        try await scheduler.deleteFromRemote(closed: one.folder, after: warning, on: now)
        let gone = try await SyncRemote(second).deletionMarker(Self.bookID), kept = try await SyncRemote(store).deletionMarker(Self.bookID)
        XCTAssertNotNil(gone)
        XCTAssertNil(kept)
        let after = try await BookSession.known(Self.bookID, locations: one.locations)
        XCTAssertNotEqual(after?.record.isEnabled, false)
        await there.session.abandon()
    }

    // MARK: Clean Up

    /// Over a store whose times a test can set: an original that nothing names any more would go, but not while a book here has something to send.
    func testCleaningUpLeavesABookThatIsNotSent() async throws {
        let folder = try scratch()
        store = FolderStore(root: folder)
        let (one, _) = try await pair(), app = try await running(one), stray = try BlobKey.original(Self.bookID, digest: SyncDigest.of(Data("stray".utf8)), ext: ".jpg")
        try await SyncRemote(store).put(stray, .bytes(Data("stray".utf8)))
        func age() throws {
            let old = Date().addingTimeInterval(-30 * 24 * 60 * 60)
            for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.appendingPathComponent(path).path) }
        }
        try age()
        var plan = try await app.scheduler.planCleanUp(on: app.scheduler.asked)
        XCTAssertEqual(plan.books.map(\.bookID), [Self.bookID])
        XCTAssertEqual(plan.objects, 1)
        // An edit that is not sent.
        try await app.title("Not sent")
        plan = try await app.scheduler.planCleanUp(on: app.scheduler.asked)
        XCTAssertEqual(plan.objects, 0)
        XCTAssertEqual(plan.skipped, [Self.bookID: .inUse])
        XCTAssertNil(StorageWords.question(plan, "Shared"))
        XCTAssertEqual(StorageWords.plan(plan), "There is nothing to clean up. 1 book is left as it is: changes of it were just sent, or are still to be.")
        // Nor one that closes before it is sent.
        one.store.step = { _, asked in if asked.hasPrefix("put") { throw SyncStoreError(.unavailable) } }
        await app.close()
        await eventually("it failed") { if case .failed? = await app.closed?.state { return true }; return false }
        one.store.step = { _, _ in }
        plan = try await app.scheduler.planCleanUp(on: app.scheduler.asked)
        XCTAssertEqual(plan.objects, 0)
        XCTAssertEqual(plan.skipped, [Self.bookID: .inUse])

        await app.scheduler.syncClosed([one.folder])
        await eventually("sent") { if case .inSync? = await app.closed?.state { return await app.closed?.isSyncing == false }; return false }
        try age()
        plan = try await app.scheduler.planCleanUp(on: app.scheduler.asked)
        XCTAssertEqual(plan.objects, 1)
        XCTAssertEqual(StorageWords.question(plan, "Shared")?.message, "Clean up “Shared”?")
        let freed = try await app.scheduler.cleanUp(plan, on: app.scheduler.asked)
        XCTAssertEqual(freed.bytes, 5)
        XCTAssertEqual(StorageWords.freed(freed.bytes), "Freed 5 bytes.")
    }

    // MARK: The list

    func testWhatIsListed() async throws {
        let (one, other) = try await pair(), app = try await running(one), folder = one.folder
        var listings = try await app.scheduler.remoteBooks()
        let only = BookList.rows([], listings, downloads: [:], place: "Shared") { _ in "today" }
        XCTAssertEqual(only.map(\.place), ["Only in “Shared”"])
        XCTAssertEqual(only.map(\.status), ["Updated today"])
        XCTAssertEqual(only[0].actions, [.download, .delete])
        XCTAssertNil(only[0].isOn)
        let loading = BookList.rows([], listings, downloads: [Self.bookID: SyncProgress(done: 2, total: 5)], place: "Shared")
        XCTAssertEqual(loading.map(\.status), ["Downloading 2 of 5"])
        XCTAssertEqual(loading[0].actions, [.cancelDownload])
        XCTAssertEqual(BookList.summary(loading), "1 book in sync storage · 1 transferring")

        func here(_ status: BookSyncStatus?, isThere: Bool = true) -> SyncedBookRow {
            BookList.rows([LocalSyncedBook(folder: folder, bookID: Self.bookID, title: "Coast", status: status, syncs: true, isThere: isThere)], listings, downloads: [:], place: "Shared")[0]
        }
        let status = await app.status
        XCTAssertEqual(here(status).status, "Up to date")
        XCTAssertEqual(here(status).actions, [.stop, .open, .showInFinder, .delete])
        XCTAssertEqual(here(status).isOn, true)
        XCTAssertEqual(here(nil).status, "Not synced yet")
        XCTAssertEqual(here(nil, isThere: false).place, "Not found on this Mac")
        XCTAssertEqual(here(nil, isThere: false).actions, [.forget])
        XCTAssertEqual(here(BookSyncStatus(.off(.stopped))).actions.first, .start)

        try await other.engine.deleteFromRemote()
        await pass(60, app)
        listings = try await app.scheduler.remoteBooks()
        let gone = await app.status, deleted = here(gone)
        XCTAssertEqual(deleted.status, "Removed on another Mac")
        XCTAssertTrue(deleted.needsUser)
        XCTAssertEqual(deleted.actions, [.syncAgain, .keepHere, .open, .showInFinder])
        XCTAssertEqual(BookList.rows([], listings, downloads: [:], place: "Shared"), [], "nobody misses it")
    }

    // MARK: Words
}
