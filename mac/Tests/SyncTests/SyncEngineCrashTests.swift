import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowBookRules
@testable import ImageFlowSync

/// The store does not answer, or the app ends, at each step that lasts. `Mac.open` begins again as after a crash: with what is on the disk and on the remote.
final class SyncEngineCrashTests: EngineTestCase {
    /// How a sync goes on after it was cut off: in the same app, or after a crash.
    private enum After: CaseIterable { case error, crash }
    private func goOn(_ mac: Mac, _ after: After) async throws {
        if after == .crash { try await mac.open() } else { mac.store.step = { _, _ in } }
    }
    private func pairs(_ body: (Mac, Mac, After) async throws -> Void) async throws {
        for after in After.allCases {
            try await begin()
            let (one, other) = try await pair()
            try await body(one, other, after)
        }
    }
    private var note: (Mac) async throws -> Data? { { try await $0.session.sentNote() } }

    // MARK: - Push

    /// Contents are there, and nothing refers to them.
    func testCutOffBeforeTheCommit() async throws {
        try await pairs { one, other, after in
            try await one.title("Mine")
            try await one.write("texts/arrival.md", "Mine.\n")
            let isCut = self.cut(one, .before, "/snapshots/")
            await self.assertFails(one)
            XCTAssertTrue(isCut.value)
            let written = try await self.note(one), before = try await self.commits()
            XCTAssertNotNil(written)
            XCTAssertEqual(before.count, 1)
            let known = try CommitHeader.read(stored: Data(base64Encoded: XCTUnwrap(object(XCTUnwrapped(written))["commit"] as? String)) ?? Data())

            try await self.goOn(one, after)
            let outcome = try await self.inSync(one.engine.sync())
            XCTAssertEqual(outcome.pushed, [known?.commitID], "the very same commit")
            let left = try await self.note(one), count = try await self.commits().count
            XCTAssertNil(left)
            XCTAssertEqual(count, 2)
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
            XCTAssertEqual(try other.text("texts/arrival.md"), "Mine.\n")
        }
    }

    /// Long after, another Mac has cleared away what no commit refers to. The commit that was written down would name files that nobody has.
    func testCutOffBeforeTheCommitAndCleanedUp() async throws {
        try await pairs { one, other, _ in
            try await one.write("texts/arrival.md", "Mine.\n")
            _ = self.cut(one, .before, "/snapshots/")
            await self.assertFails(one)
            try await self.store.delete(["books/\(Self.bookID)/content/" + SyncDigest.of(Data("Mine.\n".utf8))])
            // Whoever syncs then has a new list of what is there.
            try await one.open()
            try await self.inSync(one.engine.sync())
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
            XCTAssertEqual(try other.text("texts/arrival.md"), "Mine.\n")
        }
    }

    /// A file of the version did not get there.
    func testCutOffBetweenContents() async throws {
        try await pairs { one, other, after in
            try await one.write("texts/arrival.md", "Mine.\n")
            _ = self.cut(one, .before, "content/")
            await self.assertFails(one)
            let count = try await self.commits().count
            XCTAssertEqual(count, 1)
            try await self.goOn(one, after)
            try await self.inSync(one.engine.sync())
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
            XCTAssertEqual(try other.text("texts/arrival.md"), "Mine.\n")
        }
    }

    /// The commit is there, and this Mac does not know.
    func testTheAnswerToTheCommitIsLost() async throws {
        try await pairs { one, other, after in
            try await one.title("Mine")
            _ = self.cut(one, .after, "/snapshots/")
            await self.assertFails(one)
            let sent = try await self.commits()
            XCTAssertEqual(sent.count, 2)
            try await self.goOn(one, after)
            let outcome = try await self.inSync(one.engine.sync())
            XCTAssertEqual(outcome.pushed, [sent[1].commitID])
            let count = try await self.commits().count
            XCTAssertEqual(count, 2)
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
        }
    }

