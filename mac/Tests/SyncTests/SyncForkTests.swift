import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// Several versions on the remote at once: nothing that a Mac has sent is dropped, and nothing that a user took back returns by itself.
final class SyncForkTests: EngineTestCase {
    /// Both changed the title, and `one` a caption, too.
    private func titles() async throws -> (one: Mac, other: Mac, third: Mac) {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        try await one.title("Mine")
        try await one.caption("segla", "Only mine")
        try await other.title("Theirs")
        try await fork(one, other)
        clock.wait(60)
        return (one, other, third)
    }
    private func version(_ title: String, _ divergence: SyncDivergence) throws -> String { try XCTUnwrap(divergence.versions.first { $0.title == title }).id }
    /// Every commit has what its parents brought: here, the caption.
    private func assertNobodyLostTheCaption(line: UInt = #line) async throws {
        for tip in try await tips() {
            let bytes = try await store.get("books/\(Self.bookID)/content/" + tip.stateDigest)
            let blob = try StateBlob.read(Array(XCTUnwrap(bytes)), digest: tip.stateDigest)
            if !tip.parents.isEmpty, tip.title.text != "Theirs" || tip.parents.count > 1 { XCTAssertEqual(blob.photos.object("segla")?.string("caption"), "Only mine", line: line) }
        }
    }

    // MARK: - Keep both

    /// This Mac's version is on the remote, too, but the one it goes on with is another.
    func testKeepBothOfASentVersion() async throws {
        let (one, other, third) = try await titles()
        let divergence = try diverged(await one.engine.sync())
        let kept = try await one.engine.keepBoth(divergence.id, goingOnWith: version("Theirs", divergence))
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertEqual(kept.conflictCopies.count, 1)
        XCTAssertEqual(try one.title(in: XCTUnwrap(kept.conflictCopies.first)), "Mine")
        XCTAssertEqual(kept.pushed, [])

        // The version that was sent is not in the book. It is asked about.
        let rest = try diverged(kept)
        XCTAssertEqual(rest.conflicts.map(\.kind), [.bookField])
        try await inSync(one.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertEqual(try one.caption("segla"), "Only mine")
        try await assertNobodyLostTheCaption()
        for mac in [other, third] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try copies(one).count, 1)
    }

