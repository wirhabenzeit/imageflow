import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

extension Mac {
    func original(_ id: String) -> URL { folder.appendingPathComponent("photos/\(id).jpg") }
    func originalText(_ id: String) throws -> String? { FileManager.default.fileExists(atPath: original(id).path) ? try text("photos/\(id).jpg") : nil }
    /// The user puts an original into the book's folder, and the app looks at it.
    func export(_ id: String, _ text: String) async throws -> String {
        let bytes = Data(text.utf8), digest = SyncDigest.of(bytes)
        try await session.replaceResources { folder in
            let photos = folder.appendingPathComponent("photos")
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
            try bytes.write(to: photos.appendingPathComponent(id + ".jpg"))
        }
        await pictures.set(id, .init(digest: digest, url: original(id)), preview: Data(("preview of " + text).utf8))
        let fact = #"{"width": 10, "height": 8, "digest": "\#(digest)", "verified": "2026-12-01T10:00:00.000Z"}"#
        await session.record(pictureFacts: [id: Data(fact.utf8)])
        return digest
    }
    /// The app looks at the originals in the folder again.
    func look() async throws {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/photos")) ?? [] where name.hasSuffix(".jpg") {
            let place = folder.appendingPathComponent("photos/" + name)
            await pictures.set(String(name.dropLast(4)), .init(digest: try await SyncDigest.of(file: place), url: place))
        }
    }
    /// Files that were left hidden in the book.
    func hidden() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(BookPath.stagingPrefix) } }
}

