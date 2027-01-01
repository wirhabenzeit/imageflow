import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync

/// Several versions on the remote at once: nothing that a Mac has sent is dropped, and nothing that a user took back returns by itself.
final class SyncForkTests: EngineTestCase {
    override var isLegacy: Bool { false }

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
            if !tip.parents.isEmpty, tip.title.text != "Theirs" || tip.parents.count > 1 { XCTAssertEqual(blob.photos["segla"]?.record?.string("caption"), "Only mine", line: line) }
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
        _ = try diverged(await one.engine.sync())
        XCTAssertEqual(try one.title(), "Mine")
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertEqual(try one.caption("segla"), "Only mine")
        try await assertNobodyLostTheCaption()
    }

    /// No merge has the two templates. The version that was not chosen is kept as a book of its own, and with that it is over, for every Mac.
    func testKeepBothOfVersionsThatCannotBeJoined() async throws {
        for (goesOnWithOwn, isCut) in [(true, false), (false, false), (true, true)] {
            try await begin()
            let (one, other) = try await pair()
            let third = try await second("Living room", of: one)
            try await one.edit(#"{"project": {"template.id": "another"}}"#)
            try await other.title("Theirs")
            try await other.write("texts/arrival.md", "Theirs.\n")
            _ = try await add("segla", "from the laptop", to: other)
            try await fork(one, other)
            clock.wait(60)
            let divergence = try diverged(await one.engine.sync())
            guard case .notMergeable = divergence.reason else { return XCTFail("\(divergence.reason)") }
            let own = try await XCTUnwrapped(one.record.lastSynced).commitId, chosen = try XCTUnwrap(divergence.versions.first { ($0.id == own) == goesOnWithOwn }).id
            if isCut {
                let cut = cut(one, .before, "/snapshots/")
                _ = try? await one.engine.keepBoth(divergence.id, goingOnWith: chosen)
                XCTAssertTrue(cut.value)
                XCTAssertEqual(try copies(one).count, 1)
                // What was decided was written down, and an edit since is one after it.
                try await one.open()
                try await one.caption("shore", "Later")
                clock.wait(60)
                try await inSync(one.engine.sync())
                XCTAssertEqual(try one.caption("shore"), "Later")
                XCTAssertEqual(try copies(one).count, 1)
            } else {
                // The disk has all of the copy before the commit is sent.
                let flushed = Locked<Set<String>>([]), before = Locked<Set<String>>([])
                try await at(one, .before, "/snapshots/") { before.change { $0 = flushed.value } }
                let kept = try await BookFiles.$flushed.withValue({ path in flushed.change { _ = $0.insert(path) } }) { try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: chosen)) }
                one.store.step = { _, _ in }
                XCTAssertEqual(kept.missingInCopies, [:])
                let name = try XCTUnwrap(kept.conflictCopies.first).lastPathComponent
                for path in ["/project.json", "/texts/arrival.md", "/template/index.tsx", "/texts"] + (goesOnWithOwn ? ["/photos/segla.jpg", "/photos", "/assets-meta.json"] : []) {
                    XCTAssertTrue(before.value.contains { $0.hasSuffix(name + path) }, path)
                }
                XCTAssertEqual([kept.conflictCopies.count, kept.pushed.count], [1, 1])
                let copy = try XCTUnwrap(kept.conflictCopies.first), id = try one.json("project.json", in: copy)["bookId"] as? String
                XCTAssertNotEqual(id, Self.bookID)
                XCTAssertEqual(try one.title(in: copy) == "Theirs", goesOnWithOwn)
                let text = try String(contentsOf: copy.appendingPathComponent("texts/arrival.md"), encoding: .utf8)
                XCTAssertEqual(text == "Theirs.\n", goesOnWithOwn)
                // Another Mac's original comes along.
                if goesOnWithOwn { XCTAssertEqual(try String(contentsOf: copy.appendingPathComponent("photos/segla.jpg"), encoding: .utf8), "from the laptop") }
                // It opens as any book.
                let opened = try await mac("Copy", copy)
                let hasQuestion = await opened.session.question != nil
                XCTAssertFalse(hasQuestion)
            }
            // The laptop has an original that the chosen version does not know of, and sends that once more.
            for mac in [other, third, one] { try await inSync(mac.engine.sync()) }
            try await assertSame(one, other, third)
            XCTAssertEqual(try third.title() == "Theirs", !goesOnWithOwn)
        }
    }

    /// The chosen version is the one last synced, and just as it goes into the book, a file changes for a moment. What was asked for is still done.
    func testKeepBothIsNotForgotten() async throws {
        let (one, other) = try await pair()
        try await one.title("Mine")
        try await other.caption("segla", "Theirs")
        try await fork(one, other)
        clock.wait(60)
        try await one.caption("segla", "Edited")
        let divergence = try diverged(await one.engine.sync()), own = try await XCTUnwrapped(one.record.lastSynced).commitId
        let style = one.folder.appendingPathComponent("template/Style.css"), before = try Data(contentsOf: style), isChanged = Locked(false)
        beforeTaking.change { body in
            body = {
                try Data("p { color: blue; }\n".utf8).write(to: style)
                isChanged.change { $0 = true }
            }
        }
        await one.pictures.onLook { if isChanged.value { try? before.write(to: style) } }
        let kept = try await one.engine.keepBoth(divergence.id, goingOnWith: own)
        XCTAssertTrue(isChanged.value)
        try inSync(kept)
        XCTAssertEqual(kept.conflictCopies.count, 1)
        XCTAssertEqual(try one.title(), "Mine")
        XCTAssertEqual(try one.caption("segla"), "Theirs")
        try await inSync(other.engine.sync())
        try await assertSame(one, other)
    }

    // MARK: - Edits after a merge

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

    // MARK: - Two Macs join the same versions

    /// Neither knows of the other, and both send the very same version. Nobody has to wait, and what is taken back afterwards stays so.
    func testMacsThatJoinTheSameSendOneVersion() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        let title = try XCTUnwrap(third.title()), caption = try XCTUnwrap(third.caption("segla"))
        try await one.title("From the studio")
        try await one.write("texts/arrival.md", "One, from the studio.\n\nTwo.\n\nThree.\n")
        try await other.caption("segla", "From the laptop")
        try await other.write("texts/arrival.md", "One.\n\nTwo.\n\nThree, from the laptop.\n")
        _ = try await add("segla", "from the studio", to: one)
        _ = try await add("shore", "from the laptop", to: other)
        try await fork(one, other)
        clock.wait(60)
        let thirdEngine = third.engine!, oneEngine = one.engine!, clock2 = clock
        let (mine, theirs) = try await together(one, { try await oneEngine.sync() }) {
            clock2.wait(7)
            return try await thirdEngine.sync()
        }
        try inSync(mine)
        try inSync(theirs)
        XCTAssertEqual(mine.pushed, theirs.pushed)
        XCTAssertEqual(mine.pushed.count, 1)
        try await assertSame(one, third)
        XCTAssertEqual(try one.text("texts/arrival.md"), "One, from the studio.\n\nTwo.\n\nThree, from the laptop.\n")

        try await third.title(title)
        try await third.caption("segla", caption)
        try await third.write("texts/arrival.md", "One.\n\nTwo.\n\nThree.\n")
        try await inSync(third.engine.sync())
        XCTAssertEqual(try third.title(), title)
        XCTAssertEqual(try third.caption("segla"), caption)
        XCTAssertEqual(try third.text("texts/arrival.md"), "One.\n\nTwo.\n\nThree.\n")
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
    }

    /// Of two conflicts they decide one differently. Only that one is open again: what one of them has deleted since is not in question, and does not come back.
    func testWhatIsDeletedAfterDifferentDecisions() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one), shore = try XCTUnwrap(third.json("photos.json")["shore"] as? NSDictionary)
        for (mac, name) in [(one, "Mine"), (other, "Theirs")] {
            try await mac.title(name)
            try await mac.caption("shore", name)
        }
        try await one.session.replaceResources { try Data("new\n".utf8).write(to: $0.appendingPathComponent("template/new.txt")) }
        try await fork(one, other)
        clock.wait(60)
        let (mine, theirs) = (try diverged(await one.engine.sync()), try diverged(await third.engine.sync()))
        let first = try side(of: "Mine", mine)
        // The same title, and the other caption.
        var second = try side(of: "Mine", theirs)
        for conflict in theirs.conflicts where conflict.kind == .photo { second.byID[ExactString(conflict.id)] = second.byID[ExactString(conflict.id)] == .local ? .remote : .local }
        let choices = second, oneEngine = one.engine!, thirdEngine = third.engine!
        let (again, _) = try await together(one, { try await oneEngine.resolve(mine.id, choices: first) }) { try await thirdEngine.resolve(theirs.id, choices: choices) }
        XCTAssertEqual(try diverged(again).conflicts.map(\.kind), [.photo])
        XCTAssertEqual(try third.caption("shore"), "Theirs")

        clock.wait(60)
        try await third.removeLastSpread()
        try await third.session.replaceResources { try FileManager.default.removeItem(at: $0.appendingPathComponent("template/new.txt")) }
        let rest = try diverged(await third.engine.sync())
        XCTAssertEqual(rest.conflicts.map(\.kind), [.photo], "\(rest.conflicts.map(\.label))")

        // What is in question is so, too, when it is gone on one side.
        let entry = NSMutableDictionary(dictionary: shore)
        entry["caption"] = nil
        try await third.edit(String(decoding: JSONSerialization.data(withJSONObject: ["photos": ["shore": entry]]), as: UTF8.self))
        let gone = try diverged(await third.engine.sync())
        XCTAssertEqual(gone.conflicts.map(\.kind), [.photo])
        try await inSync(third.engine.resolve(gone.id, choices: MergeChoices(defaultSide: .local)))
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.spreads().count, 1)
        XCTAssertNil(try one.caption("shore"))
        XCTAssertEqual(try one.title(), "Mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: one.folder.appendingPathComponent("template/new.txt").path))
    }

    /// Both have set a photo aside in the same spread, and decide something else, alike or not. Each photo is there once, and one that is taken back stays so.
    func testWhatBothSetAside() async throws {
        for alike in [true, false] {
            try await begin()
            let (one, other) = try await pair()
            for (mac, title, photo) in [(one, "Mine", "segla"), (other, "Theirs", "shore")] {
                try await mac.title(title)
                try await mac.changeSpread(0) { $0["displaced"] = [["from": "spread", "box": "hero", "state": ["photo": photo, "params": [String: Any]()] as [String: Any]] as [String: Any]] }
            }
            try await fork(one, other)
            clock.wait(60)
            let (mine, theirs) = (try diverged(await one.engine.sync()), try diverged(await other.engine.sync())), oneEngine = one.engine!, otherEngine = other.engine!
            let (outcome, _) = try await together(one, { try await oneEngine.resolve(mine.id, choices: MergeChoices(defaultSide: .local)) }) {
                try await otherEngine.resolve(theirs.id, choices: MergeChoices(defaultSide: alike ? .remote : .local))
            }
            XCTAssertEqual(try other.setAside().sorted(), ["segla", "shore"])
            if alike {
                try inSync(outcome)
                try await assertSame(one, other)
            } else {
                XCTAssertEqual(try diverged(outcome).conflicts.map(\.kind), [.bookField])
                try await one.changeSpread(0) { spread in spread["displaced"] = (spread["displaced"] as? [NSDictionary])?.filter { ($0["state"] as? NSDictionary)?["photo"] as? String != "segla" } }
                clock.wait(60)
                let rest = try diverged(await one.engine.sync())
                XCTAssertEqual(rest.conflicts.map(\.kind), [.bookField])
                try await inSync(one.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
                try await inSync(other.engine.sync())
                try await assertSame(one, other)
                XCTAssertEqual(try one.setAside(), ["shore"])
            }
        }
    }

    /// Decided differently it is a conflict again, whatever is edited after it.
    func testAConflictThatTwoMacsDecidedDifferently() async throws {
        let (one, other, third) = try await titles()
        let (mine, theirs) = (try diverged(await one.engine.sync()), try diverged(await third.engine.sync()))
        let (keepsMine, keepsTheirs) = (try side(of: "Mine", mine), try side(of: "Theirs", theirs))
        try await at(one, .before, "/snapshots/") { try await Self.inSync(third.engine.resolve(theirs.id, choices: keepsTheirs)) }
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
            try await inSync(third.engine.sync())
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
            try await at(one, .before, "/snapshots/") { try await Self.inSync(other.engine.start()) }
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

    // MARK: - What only looks like several versions
}