    /// Over a store as iCloud is, where a snapshot and its commit go in one request, and what is there comes from a change feed.
    func testOverAStoreWithBatches() async throws {
        store = MemoryStore(.likeCloudKit)
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await one.write("texts/arrival.md", "Mine.\n")
        one.store.step = { moment, request in
            guard moment == .after, request.hasPrefix("batch") else { return }
            let count = try await self.commits().count
            if count == 2 { throw SyncStoreError(.unavailable) }
        }
        await assertFails(one)
        let sent = try await commits()
        XCTAssertEqual(sent.count, 2)
        try await one.open()
        try await other.caption("segla", "Theirs")
        clock.wait(60)
        try await inSync(other.engine.sync())
        let outcome = try await inSync(one.engine.sync())
        XCTAssertEqual(outcome.pushed, [sent[1].commitID])
        try await assertSame(one, other)
        XCTAssertEqual(try one.caption("segla"), "Theirs")
        XCTAssertEqual(try other.title(), "Mine")
    }

    /// Edited again before anybody could find out; the other Mac has gone on from the version, too.
    func testTheAnswerIsLostAndBothGoOn() async throws {
        try await pairs { one, other, after in
            try await one.title("Mine")
            _ = self.cut(one, .after, "/snapshots/")
            await self.assertFails(one)
            try await self.goOn(one, after)
            try await one.title("Mine, later")
            self.clock.wait(60)
            try await self.inSync(other.engine.sync())
            try await other.caption("segla", "Theirs")
            try await self.inSync(other.engine.sync())
            self.clock.wait(60)
            try await self.inSync(one.engine.sync())
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
            XCTAssertEqual(try other.title(), "Mine, later")
            XCTAssertEqual(try other.caption("segla"), "Theirs")
            let headers = try await self.commits()
            XCTAssertEqual(headers.map(\.parents.count), [0, 1, 1, 1])
        }
    }

    /// It never got there, and in its place there is another Mac's.
    func testTheCommitIsLostAndAnotherMacSends() async throws {
        try await pairs { one, other, after in
            try await one.title("Mine")
            _ = self.cut(one, .before, "/snapshots/")
            await self.assertFails(one)
            try await other.caption("segla", "Theirs")
            try await self.inSync(other.engine.sync())
            self.clock.wait(60)
            try await self.goOn(one, after)
            try await self.inSync(one.engine.sync())
            try await self.inSync(other.engine.sync())
            try await self.assertSame(one, other)
            XCTAssertEqual(try other.title(), "Mine")
            XCTAssertEqual(try one.caption("segla"), "Theirs")
            let note = try await self.note(one)
            XCTAssertNil(note)
        }
    }

    // MARK: - Pull and merge

    /// The session has the version only in part; the same sync, or the next opening, finishes it.
    func testCutOffWhileAVersionIsPutInPlace() async throws {
        for step in [SaveStep.pullPrepared, .pullMarked, .pullPlaced("template/Style.css"), .pullSaved, .pullSettled, .pullRecorded] {
            try await begin()
            let (one, other) = try await pair()
            try await other.title("Theirs")
            try await other.session.replaceResources { try Data("theirs\n".utf8).write(to: $0.appendingPathComponent("template/Style.css")) }
            try await inSync(other.engine.sync())
            await one.session.setProbe { if $0 == step { throw Cut() } }
            _ = try? await one.engine.sync()
            try await one.open()
            try await inSync(one.engine.sync())
            try await assertSame(one, other)
            XCTAssertEqual(try one.text("template/Style.css"), "theirs\n", "\(step)")
            let count = try await commits().count
            XCTAssertEqual(count, 2, "\(step)")
        }
    }