final class SyncOriginalsTests: EngineTestCase {
    private func key(_ digest: String) -> String { "books/\(Self.bookID)/originals/\(digest).jpg" }
    private func isOnRemote(_ digest: String) async throws -> Bool { try await store.head(key(digest)) != nil }
    private func assertQuiet(_ macs: Mac..., line: UInt = #line) async throws {
        for mac in macs {
            try await mac.look()
            let outcome = try await inSync(mac.engine.sync(), line: line)
            XCTAssertEqual(outcome.pushed + outcome.pulled + outcome.replacedOriginals, [], mac.name, line: line)
        }
    }
    /// Two Macs that both have this original of a photo.
    private func pair(having text: String) async throws -> (Mac, Mac, String) {
        let (one, other) = try await pair(), digest = try await one.export("segla", text)
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.placed, ["segla"])
        try await other.look()
        clock.wait(60)
        return (one, other, digest)
    }

    func testAnOriginalArrivesOnAnotherMac() async throws {
        let (one, other) = try await pair()
        for id in ["segla", "shore", "light"] { _ = try await one.export(id, "original of " + id) }
        let sent = try await inSync(one.engine.sync())
        XCTAssertEqual(sent.originalsLeft, 0)
        try await inSync(other.engine.sync())
        XCTAssertNil(try other.originalText("segla"), "only when it is asked for")

        let first = try await other.engine.fetchOriginals(of: ["shore"])
        XCTAssertEqual(first.placed, ["shore"])
        XCTAssertNil(try other.originalText("segla"))
        let seen = Locked<[SyncProgress]>([])
        let rest = try await other.engine.fetchOriginals { progress in seen.change { $0.append(progress) } }
        XCTAssertEqual(rest.placed, ["light", "segla"])
        XCTAssertEqual(seen.value.last, SyncProgress(done: 2, total: 2))
        for id in ["segla", "shore", "light"] { XCTAssertEqual(try other.originalText(id), "original of " + id) }
        let again = try await other.engine.fetchOriginals()
        XCTAssertEqual(again.placed + again.left, [])
        XCTAssertEqual(try other.hidden(), [])
        let waiting = try await other.session.originalsFolder()
        XCTAssertEqual(try files(in: waiting), [])
        try await assertQuiet(one, other)
        try await assertSame(one, other)
    }

    func testADamagedDownloadChangesNothing() async throws {
        let (one, other) = try await pair(), digest = try await one.export("segla", "the original")
        // The store holds other bytes under its name.
        try await store.putIfAbsent(key(digest), .bytes(Data("damaged".utf8)))
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual([fetched.placed, fetched.left], [[], ["segla"]])
        XCTAssertNotNil(fetched.leftBecause)
        XCTAssertNil(try other.originalText("segla"))
        XCTAssertEqual(try other.hidden(), [])
        // Once it is gone there, the Mac that has it sends it again by itself, also when it knew of it.
        try await store.delete([key(digest)])
        try await inSync(one.engine.sync())
        let next = try await other.engine.fetchOriginals()
        XCTAssertEqual(next.placed, ["segla"])
        XCTAssertEqual(try other.originalText("segla"), "the original")
    }

    func testOneThatHasNotArrivedIsNamed() async throws {
        let (one, other) = try await pair()
        _ = try await one.export("segla", "the original")
        let isCut = cut(one, .before, "/originals/")
        let sent = try await inSync(one.engine.sync())
        XCTAssertTrue(isCut.value)
        XCTAssertEqual(sent.originalsLeft, 1)
        try await inSync(other.engine.sync())
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual(fetched.notArrived.map(\.photo), ["segla"])
        XCTAssertEqual(fetched.notArrived.first?.mac, "Studio")
        XCTAssertNotNil(fetched.notArrived.first?.since)
        // After a crash the upload goes on.
        try await one.open()
        try await inSync(one.engine.sync())
        let next = try await other.engine.fetchOriginals()
        XCTAssertEqual(next.placed, ["segla"])
    }

    func testOneThatIsExportedAgainReplacesTheOldFile() async throws {
        let (one, other, first) = try await pair(having: "first")
        for text in ["second", "third"] {
            _ = try await one.export("segla", text)
            try await inSync(one.engine.sync())
            let outcome = try await inSync(other.engine.sync())
            XCTAssertEqual(outcome.replacedOriginals, ["segla"])
            XCTAssertEqual(try other.originalText("segla"), text)
            XCTAssertEqual(try other.hidden(), [])
            try await assertQuiet(other, one)
            clock.wait(60)
        }
        let isThere = try await isOnRemote(first)
        XCTAssertTrue(isThere, "the history still has it")
    }

    /// The old file stays until the new one can be had, and is left alone when a download of that is damaged.
    func testTheOldFileStaysUntilTheNewOneIsThere() async throws {
        let (one, other, _) = try await pair(having: "first")
        let second = try await one.export("segla", "second")
        _ = cut(one, .before, "/originals/")
        try await inSync(one.engine.sync())
        let early = try await inSync(other.engine.sync())
        XCTAssertEqual(early.replacedOriginals, [])
        XCTAssertEqual(try other.originalText("segla"), "first")
        try await store.putIfAbsent(key(second), .bytes(Data("damaged".utf8)))
        let damaged = try await inSync(other.engine.sync())
        XCTAssertEqual(damaged.replacedOriginals, [])
        XCTAssertNotNil(damaged.leftBecause)
        XCTAssertEqual(try other.originalText("segla"), "first")
        // The older one does not go back over the new one.
        XCTAssertEqual(early.pushed + damaged.pushed, [])
        try await store.delete([key(second)])
        try await one.open()
        try await inSync(one.engine.sync())
        let late = try await inSync(other.engine.sync())
        XCTAssertEqual(late.replacedOriginals, ["segla"])
        XCTAssertEqual(try other.originalText("segla"), "second")
    }

    /// Both exported one: the later sync goes on with its own, and neither is lost.
    func testThisMacsOwnFileIsNeverReplaced() async throws {
        let (one, other, _) = try await pair(having: "first")
        let theirs = try await one.export("segla", "theirs")
        try await inSync(one.engine.sync())
        let mine = try await other.export("segla", "mine")
        let outcome = try await inSync(other.engine.sync())
        XCTAssertEqual(outcome.replacedOriginals, [])
        XCTAssertEqual(try other.originalText("segla"), "mine")
        let kept = try await [isOnRemote(theirs), isOnRemote(mine)]
        XCTAssertEqual(kept, [true, true])
        // One the app has not looked at yet is no older version either.
        try Data("just saved".utf8).write(to: one.original("segla"))
        let next = try await inSync(one.engine.sync())
        XCTAssertEqual(next.replacedOriginals, [])
        let asked = try await one.engine.fetchOriginals(of: ["segla"])
        XCTAssertEqual(asked.placed, [])
        XCTAssertEqual(try one.originalText("segla"), "just saved")
    }

    /// The only copy of a version that the history names goes up before it is replaced.
    func testAnOlderVersionThatNeverWentUpDoesSoBeforeItIsReplaced() async throws {
        let (one, other) = try await pair()
        let first = try await other.export("segla", "first")
        _ = cut(other, .before, "/originals/")
        try await inSync(other.engine.sync())
        try await inSync(one.engine.sync())
        clock.wait(60)
        _ = try await one.export("segla", "second")
        try await inSync(one.engine.sync())
        let before = try await isOnRemote(first)
        XCTAssertFalse(before)
        // While it cannot go up, it stays.
        other.store.step = { now, request in if now == .before, request.hasPrefix("put"), request.contains(first) { throw SyncStoreError(.full) } }
        let full = try await inSync(other.engine.sync())
        XCTAssertEqual(full.replacedOriginals, [])
        XCTAssertEqual(try other.originalText("segla"), "first")
        other.store.step = { _, _ in }
        let outcome = try await inSync(other.engine.sync())
        XCTAssertEqual(outcome.replacedOriginals, ["segla"])
        XCTAssertEqual(try other.originalText("segla"), "second")
        let after = try await isOnRemote(first)
        XCTAssertTrue(after)
    }

    /// What was downloaded before a crash is used, if it is whole.
    func testADownloadGoesOnAfterACrash() async throws {
        let (one, other) = try await pair()
        let (segla, shore) = (try await one.export("segla", "original one"), try await one.export("shore", "original two"))
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let waiting = try await other.session.originalsFolder()
        try Data("original one".utf8).write(to: waiting.appendingPathComponent(segla))
        try Data("origi".utf8).write(to: waiting.appendingPathComponent(shore))
        try Data("origi".utf8).write(to: waiting.appendingPathComponent(".sync-half.tmp"))
        try await other.open()
        other.store.step = { now, request in if now == .after, request.hasPrefix("download"), request.contains(shore) { throw SyncStoreError(.failed(code: "x")) } }
        let cutOff = try await other.engine.fetchOriginals()
        XCTAssertEqual([cutOff.placed, cutOff.left], [["segla"], ["shore"]])
        XCTAssertEqual(other.store.requests().filter { $0.hasPrefix("download") && $0.contains(segla) }, [])
        XCTAssertNil(try other.originalText("shore"))
        try await other.open()
        let next = try await other.engine.fetchOriginals()
        XCTAssertEqual(next.placed, ["shore"])
        XCTAssertEqual(try other.originalText("shore"), "original two")
        XCTAssertEqual(try files(in: waiting), [])
    }

    /// A file that was put in place, and a crash before that was written down: it is not taken for an edit, which would go over the next version.
    func testACrashAfterTheFileIsInPlace() async throws {
        let (one, other, _) = try await pair(having: "first")
        _ = try await one.export("segla", "second")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        var record = try await XCTUnwrapped(other.record.lastSynced)
        record.localDigests["segla"] = SyncDigest.of(Data("first".utf8))
        try await other.session.change(syncRecord: .synced(record))
        try await other.open()
        try await other.look()
        clock.wait(60)
        _ = try await one.export("segla", "third")
        try await inSync(one.engine.sync())
        let outcome = try await inSync(other.engine.sync())
        XCTAssertEqual(outcome.pushed, [])
        XCTAssertEqual(try other.originalText("segla"), "third")
    }

    /// Another program writes the file in the moment before it is replaced.
    func testAFileThatChangesAtTheLastMomentIsKept() throws {
        let folder = try scratch(), staged = folder.appendingPathComponent("staged"), photo = folder.appendingPathComponent("photos/a.jpg")
        try Data("new".utf8).write(to: staged)
        let (new, old) = (SyncDigest.of(Data("new".utf8)), SyncDigest.of(Data("old".utf8)))
        func put(_ probe: () throws -> Void = {}) throws -> PlacedOriginal { try PlacedOriginal.put(staged.path, new, at: "photos/a.jpg", replacing: old, in: folder.path, probe: probe) }
        XCTAssertEqual(try put(), .placed)
        XCTAssertEqual(try put(), .wasThere)
        try Data("old".utf8).write(to: photo)
        XCTAssertEqual(try put { try Data("the user's".utf8).write(to: photo) }, .keptOther)
        XCTAssertEqual(try String(contentsOf: photo, encoding: .utf8), "the user's")
        XCTAssertEqual(try put(), .keptOther)
        try Data("old".utf8).write(to: photo)
        XCTAssertEqual(try put(), .placed)
        XCTAssertEqual(try String(contentsOf: photo, encoding: .utf8), "new")
        XCTAssertEqual(try files(in: folder), ["photos", "staged"])
        for path in ["photos/../a.jpg", "a.jpg", "texts/a.md", "photos/.git/a.jpg"] { XCTAssertThrowsError(try PlacedOriginal.put(staged.path, new, at: path, replacing: nil, in: folder.path)) }
        // A folder that leads out of the book.
        let outside = try scratch(), book = try scratch()
        try FileManager.default.createSymbolicLink(at: book.appendingPathComponent("photos"), withDestinationURL: outside)
        XCTAssertEqual(try PlacedOriginal.put(staged.path, new, at: "photos/a.jpg", replacing: nil, in: book.path), .keptOther)
        XCTAssertEqual(try files(in: outside), [])
    }

    /// The user exports a photo again, and a sync comes before the app has written down what it is: the file is new, not an older version, whatever else the sync takes in.
    func testOwnExportSurvivesAPullAndAMerge() async throws {
        for merges in [false, true] {
            try await begin()
            let (one, other, first) = try await pair(having: "first")
            try await one.title("Another title")
            try await inSync(one.engine.sync())
            if merges { try await other.caption("shore", "Edited here") }
            try Data("the user's new export".utf8).write(to: other.original("segla"))
            try await other.look()
            let outcome = try await inSync(other.engine.sync())
            XCTAssertEqual([outcome.pulled.count, outcome.pushed.count], [1, merges ? 1 : 0])
            XCTAssertEqual(try other.originalText("segla"), "the user's new export", "merges: \(merges)")
            let synced = try await XCTUnwrapped(other.record.lastSynced)
            // Without a digest of its own it is compared with the version's.
            XCTAssertEqual(synced.localDigests["segla"] ?? synced.photoDigests["segla"], first, "merges: \(merges)")
            // Once that is written down, it goes up as any new export.
            clock.wait(60)
            let second = try await other.export("segla", "the user's new export")
            try await inSync(other.engine.sync())
            let isThere = try await isOnRemote(second)
            XCTAssertTrue(isThere)
            let taken = try await inSync(one.engine.sync())
            XCTAssertEqual(taken.replacedOriginals, ["segla"])
        }
    }

    /// Whatever the record says: a file that no version has ever named may be the only one.
    func testAFileThatNoVersionNamesIsNotReplaced() async throws {
        let (_, other, _) = try await pair(having: "first")
        try Data("in no version".utf8).write(to: other.original("segla"))
        var record = try await XCTUnwrapped(other.record.lastSynced)
        record.localDigests["segla"] = SyncDigest.of(Data("in no version".utf8))
        try await other.session.change(syncRecord: .synced(record))
        let fetched = try await other.engine.fetchOriginals()
        XCTAssertEqual([fetched.placed, fetched.keptOther], [[], ["segla"]])
        XCTAssertEqual(try other.originalText("segla"), "in no version")
    }

    /// The note of what was put in place was lost. Later the user takes the old file back on purpose.
    func testGoingBackToTheOldFileAfterALostNote() async throws {
        let (one, other, first) = try await pair(having: "first")
        _ = try await one.export("segla", "second")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        var record = try await XCTUnwrapped(other.record.lastSynced)
        record.localDigests["segla"] = first
        try await other.session.change(syncRecord: .synced(record))
        try await other.open()
        // The originals of the remote cannot be listed at the moment.
        other.store.step = { _, request in if request.hasPrefix("list"), request.hasSuffix("/originals/") { throw SyncStoreError(.failed(code: "x")) } }
        try await other.look()
        try await inSync(other.engine.sync())
        other.store.step = { _, _ in }
        clock.wait(60)
        _ = try await other.export("segla", "first")
        let outcome = try await inSync(other.engine.sync())
        XCTAssertEqual(outcome.replacedOriginals, [])
        XCTAssertEqual(outcome.pushed.count, 1)
        XCTAssertEqual(try other.originalText("segla"), "first")
        try await inSync(one.engine.sync())
        XCTAssertEqual(try one.originalText("segla"), "first")
    }

    /// The same when the note could not be written, and the user is faster than the next sync.
    func testANoteThatCouldNotBeWrittenIsWrittenLater() async throws {
        let (one, other, _) = try await pair(having: "first")
        _ = try await one.export("segla", "second")
        try await inSync(one.engine.sync())
        let state = try await other.session.originalsFolder().deletingLastPathComponent().path
        other.store.step = { now, request in if now == .after, request.hasPrefix("download"), request.contains("/originals/") { chmod(state, 0o500) } }
        let replaced = try await other.engine.sync()
        chmod(state, 0o700)
        other.store.step = { _, _ in }
        XCTAssertEqual(replaced.replacedOriginals, ["segla"])
        clock.wait(60)
        _ = try await other.export("segla", "first")
        let outcome = try await inSync(other.engine.sync())
        XCTAssertEqual(outcome.replacedOriginals, [])
        XCTAssertEqual(try other.originalText("segla"), "first")
        XCTAssertEqual(outcome.pushed.count, 1)
    }

    // MARK: - Sending many

    func testAFullStoreIsAskedOnce() async throws {
        let one = try await first()
        for id in ["segla", "shore", "light"] { _ = try await one.export(id, "original of " + id) }
        one.store.step = { now, request in if now == .before, request.hasPrefix("put"), request.contains("/originals/") { throw SyncStoreError(.full) } }
        let outcome = try await inSync(one.engine.start())
        XCTAssertEqual(outcome.originalsLeft, 3)
        XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") && $0.contains("/originals/") }.count, 1)
        // An error of one is no reason to leave the others.
        one.store.step = { now, request in if now == .before, request.hasPrefix("put"), request.contains(SyncDigest.of(Data("original of segla".utf8))) { throw SyncStoreError(.failed(code: "x")) } }
        let next = try await inSync(one.engine.sync())
        XCTAssertEqual(next.originalsLeft, 1)
    }

    func testAnEditDoesNotWaitForTheOriginals() async throws {
        let one = try await first()
        _ = try await one.export("segla", "a large one")
        let edited = Locked<SyncOutcome?>(nil)
        try await at(one, .before, "/originals/") {
            let running = await one.engine.status
            XCTAssertFalse(running.isRunning)
            XCTAssertEqual(running.originals, SyncProgress(done: 0, total: 1))
            try await one.title("Edited meanwhile")
            let outcome = try await one.engine.sync()
            edited.change { $0 = outcome }
        }
        let outcome = try await inSync(one.engine.start())
        XCTAssertEqual(outcome.originalsLeft, 0)
        XCTAssertEqual(edited.value?.pushed.count, 1)
        XCTAssertEqual(edited.value?.originalsLeft, 1)
        let tip = try await tips().last
        XCTAssertEqual(tip?.title.text, "Edited meanwhile")
    }

    func testAnUploadStopsWhenTheBookIsDeleted() async throws {
        let one = try await first()
        for id in ["segla", "shore", "light"] { _ = try await one.export(id, "original of " + id) }
        await one.engine.look(every: .zero)
        let store = store
        try await at(one, .after, "/originals/") { _ = try await SyncRemote(store).deleteBook(Self.bookID) }
        let outcome = try await one.engine.start()
        XCTAssertEqual(outcome.originalsLeft, 2)
        XCTAssertEqual(one.store.requests().filter { $0.hasPrefix("put") && $0.contains("/originals/") }.count, 1)
    }

    /// A clean-up took what a push had just named again.
    func testAPreviewThatIsGoneIsSentAgain() async throws {
        let (one, other) = try await pair(), digest = try await one.export("segla", "the original")
        try await inSync(one.engine.sync())
        let proxies = try await SyncRemote(store).objects(Self.bookID, in: .proxies).map(\.key)
        XCTAssertEqual(proxies.count, 1)
        try await store.delete(proxies)
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        let preview = await other.pictures.preview(of: digest)
        XCTAssertNotNil(preview)
    }
}

extension SyncEngine {
    func look(every: Duration) { looksEvery = every }
}