    /// A Mac without an edit decides, and the one whose version it did not choose is not at the keyboard.
    func testKeepBothDoesNotDropAnotherMacsVersion() async throws {
        let (one, other, third) = try await titles()
        let divergence = try diverged(await third.engine.sync())
        let kept = try await third.engine.keepBoth(divergence.id, goingOnWith: version("Theirs", divergence))
        let rest = try diverged(kept)
        XCTAssertEqual(kept.conflictCopies, [], "what it had is the version that both began with")
        XCTAssertEqual(try third.title(), "Theirs")

        // Until that is decided nothing happens to it elsewhere.
        _ = try diverged(await one.engine.sync(automatic: true))
        XCTAssertEqual(try one.title(), "Mine")
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        for mac in [one, other] { try await inSync(mac.engine.sync(automatic: true)) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertEqual(try one.caption("segla"), "Only mine")
        try await assertNobodyLostTheCaption()
    }

    func testKeepBothWithoutACommonVersion() async throws {
        let (_, _, third) = try await titles()
        try await third.title("Half")
        try await third.session.save()
        let abandoned = ["targetCommit": UUID().uuidString.lowercased(), "error": "A staged file is gone.", "at": "2026-12-01T10:00:00.000Z"]
        try await third.set(record: ["version": 1, "remoteId": third.remote.identity(), "enabled": true, "abandoned": abandoned])
        let divergence = try diverged(await third.engine.sync())
        guard case .noCommonVersion = divergence.reason else { return XCTFail("\(divergence.reason)") }
        let kept = try await third.engine.keepBoth(divergence.id, goingOnWith: version("Theirs", divergence))
        XCTAssertEqual(try third.title(in: XCTUnwrap(kept.conflictCopies.first)), "Half")
        let rest = try diverged(kept), count = try await tips().count
        XCTAssertEqual(count, 2)
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        XCTAssertEqual(try third.caption("segla"), "Only mine")
        try await assertNobodyLostTheCaption()
    }

    /// The user asked for the copy, so there is one, also of a version that is on the remote.
    func testResolveKeepsTheCopyThatWasAskedFor() async throws {
        let (one, _, third) = try await titles()
        for (mac, title) in [(third, "Along the coast"), (one, "Mine")] {
            let divergence = try diverged(await mac.engine.sync())
            // The first stops before anything is sent, so that the second has something to decide, too.
            let isCut = mac === third ? cut(mac, .before, "/snapshots/") : Locked(true)
            let outcome = try? await mac.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .remote), keepingCopy: true)
            XCTAssertTrue(isCut.value)
            if mac === one { XCTAssertEqual(outcome?.conflictCopies.count, 1) }
            let copy = try XCTUnwrap(copies(mac).first)
            XCTAssertEqual(try mac.title(in: copy), title)
        }
        XCTAssertEqual(try one.title(), "Theirs")
    }

    // MARK: - Edits after a merge

    /// The network goes as soon as the merge is in the book; the user takes back what the others did.
    func testAnEditAfterAMergeThatWasNotSent() async throws {
        for restarts in [false, true] {
            try await begin()
            let (one, other) = try await pair()
            let third = try await second("Living room", of: one)
            let title = try XCTUnwrap(third.title()), caption = try XCTUnwrap(third.caption("segla"))
            try await one.title("From the studio")
            try await other.caption("segla", "From the laptop")
            try await fork(one, other)
            clock.wait(60)
            third.store.step = { _, _ in if try third.title() == "From the studio", try third.caption("segla") == "From the laptop" { throw SyncStoreError(.unavailable) } }
            await assertFails(third)
            XCTAssertEqual(try third.title(), "From the studio")
            if restarts { try await third.open() }
            try await third.title(title)
            try await third.caption("segla", caption)
            third.store.step = { _, _ in }
            clock.wait(60)
            try await inSync(third.engine.sync())
            XCTAssertEqual(try third.title(), title)
            XCTAssertEqual(try third.caption("segla"), caption)
            for mac in [one, other] { try await inSync(mac.engine.sync()) }
            try await assertSame(one, other, third)
        }
    }

    /// The merge has this Mac's own edit, which the user takes back before the merge is in the book.
    func testAnEditWhileTheMergeIsSent() async throws {
        for request in [WatchedStore.Moment.before, .after] {
            for restarts in [false, true] {
                try await begin()
                let (one, other) = try await pair()
                let third = try await second("Living room", of: one)
                let shore = try XCTUnwrap(third.caption("shore"))
                try await one.title("From the studio")
                try await other.caption("segla", "From the laptop")
                try await fork(one, other)
                clock.wait(60)
                try await third.caption("shore", "A mistake")
                // Its second commit is the merge.
                let count = Locked(0)
                third.store.step = { moment, asked in
                    guard moment == request, asked.hasPrefix("put"), asked.contains("/snapshots/") else { return }
                    if count.change({ $0 += 1; return $0 }) == 2 { throw SyncStoreError(.unavailable) }
                }
                await assertFails(third)
                XCTAssertEqual(count.value, 2)
                if restarts { try await third.open() }
                try await third.caption("shore", shore)
                third.store.step = { _, _ in }
                clock.wait(60)
                try await inSync(third.engine.sync())
                XCTAssertEqual(try third.caption("shore"), shore)
                XCTAssertEqual(try third.title(), "From the studio")
                for mac in [one, other] { try await inSync(mac.engine.sync()) }
                try await assertSame(one, other, third)
            }
        }
    }

    /// Two Macs join the same versions at the same time, so their merges have two versions in common.
    func testAnEditAfterAMergeThatAnotherMacAlsoMade() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        let title = try XCTUnwrap(third.title()), caption = try XCTUnwrap(third.caption("segla"))
        try await one.title("From the studio")
        try await one.write("texts/arrival.md", "One, from the studio.\n\nTwo.\n\nThree.\n")
        try await other.caption("segla", "From the laptop")
        try await other.write("texts/arrival.md", "One.\n\nTwo.\n\nThree, from the laptop.\n")
        try await fork(one, other)
        clock.wait(60)
        try await at(one, .before, "/snapshots/") { try await self.inSync(third.engine.sync()) }
        // Stops when it has sent its own.
        let isSent = Locked(false)
        let first = one.store.step
        one.store.step = { moment, request in
            if isSent.value { throw SyncStoreError(.unavailable) }
            try await first(moment, request)
            if moment == .after, request.hasPrefix("put"), request.contains("/snapshots/") { isSent.change { $0 = true } }
        }
        await assertFails(one)
        let count = try await tips().count
        XCTAssertEqual(count, 2)
        clock.wait(60)

        try await third.title(title)
        try await third.caption("segla", caption)
        try await third.write("texts/arrival.md", "One.\n\nTwo.\n\nThree.\n")
        try await inSync(third.engine.sync())
        XCTAssertEqual(try third.title(), title)
        XCTAssertEqual(try third.caption("segla"), caption)
        XCTAssertEqual(try third.text("texts/arrival.md"), "One.\n\nTwo.\n\nThree.\n")
        one.store.step = { _, _ in }
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
    }

    /// The same, but the two were asked and decided differently. That is a conflict again, whatever is edited after it.
    func testAConflictThatTwoMacsDecidedDifferently() async throws {
        let (one, other, third) = try await titles()
        let (mine, theirs) = (try diverged(await one.engine.sync()), try diverged(await third.engine.sync()))
        let (keepsMine, keepsTheirs) = (try side(of: "Mine", mine), try side(of: "Theirs", theirs))
        try await at(one, .before, "/snapshots/") { try await self.inSync(third.engine.resolve(theirs.id, choices: keepsTheirs)) }
        let outcome = try await one.engine.resolve(mine.id, choices: keepsMine)
        one.store.step = { _, _ in }
        clock.wait(60)
        XCTAssertFalse(try diverged(outcome).conflicts.isEmpty)
        try await third.title("Along the coast")
        let rest = try diverged(await third.engine.sync())
        XCTAssertEqual(rest.conflicts.map(\.kind), [.bookField])
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.title(), "Along the coast")
        XCTAssertEqual(try one.caption("segla"), "Only mine")
    }
    /// The choices that give the book this title.
    private func side(of title: String, _ divergence: SyncDivergence) throws -> MergeChoices {
        var choices = MergeChoices()
        for conflict in divergence.conflicts { choices.byID[ExactString(conflict.id)] = conflict.remoteSummary.contains(title) ? .remote : .local }
        return choices
    }

    /// The decision was written down with the merge, and is not asked for again.
    func testADecisionIsNotLostWithTheNetwork() async throws {
        for restarts in [false, true] {
            try await begin()
            let (one, other, third) = try await titles()
            try await third.caption("shore", "From the living room")
            let divergence = try diverged(await third.engine.sync())
            let count = Locked(0)
            third.store.step = { moment, asked in
                guard moment == .before, asked.hasPrefix("put"), asked.contains("/snapshots/") else { return }
                if count.change({ $0 += 1; return $0 }) == 2 { throw SyncStoreError(.unavailable) }
            }
            _ = try? await third.engine.resolve(divergence.id, choices: side(of: "Mine", divergence))
            XCTAssertEqual(count.value, 2)
            if restarts { try await third.open() }
            third.store.step = { _, _ in }
            try await inSync(third.engine.sync(automatic: true))
            for mac in [one, other] { try await inSync(mac.engine.sync()) }
            try await assertSame(one, other, third)
            XCTAssertEqual(try other.title(), "Mine")
            XCTAssertEqual(try other.caption("shore"), "From the living room")
        }
    }

    /// Both send the book as its first version at the same time. What differs is a conflict, and what only one has stays.
    func testTwoBeginnings() async throws {
        for differs in [false, true] {
            try await begin()
            let one = try await first()
            try await one.session.save()
            let folder = work.appendingPathComponent("Laptop/Coast.imageflow", isDirectory: true)
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: one.folder, to: folder)
            let other = try await mac("Laptop", folder)
            if differs {
                try await one.title("Mine")
                try await other.caption("segla", "Theirs")
                try await other.session.replaceResources { try Data("new\n".utf8).write(to: $0.appendingPathComponent("template/new.txt")) }
            }
            try await at(one, .before, "/snapshots/") { try await self.inSync(other.engine.start()) }
            try await one.engine.start()
            one.store.step = { _, _ in }
            clock.wait(60)
            let count = try await tips().count
            XCTAssertEqual(count, 2)
            let outcome = try await one.engine.sync()
            if differs {
                let divergence = try diverged(outcome)
                XCTAssertEqual(Set(divergence.conflicts.map(\.kind)), [.bookField, .photo])
                try await inSync(one.engine.resolve(divergence.id, choices: MergeChoices(defaultSide: .local)))
                XCTAssertEqual(try one.text("template/new.txt"), "new\n")
            } else { try inSync(outcome) }
            try await inSync(other.engine.sync())
            try await assertSame(one, other)
        }
    }

    /// A Mac that has none of the pictures joins the versions; the snapshot it sends has what each of them says of its own.
    func testPicturesOfAllVersions() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        let segla = try await add("segla", "from the studio", to: one), shore = try await add("shore", "from the laptop", to: other)
        try await one.title("From the studio")
        try await other.caption("segla", "From the laptop")
        try await fork(one, other)
        clock.wait(60)
        let cottage = try await add("cottage", "from the living room", to: third)
        try await third.caption("shore", "From the living room")
        try await inSync(third.engine.sync())
        let tip = try await tips()[0], bytes = try await XCTUnwrapped(store.get("books/\(Self.bookID)/content/" + tip.stateDigest))
        XCTAssertEqual(tip.parents.count, 3)
        let blob = try StateBlob.read(Array(bytes), digest: tip.stateDigest)
        for (id, digest, mac) in [("segla", segla, "Studio"), ("shore", shore, "Laptop"), ("cottage", cottage, "Living room")] {
            XCTAssertEqual(blob.facts.object(id)?.string("digest"), digest, id)
            XCTAssertEqual(blob.originals[id]?.digest, digest, id)
            XCTAssertEqual(blob.named?[id]?.by?.text, mac)
            XCTAssertNotNil(blob.previews[digest], id)
        }
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        let still = try await inSync(third.engine.sync())
        XCTAssertEqual(still.pulled + still.pushed, [])
    }

    // MARK: - What only looks like several versions

    func testACommitBetweenIsStillArriving() async throws {
        let (one, other) = try await pair()
        try await one.title("Second")
        try await inSync(one.engine.sync())
        let middle = try await tips()[0]
        for title in ["Third", "Fourth"] {
            clock.wait(60)
            try await one.title(title)
            try await inSync(one.engine.sync())
        }
        clock.wait(60)
        let key = try RemoteKey.commit(Self.bookID, middle.commitID), stored = try await store.get(key)
        try await store.delete([key])
        let before = try other.text("project.json"), outcome = try await other.engine.sync()
        guard case .remoteBehind = outcome.result else { return XCTFail("\(outcome.result)") }
        XCTAssertEqual(try other.text("project.json"), before)
        _ = try await store.putIfAbsent(key, .bytes(XCTUnwrap(stored)), sha256: nil, progress: nil)
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
    }

    /// One that is lacking behind both versions for good does not keep them from being joined.
    func testAnOldCommitThatIsGone() async throws {
        let (one, other) = try await pair()
        let oldest = try await tips()[0]
        try await one.title("Second")
        try await inSync(one.engine.sync())
        try await inSync(other.engine.sync())
        try await store.delete([RemoteKey.commit(Self.bookID, oldest.commitID)])
        for mac in [one, other] { try await mac.open() }
        clock.wait(60)
        try await one.title("Mine")
        try await other.caption("segla", "Theirs")
        try await fork(one, other)
        clock.wait(60)
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other)
    }
}