    /// Both versions are in the book, and only this Mac has that.
    func testCutOffBetweenTheMergeAndItsPush() async throws {
        for moment in [WatchedStore.Moment.before, .after] {
            try await pairs { one, other, after in
                try await one.title("Mine")
                try await other.caption("segla", "Theirs")
                try await self.inSync(other.engine.sync())
                self.clock.wait(60)
                let sent = try await self.tips()[0]
                // The first commit that this Mac sends is the merge.
                let isCut = Locked(false)
                one.store.step = { now, request in
                    if isCut.value || (now == moment && request.hasPrefix("put") && request.contains("/snapshots/")) || (now == moment && request.hasPrefix("batch") && (try? one.caption("segla")) == "Theirs") {
                        isCut.change { $0 = true }
                        throw SyncStoreError(.unavailable)
                    }
                }
                await self.assertFails(one)
                XCTAssertTrue(isCut.value)
                XCTAssertEqual(try one.title(), "Mine")
                XCTAssertEqual(try one.caption("segla"), "Theirs")
                let record = try await one.record
                XCTAssertEqual(record.lastSynced?.commitId, sent.commitID, "the merge is an edit after the version it took in")
                try await self.goOn(one, after)
                try await self.inSync(one.engine.sync())
                try await self.inSync(other.engine.sync())
                try await self.assertSame(one, other)
                XCTAssertEqual(try other.title(), "Mine")
                let headers = try await self.commits()
                XCTAssertEqual(headers.map(\.parents.count), [0, 1, 1])
            }
        }
    }

    /// The version was joined with one of two that were sent at the same time.
    func testCutOffWhileTwoVersionsAreJoined() async throws {
        try await pairs { one, other, after in
            let third = try await self.second("Living room", of: one)
            try await one.title("From the studio")
            try await other.caption("segla", "From the laptop")
            try await self.fork(one, other)
            self.clock.wait(60)
            let before = try third.text("project.json"), isCut = self.cut(third, .before, "/snapshots/")
            await self.assertFails(third)
            XCTAssertTrue(isCut.value)
            // The merge is written down, and the book is what it was.
            XCTAssertEqual(try third.text("project.json"), before)
            try await self.goOn(third, after)
            try await self.inSync(third.engine.sync())
            for mac in [one, other] { try await self.inSync(mac.engine.sync()) }
            try await self.assertSame(one, other, third)
            XCTAssertEqual(try third.title(), "From the studio")
            XCTAssertEqual(try third.caption("segla"), "From the laptop")
        }
    }

    /// The copy was made, and the version not taken in: the next try goes on with that copy, and after a crash with one more.
    func testCutOffAfterTheConflictCopy() async throws {
        try await pairs { one, other, after in
            try await one.title("Mine")
            try await other.title("Theirs")
            try await self.inSync(other.engine.sync())
            let divergence = try await self.diverged(one.engine.sync())
            await one.session.setProbe { if $0 == .pullPrepared { throw Cut() } }
            _ = try? await one.engine.keepBoth(divergence.id)
            XCTAssertEqual(try self.copies(one).count, 1)
            XCTAssertEqual(try one.title(), "Mine")
            await one.session.setProbe { _ in }
            try await self.goOn(one, after)
            let again = try await self.diverged(one.engine.sync())
            XCTAssertEqual(again.id, divergence.id)
            try await self.inSync(one.engine.keepBoth(again.id))
            XCTAssertEqual(try self.copies(one).count, after == .crash ? 2 : 1)
            for copy in try self.copies(one) { XCTAssertEqual(try one.title(in: copy), "Mine") }
            try await self.assertSame(one, other)
        }
    }

    // MARK: - A staged file is lost

