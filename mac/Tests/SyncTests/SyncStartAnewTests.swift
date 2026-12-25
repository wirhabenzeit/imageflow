import XCTest
@testable import ImageFlowBook
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// A new history for a book whose old one was deleted, or is with another remote.
final class SyncStartAnewTests: ScheduleTestCase {
    private var state: URL { work.appendingPathComponent("Studio/state") }

    func testABookThatWasDeletedSyncsAgainAsAnotherBook() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        try await app.title("Written here")
        try await other.engine.deleteFromRemote()
        await pass(8, app)
        guard case .deleted = await app.state else { return await XCTFail("\(app.state)") }
        try await inSync(app.scheduler.startAnew(app.id, asAnotherBook: true, on: app.scheduler.asked))
        await app.rest()
        let id = try await XCTUnwrapped(one.session.bookID), record = try await one.record
        XCTAssertNotEqual(id, Self.bookID)
        XCTAssertEqual(record.lastSynced?.bookId, id)
        XCTAssertEqual(try one.json("project.json")["bookId"] as? String, id, "the folder has it, too")
        let new = try await commits(id), old = try await commits(), marker = try await SyncRemote(store).deletionMarker(Self.bookID)
        XCTAssertEqual(new.map(\.parents), [[]])
        XCTAssertEqual(new.first?.title.text, "Written here")
        XCTAssertEqual(old.count, 0)
        XCTAssertNotNil(marker, "the old one stays deleted")
        // It goes on as any other, also after another launch.
        try await app.title("Once more")
        await pass(8, app)
        await app.close()
        try await app.open()
        await app.rest()
        let isInSync = await app.isInSync, versions = try await commits(id).count, now = await one.session.bookID, question = await one.session.question
        XCTAssertTrue(isInSync)
        XCTAssertEqual(versions, 2)
        XCTAssertEqual(now, id)
        XCTAssertNil(question)
        try await assertThrowsDeleted(other)
    }
    private func assertThrowsDeleted(_ mac: Mac) async throws {
        guard case .off(.stopped) = try await mac.engine.sync().result else { return XCTFail("it syncs") }
        XCTAssertEqual(try mac.json("project.json")["bookId"] as? String, Self.bookID)
    }

    /// A crash after the record was written leaves a book that finds the deletion again.
    func testACrashBeforeTheNewIDAsksAgain() async throws {
        let (one, other) = try await pair()
        try await other.engine.deleteFromRemote()
        let remoteID = try await one.remote.identity()
        try await one.session.change(syncRecord: .startAnew(remoteID: remoteID))
        try await one.open()
        guard case .deleted = try await one.engine.sync().result else { return XCTFail("not found again") }
        try await inSync(one.engine.startAnew(asAnotherBook: true))
        let id = await one.session.bookID
        XCTAssertNotEqual(id, Self.bookID)
    }

    /// With other storage the book keeps its id: another Mac that has it there, too, is no other book.
    func testABookOfOtherStorageStartsHere() async throws {
        let (one, _) = try await pair(), before = try await commits(), old = store, new = MemoryStore()
        let mac = Mac("Studio", one.folder, one.locations.books, new, clock, one.rules)
        await one.session.abandon()
        let app = app(mac)
        try await app.open()
        await app.rest()
        guard case .off(.otherRemote) = await app.state else { return await XCTFail("\(app.state)") }
        try await app.title("With the new one")
        await pass(60, app)
        guard case .off(.otherRemote) = await app.state else { return XCTFail("it began by itself") }
        try await inSync(app.scheduler.startAnew(app.id, asAnotherBook: false, on: app.scheduler.asked))
        await app.rest()
        let id = await mac.session.bookID, there = try await SyncRemote(new).commits(Self.bookID), still = try await SyncRemote(old).commits(Self.bookID)
        XCTAssertEqual(id, Self.bookID)
        XCTAssertEqual(there.map(\.parents), [[]])
        XCTAssertEqual(still.map(\.commitID).sorted(), before.map(\.commitID).sorted())
        await mac.session.abandon()
    }

    /// The originals that only the storage before has can be had from there first. Where it cannot be reached, the question says what is lost.
    func testOriginalsComeFromTheStorageBefore() async throws {
        let before = try scratch()
        store = FolderStore(root: before)
        let (one, other) = try await pair()
        _ = try await other.export("segla", "an original")
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        let missing = await SyncEngine.missingOriginals(of: one.session)
        XCTAssertTrue(missing.contains("segla"))
        let mac = Mac("Studio", one.folder, one.locations.books, MemoryStore(), clock, one.rules)
        await one.session.abandon()
        let app = app(mac), settings = NativeSettings(userData: try scratch()), elsewhere = try scratch()
        try await app.open()
        await app.rest()
        for next in [.folder(before), .folder(elsewhere), .iCloud] as [SyncSetting] { try settings.set(sync: next) }
        XCTAssertEqual(settings.formerSync.map(\.name), [elsewhere.lastPathComponent, before.lastPathComponent])
        let remoteID = try await mac.record.remoteID, found = await SyncConnection.remote(try XCTUnwrap(remoteID), among: settings.formerSync), none = await SyncConnection.remote("another", among: settings.formerSync)
        XCTAssertNil(none)
        XCTAssertEqual(try files(in: elsewhere), [], "nothing is written where it was looked for")
        let fetched = try await app.scheduler.fetchMissingOriginals(app.id, from: XCTUnwrap(found))
        XCTAssertEqual(fetched.placed, ["segla"])
        let left = await SyncEngine.missingOriginals(of: mac.session)
        XCTAssertFalse(left.contains("segla"))
        guard case .off(.otherRemote) = await app.state else { return await XCTFail("\(app.state)") }
        await mac.session.abandon()

        let can = SyncQuestion.elsewhere("Coast", "Shared", otherAccount: false, missing: .some(2, canFetch: true))
        XCTAssertEqual(can.buttons, ["Start Syncing Here", "Download Originals First", "Don’t Sync", "Cancel"])
        XCTAssertTrue(can.detail.hasSuffix("2 originals of this book are not on this Mac. They will not be part of the book in “Shared”, unless you download them first."))
        let cannot = SyncQuestion.elsewhere("Coast", "Shared", otherAccount: true, missing: .some(1, canFetch: false))
        XCTAssertEqual(cannot.buttons, ["Start Syncing Here", "Don’t Sync", "Cancel"])
        XCTAssertTrue(cannot.detail.contains("1 original of this book is not on this Mac. It will not be part of the book in “Shared”, and cannot be downloaded"))
        XCTAssertFalse(SyncQuestion.elsewhere("Coast", "Shared", otherAccount: false).detail.contains("original"))
    }

    /// The question was about a book that was deleted: one that only syncs elsewhere now keeps its ID, and its history.
    func testABookThatStandsOtherwiseThanAskedStaysAsItIs() async throws {
        let (one, other) = try await pair(), app = try await running(one), storage = await app.scheduler.asked
        for asAnotherBook in [true, false] {
            do { _ = try await app.scheduler.startAnew(app.id, asAnotherBook: asAnotherBook, on: storage); XCTFail("begun") } catch { XCTAssertEqual(error as? SyncScheduleError, .changedMeanwhile) }
        }
        try await other.engine.deleteFromRemote()
        await pass(60, app)
        await app.scheduler.use(.ready(SyncRemote(MemoryStore()), account: "one"))
        await eventually("elsewhere") { if case .off(.otherRemote) = await app.state { return true }; return false }
        let now = await app.scheduler.asked
        do { _ = try await app.scheduler.startAnew(app.id, asAnotherBook: true, on: now); XCTFail("begun") } catch { XCTAssertEqual(error as? SyncScheduleError, .changedMeanwhile) }
        let id = await one.session.bookID, record = try await one.record
        XCTAssertEqual(id, Self.bookID)
        XCTAssertNotNil(record.lastSynced)
    }

    func testANewHistoryDoesNotBeginWithHalfABook() async throws {
        let (one, _) = try await pair(), record = try await one.record
        try await one.set(record: ["version": 1, "remoteId": "elsewhere", "enabled": true, "abandoned": ["at": "2026-12-01T10:00:00.000Z", "error": "Files were missing.", "commitId": "a", "stateDigest": "b"]])
        do {
            _ = try await one.engine.startAnew(asAnotherBook: false)
            XCTFail("begun")
        } catch { XCTAssertEqual(error as? SyncEngineError, .halfUpdated) }
        XCTAssertNotNil(record.lastSynced)
    }

    func testWithoutTheStorageNothingIsForgotten() async throws {
        let (one, other) = try await pair(), app = try await running(one)
        try await other.engine.deleteFromRemote()
        await pass(60, app)
        guard case .deleted = await app.state else { return await XCTFail("\(app.state)") }
        one.store.step = { _, _ in throw SyncStoreError(.unavailable) }
        do {
            _ = try await app.scheduler.startAnew(app.id, asAnotherBook: true, on: app.scheduler.asked)
            XCTFail("begun")
        } catch { XCTAssertEqual((error as? SyncStoreError)?.kind, .unavailable) }
        guard case .deleted = await app.state else { return await XCTFail("\(app.state)") }
        let id = await one.session.bookID, record = try await one.record
        XCTAssertEqual(id, Self.bookID)
        XCTAssertNotNil(record.lastSynced)
        one.store.step = { _, _ in }
        // Kept here only: it says nothing more.
        try await app.scheduler.turnOff(app.id, on: app.scheduler.asked)
        let status = await app.status
        guard case .off(.stopped) = status.state else { return XCTFail("\(status.state)") }
        XCTAssertNil(SyncWords(status, syncs: false, place: "Shared"))
    }
}
