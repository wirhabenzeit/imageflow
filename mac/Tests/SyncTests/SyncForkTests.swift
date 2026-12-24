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
        _ = try diverged(await one.engine.sync())
        XCTAssertEqual(try one.title(), "Mine")
        try await inSync(third.engine.resolve(rest.id, choices: MergeChoices(defaultSide: .local)))
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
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
                let kept = try await inSync(one.engine.keepBoth(divergence.id, goingOnWith: chosen))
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

    /// One is edited all the time, so their merges differ, and still there is one version after each round.
    func testVersionsDoNotPileUp() async throws {
        let (one, other) = try await pair()
        let third = try await second("Living room", of: one)
        try await one.title("From the studio")
        try await other.caption("segla", "From the laptop")
        try await fork(one, other)
        clock.wait(60)
        let otherEngine = other.engine!, thirdEngine = third.engine!
        for round in 0..<3 {
            try await third.caption("shore", "Edit \(round)")
            let (mine, theirs) = try await together(third, { try await thirdEngine.sync() }) { try await otherEngine.sync() }
            try inSync(mine)
            try inSync(theirs)
            let count = try await tips().count
            XCTAssertEqual(count, 1)
        }
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.caption("shore"), "Edit 2")
        XCTAssertEqual(try one.title(), "From the studio")
        XCTAssertEqual(try one.caption("segla"), "From the laptop")
    }

    /// Both are asked, and both decide the same. A spread that is deleted after that stays so.
    func testAConflictThatTwoMacsDecidedAlike() async throws {
        let (one, other, third) = try await titles()
        let (mine, theirs) = (try diverged(await one.engine.sync()), try diverged(await third.engine.sync()))
        let (first, second) = (try side(of: "Mine", mine), try side(of: "Mine", theirs)), oneEngine = one.engine!, thirdEngine = third.engine!
        // The network of one goes as soon as its version is sent.
        try await at(one, .before, "/snapshots/") { try await self.inSync(thirdEngine.resolve(theirs.id, choices: second)) }
        let isSent = Locked(false), step = one.store.step
        one.store.step = { moment, request in
            if isSent.value { throw SyncStoreError(.unavailable) }
            try await step(moment, request)
            if moment == .after, request.hasPrefix("put"), request.contains("/snapshots/") { isSent.change { $0 = true } }
        }
        _ = try? await oneEngine.resolve(mine.id, choices: first)
        XCTAssertTrue(isSent.value)
        one.store.step = { _, _ in }
        let count = try await tips().count
        XCTAssertEqual(count, 1)
        try await assertSpreadStaysDeleted(third)
        for mac in [one, other] { try await inSync(mac.engine.sync()) }
        try await assertSame(one, other, third)
        XCTAssertEqual(try one.title(), "Mine")
    }
    private func assertSpreadStaysDeleted(_ mac: Mac, line: UInt = #line) async throws {
        clock.wait(60)
        try await mac.removeLastSpread()
        XCTAssertEqual(try mac.spreads().count, 1, line: line)
        try await inSync(mac.engine.sync(), line: line)
        XCTAssertEqual(try mac.spreads().count, 1, line: line)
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

    /// Decided differently it is a conflict again, whatever is edited after it.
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
