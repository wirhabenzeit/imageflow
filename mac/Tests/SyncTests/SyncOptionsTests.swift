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

    func testWithoutSyncingAutomaticallyAFailureIsNotTriedAgain() async throws {
        let (one, _) = try await pair(), app = try await running(one)
        await app.scheduler.syncsAutomatically(false)
        one.store.step = { _, _ in throw SyncStoreError(.unavailable) }
        await app.scheduler.syncNow(app.id)
        await eventually("failed") { if case .failed = await app.state { return true }; return false }
        await app.rest()
        let status = await app.status, runs = await app.runs()
        XCTAssertNil(status.retriesAt)
        await pass(3600, app)
        let now = await app.runs()
        XCTAssertEqual(now, runs)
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
            let photos = try JSONParser.parse(Data(contentsOf: one.folder.appendingPathComponent("photos.json"))).object
            let path = try XCTUnwrap(PushedFacts.place(of: photos?.object("segla")))
            func isHere() -> Bool { FileManager.default.fileExists(atPath: one.folder.appendingPathComponent(path).path) }
            if keeps { await eventually("the original") { isHere() } } else {
                await pass(60, app)
                XCTAssertFalse(isHere())
                try await app.scheduler.fetchOriginals(app.id)
                XCTAssertTrue(isHere(), "asked for")
            }
        }
    }

    // MARK: Books without a window

    func testAClosedBookIsStoppedAndDeleted() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        await app.close()
        let warning = try await app.scheduler.deletionWarning(closed: one.folder)
        XCTAssertEqual(warning.originalsNotHere, [])
        try await app.scheduler.turnOff(closed: one.folder)
        var known = try await BookSession.known(Self.bookID, locations: one.locations)
        XCTAssertEqual(known?.record.isEnabled, false)
        XCTAssertEqual(known?.folder.resolvingSymlinksInPath().path, one.folder.resolvingSymlinksInPath().path)
        let overview = await app.scheduler.current
        XCTAssertTrue(overview.closed.isEmpty)
        // One that this Mac has open is not touched from here.
        try await app.open()
        do {
            try await app.scheduler.turnOff(closed: one.folder)
            XCTFail("an open book")
        } catch { XCTAssertEqual(error as? BookError, .alreadyOpen) }
        try await inSync(app.scheduler.turnOn(app.id))
        await app.close()
        try await app.scheduler.deleteFromRemote(closed: one.folder)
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
        var plan = try await app.scheduler.planCleanUp()
        XCTAssertEqual(plan.books.map(\.bookID), [Self.bookID])
        XCTAssertEqual(plan.objects, 1)
        // An edit that is not sent.
        try await app.title("Not sent")
        plan = try await app.scheduler.planCleanUp()
        XCTAssertEqual(plan.objects, 0)
        XCTAssertEqual(plan.skipped, [Self.bookID: .inUse])
        XCTAssertNil(StorageWords.question(plan, "Shared"))
        XCTAssertEqual(StorageWords.plan(plan), "There is nothing to clean up. 1 book is left as it is: changes of it were just sent, or are still to be.")
        // Nor one that closes before it is sent.
        one.store.step = { _, asked in if asked.hasPrefix("put") { throw SyncStoreError(.unavailable) } }
        await app.close()
        await eventually("it failed") { if case .failed? = await app.closed?.state { return true }; return false }
        one.store.step = { _, _ in }
        plan = try await app.scheduler.planCleanUp()
        XCTAssertEqual(plan.objects, 0)
        XCTAssertEqual(plan.skipped, [Self.bookID: .inUse])

        await app.scheduler.syncClosed([one.folder])
        await eventually("sent") { if case .inSync? = await app.closed?.state { return await app.closed?.isSyncing == false }; return false }
        try age()
        plan = try await app.scheduler.planCleanUp()
        XCTAssertEqual(plan.objects, 1)
        XCTAssertEqual(StorageWords.question(plan, "Shared")?.message, "Clean up “Shared”?")
        let freed = try await app.scheduler.cleanUp(plan)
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

    func testWhatIsAskedBeforeABookIsDeleted() {
        func detail(_ here: SyncQuestion.Here) -> SyncQuestion { .delete("Coast", "Shared", here) }
        XCTAssertTrue(detail(.nothing).detail.hasSuffix("unless another Mac still has a copy, the book is deleted for good."))
        XCTAssertEqual(detail(.nothing).buttons, ["Delete from Sync", "Cancel"])
        XCTAssertTrue(detail(.book(originalsNotHere: 0, versionsNotHere: 0)).detail.hasSuffix("This Mac has all its originals."))
        let some = detail(.book(originalsNotHere: 3, versionsNotHere: 1))
        XCTAssertTrue(some.detail.contains("3 originals of this book are not on this Mac"))
        XCTAssertTrue(some.detail.hasSuffix("A version of another Mac is not in the copy on this Mac."))
        XCTAssertEqual(some.buttons, ["Delete from Sync", "Download Originals First", "Cancel"])
        XCTAssertEqual(some.destructive, 0)
    }

    func testWhatIsOfferedForABookThatDoesNotOpen() throws {
        let place = URL(fileURLWithPath: "/Volumes/Old/Coast.imageflow")
        let moved = try XCTUnwrap(SyncQuestion.repair("Coast", BookError.unfinishedSyncElsewhere(place)))
        XCTAssertEqual(moved.1, [.finishHere, .copy])
        XCTAssertTrue(moved.0.detail.contains(place.path))
        XCTAssertEqual(try XCTUnwrap(SyncQuestion.repair("Coast", BookError.unfinishedSync)).1, [.tryAgain, .copy])
        XCTAssertEqual(try XCTUnwrap(SyncQuestion.repair("Coast", BookError.syncStuck(.closed))).1, [.tryAgain, .copy])
        for (question, choices) in [moved] {
            XCTAssertEqual(question.buttons.count, choices.count + 1)
            XCTAssertTrue(question.detail.contains("does not sync by itself"))
        }
        XCTAssertNil(SyncQuestion.repair("Coast", BookError.alreadyOpen))
        XCTAssertNil(SyncQuestion.copied(place, asides: []))
        XCTAssertNotNil(SyncQuestion.copied(place, asides: [place]))
    }

    func testTheOptionsAreOnUntilTurnedOff() throws {
        let settings = NativeSettings(userData: try scratch())
        XCTAssertTrue(settings.syncAutomatically && settings.keepOriginals)
        try settings.set(syncAutomatically: false)
        try settings.set(keepOriginals: false)
        XCTAssertFalse(settings.syncAutomatically || settings.keepOriginals)
        try settings.set(syncAutomatically: true)
        XCTAssertTrue(settings.syncAutomatically)
        XCTAssertFalse(settings.keepOriginals)
    }
    func testSizes() {
        XCTAssertEqual([999, 1500, 1_250_000, 2_000_000_000].map(StorageWords.size), ["999 bytes", "2 KB", "1.3 MB", "2 GB"])
    }
}