    func testStagedFilesAreFetchedAgainForABookThatDoesNotOpen() async throws {
        for all in [false, true] {
            try await begin()
            let (one, other) = try await pair()
            try await other.title("Theirs")
            try await other.write("texts/arrival.md", "Theirs.\n")
            try await inSync(other.engine.sync())
            await one.session.setProbe { if $0 == .pullMarked { throw Cut() } }
            _ = try? await one.engine.sync()
            let staging = try await stagingOf(one)
            await one.session.abandon()
            for name in try files(in: staging) where all || name == SyncDigest.of(Data("Theirs.\n".utf8)) { try FileManager.default.removeItem(at: staging.appendingPathComponent(name)) }
            do {
                try await one.open()
                XCTFail("it opened")
            } catch { XCTAssertEqual(SyncRepair.after(error).first, .fetchLostFiles, "\(error)") }

            let isWhole = try await SyncEngine.fetchLostFiles(of: one.folder, locations: one.locations, from: SyncRemote(store))
            XCTAssertTrue(isWhole)
            try await one.open()
            XCTAssertEqual(try one.title(), "Theirs")
            try await inSync(one.engine.sync())
            try await assertSame(one, other)
            let again = try await SyncEngine.fetchLostFiles(of: one.folder, locations: one.locations, from: SyncRemote(store))
            XCTAssertFalse(again)
        }
    }
    /// Earlier builds wrote the manifests of a version sorted, and one may have been cut off just then.
    func testAPullOfAnEarlierBuildIsFinished() async throws {
        let (one, other) = try await pair()
        try await other.title("Theirs")
        // The photos are not in the order of their IDs here.
        try await other.caption("shore", "Theirs")
        try await inSync(other.engine.sync())
        let tip = try await tips()[0], blob = try await one.engine.snapshot(tip).blob, last = try await XCTUnwrapped(one.record.lastSynced)
        let synced = SyncedRecord(commitId: tip.commitID, bookId: tip.bookID, bookStateRevision: tip.bookStateRevision, stateDigest: tip.stateDigest)
        let version = StagedVersion(try SyncedSnapshot(blob.book, keepsOrder: false), basedOn: last.bookStateRevision, record: synced)
        await one.session.setProbe { if $0 == .pullMarked { throw Cut() } }
        _ = try? await one.session.takeIn(version)
        let staging = try await stagingOf(one), staged = try files(in: staging)
        XCTAssertFalse(staged.isEmpty)
        await one.session.abandon()
        for name in staged { try FileManager.default.removeItem(at: staging.appendingPathComponent(name)) }
        let isWhole = try await SyncEngine.fetchLostFiles(of: one.folder, locations: one.locations, from: SyncRemote(store))
        XCTAssertTrue(isWhole)
        try await one.open()
        XCTAssertEqual([try one.title(), try one.caption("shore")], ["Theirs", "Theirs"])
        try await inSync(one.engine.sync())
        try await assertSame(one, other)
    }
    /// Also while a pull is under way, when the session gives out no staging folder.
    private func stagingOf(_ mac: Mac) async throws -> URL {
        try await mac.session.withState { $0.url.appendingPathComponent(PullPlan.stagedName, isDirectory: true) }
    }

    /// The same while the book is open: the next sync gets them.
    func testStagedFilesAreFetchedAgainInAnOpenBook() async throws {
        let (one, other) = try await pair()
        try await other.write("texts/arrival.md", "Theirs.\n")
        try await other.session.replaceResources { try Data("theirs\n".utf8).write(to: $0.appendingPathComponent("template/Style.css")) }
        try await inSync(other.engine.sync())
        let staging = try await stagingOf(one)
        await one.session.setProbe { step in
            guard step == .pullMarked else { return }
            for name in try FileManager.default.contentsOfDirectory(atPath: staging.path) { try FileManager.default.removeItem(at: staging.appendingPathComponent(name)) }
        }
        let stuck = try await one.engine.sync()
        guard case .stuck = stuck.result else { return XCTFail("\(stuck.result)") }
        await one.session.setProbe { _ in }
        try await inSync(one.engine.sync())
        try await assertSame(one, other)
        XCTAssertEqual(try one.text("template/Style.css"), "theirs\n")
        XCTAssertEqual(try one.text("texts/arrival.md"), "Theirs.\n")
    }

    // MARK: - The record

    /// `sync.json` that says nothing, or something newer: nothing is guessed, sent or written.
    func testARecordThatCannotBeRead() async throws {
        let (one, _) = try await pair()
        try await one.title("Mine")
        for bytes in ["{", #"{"version": 2}"#, #"{"version": 1, "lastSynced": {"commitId": "x"}}"#] {
            try await one.session.withState { try PullPlan.replaceDurably($0, PullPlan.recordName, with: Data(bytes.utf8)) }
            _ = one.store.requests()
            await assertFails(one) { if case .unreadable(file: "sync.json", _)? = $0 as? BookError { return true }; return false }
            XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") || $0.hasPrefix("batch") }, [], bytes)
            let kept = try await one.session.withState { try $0.bytes(PullPlan.recordName) }
            XCTAssertEqual(kept, Data(bytes.utf8))
        }
    }
}
