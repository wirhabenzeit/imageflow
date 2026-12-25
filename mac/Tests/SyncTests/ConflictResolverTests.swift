import XCTest
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// Decisions about conflicts, from what the user chose to what both Macs have.
final class ConflictResolverTests: ScheduleTestCase {
    private var app: App!, other: Mac!, resolver: ConflictResolver!

    /// Two Macs whose books differ, of which one has the app.
    private func diverge(_ timing: SyncTiming = SyncTiming(), mine: (App) async throws -> Void = { try await $0.mac.title("Mine") },
                         theirs: (Mac) async throws -> Void = { try await $0.title("Theirs") }) async throws -> SyncDivergence {
        let (one, other) = try await pair()
        (app, self.other) = (app(one, nil, timing), other)
        try await app.open()
        await app.rest()
        resolver = ConflictResolver(app.scheduler, app.id)
        try await theirs(other)
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await mine(app)
        try await app.save()
        await pass(8, app)
        let divergence = await app.divergence
        return try XCTUnwrap(divergence)
    }
    private func assertBothHave(_ title: String, line: UInt = #line) async throws {
        try await inSync(other.engine.sync())
        XCTAssertEqual(try app.mac.title(), title, line: line)
        try await assertSame(app.mac, other, line: line)
    }

    // MARK: Choosing

    func testEachConflictIsChosenBySide() async throws {
        let divergence = try await diverge(mine: { try await $0.mac.title("Mine"); try await $0.mac.caption("segla", "Mine") },
                                           theirs: { try await $0.title("Theirs"); try await $0.caption("segla", "Theirs") })
        var choices = ConflictChoices(divergence)
        XCTAssertEqual(choices.sides, Dictionary(uniqueKeysWithValues: divergence.conflicts.map { ($0.id, $0.winner) }))
        choices.choose(.local)
        XCTAssertEqual(choices.everywhere, .local)
        let caption = try XCTUnwrap(divergence.conflicts.first { $0.kind == .photo })
        XCTAssertEqual(caption.badge, "Photo")
        choices.choose(.remote, for: caption.id)
        XCTAssertNil(choices.everywhere)
        guard case .inSync(let copies) = await resolver.answer(.merge(choices), to: divergence) else { return XCTFail("not in sync") }
        XCTAssertEqual(copies, [])
        XCTAssertEqual(try app.mac.caption("segla"), "Theirs")
        try await assertBothHave("Mine")
        let isPending = await resolver.isPending
        XCTAssertFalse(isPending)
    }

    /// A default alone would keep the spread, whichever side it names.
    func testOneSideForAllDeletesWhatThatSideDeleted() async throws {
        for side in [MergeSide.local, .remote] {
            try await begin()
            let divergence = try await diverge(mine: { try await $0.mac.changeSpread(1) { $0["params"] = ["heading": "Mine"] } }, theirs: { try await $0.removeLastSpread() })
            XCTAssertTrue(divergence.conflicts.contains { $0.kind == .spreadDeleteEdit })
            guard case .inSync = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: side)), to: divergence) else { return XCTFail("not in sync") }
            XCTAssertEqual(try app.mac.spreads().count, side == .remote ? 1 : 2, side.rawValue)
            try await inSync(other.engine.sync())
            try await assertSame(app.mac, other)
        }
    }

    // MARK: What waits

    private var impatient: SyncTiming {
        var timing = SyncTiming()
        timing.heldBack = 0
        return timing
    }

    func testADecisionOutlivesASyncThatIsHeldBack() async throws {
        let divergence = try await diverge(impatient), typing = try app.mac.session.beginEdit()
        guard case .waitsForUser = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: .remote)), to: divergence) else { return XCTFail("not held back") }
        await app.rest()
        var isPending = await resolver.isPending, end = await resolver.goOn(userIsDone: false)
        XCTAssertTrue(isPending)
        XCTAssertNil(end)
        XCTAssertEqual(try app.mac.title(), "Mine")
        // What is edited beside it takes nothing from the decision.
        try await app.mac.caption("segla", "Written meanwhile")
        try await app.save()
        await pass(8, app)
        let now = await app.divergence
        XCTAssertNotEqual(now?.id, divergence.id)
        typing.end()
        end = await resolver.goOn(userIsDone: true)
        guard case .inSync? = end else { return XCTFail("\(String(describing: end))") }
        isPending = await resolver.isPending
        XCTAssertFalse(isPending)
        XCTAssertEqual(try app.mac.caption("segla"), "Written meanwhile")
        try await assertBothHave("Theirs")
    }

    /// The user edited just what the decision is about: they are asked again, with their other choices.
    func testADecisionIsNotAppliedToSomethingElse() async throws {
        let divergence = try await diverge(impatient), typing = try app.mac.session.beginEdit(), choices = ConflictChoices(divergence, everywhere: .remote)
        guard case .waitsForUser = await resolver.answer(.merge(choices), to: divergence) else { return XCTFail("not held back") }
        await app.rest()
        try await app.title("Mine, again")
        await pass(8, app)
        typing.end()
        guard case .asks(let now, _)? = await resolver.goOn(userIsDone: true) else { return XCTFail("not asked") }
        XCTAssertFalse(choices.decides(now))
        XCTAssertEqual(try app.mac.title(), "Mine, again")
        let carried = choices.carried(to: now)
        XCTAssertEqual(carried.sides, ConflictChoices(now).sides, "nothing of it was seen")
        XCTAssertTrue(ConflictWords(now, isNew: true).explanation.hasPrefix("The book has changed meanwhile"))
        guard case .inSync = await resolver.answer(.merge(ConflictChoices(now, everywhere: .local)), to: now) else { return XCTFail("not in sync") }
        try await assertBothHave("Mine, again")
    }

    /// “Edited on this Mac” is all that a conflict says of a spread: more edits of it look the same, and were not decided about.
    func testMoreEditsHereOfWhatWasDecidedAreAskedAbout() async throws {
        let divergence = try await diverge(impatient, mine: { try await $0.mac.changeSpread(1) { $0["params"] = ["heading": "Mine"] } }, theirs: { try await $0.removeLastSpread() })
        let typing = try app.mac.session.beginEdit()
        guard case .waitsForUser = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: .remote)), to: divergence) else { return XCTFail("not held back") }
        await app.rest()
        try await app.mac.changeSpread(1) { $0["params"] = ["heading": "Mine, and more"] }
        try await app.save()
        await pass(8, app)
        typing.end()
        let end = await resolver.goOn(userIsDone: true)
        XCTAssertEqual(try app.mac.spreads().count, 2, "the spread is still there")
        guard case .asks(let now, _)? = end else { return XCTFail("\(String(describing: end))") }
        XCTAssertEqual(now.conflicts.map(\.localSummary), divergence.conflicts.map(\.localSummary))
        XCTAssertFalse(ConflictChoices(divergence).decides(now))
    }
    /// The same for the other side: what another Mac sent after the user chose this one's version was never seen.
    func testMoreEditsThereOfWhatWasDecidedAreAskedAbout() async throws {
        for isText in [true, false] {
            try await begin()
            let divergence = try await diverge(mine: { if isText { try await $0.mac.write("texts/arrival.md", "Mine.\n\nTwo.\n\nThree.\n") } else { try await $0.mac.removeLastSpread() } },
                                               theirs: { if isText { try await $0.write("texts/arrival.md", "Theirs.\n\nTwo.\n\nThree.\n") } else { try await $0.changeSpread(1) { $0["params"] = ["heading": "Theirs"] } } })
            app.mac.store.step = { _, _ in throw SyncStoreError(.offline) }
            guard case .waitsForStorage = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: .local)), to: divergence) else { return XCTFail("no failure") }
            await app.rest()
            if isText { try await other.write("texts/arrival.md", "Theirs, and more.\n\nTwo.\n\nThree.\n") } else { try await other.changeSpread(1) { $0["params"] = ["heading": "Theirs, and more"] } }
            try await inSync(other.engine.sync())
            clock.wait(1)
            app.mac.store.step = { _, _ in }
            await app.scheduler.syncNow(app.id)
            await eventually("found again") { await self.app.divergence.map { $0.id != divergence.id } == true }
            await app.rest()
            let end = await resolver.goOn(userIsDone: true)
            guard case .asks? = end else { return XCTFail("\(isText): \(String(describing: end))") }
        }
    }

    private func texts(_ paths: [String: String]) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: ["project": ["texts": paths]]), as: UTF8.self) }
    private var others: [String: String] { ["notebook": "texts/notebook.md", "return": "texts/return.md"] }
    private func edit(_ mac: Mac, _ words: String, in path: String = "texts/arrival.md") async throws { try await mac.write(path, words + "\n\nTwo.\n\nThree.\n") }
    private func place(text: String, in spread: Int, of mac: Mac) async throws { try await mac.changeSpread(spread) { $0["boxes"] = ["hero": ["text": text, "params": [:] as [String: Any]] as [String: Any]] } }
    /// The user goes on at work, with a decision that then waits, and is asked again when they have finished.
    private func assertAsksAfter(_ choices: ConflictChoices, line: UInt = #line, _ work: () async throws -> Void) async throws -> SyncDivergence {
        let typing = try app.mac.session.beginEdit(), end = await resolver.answer(.merge(choices), to: choices.divergence)
        guard case .waitsForUser = end else { XCTFail("not held back: \(end)", line: line); return choices.divergence }
        await app.rest()
        try await work()
        try await app.save()
        await pass(8, app)
        typing.end()
        let next = await resolver.goOn(userIsDone: true)
        guard case .asks(let now, _)? = next else {
            XCTFail("\(String(describing: next))", line: line)
            return choices.divergence
        }
        return now
    }

    /// The conflict is about whether the book has the text. What is in it goes, too, and is in no summary.
    func testATextThatIsWrittenOnIsNotDeletedByAnOldDecision() async throws {
        let divergence = try await diverge(impatient, mine: { try await self.place(text: "arrival", in: 1, of: $0.mac) }, theirs: { try await $0.edit(self.texts(self.others)) })
        XCTAssertEqual(divergence.conflicts.map(\.id), ["text-ref:texts/arrival/referenced"])
        XCTAssertTrue(divergence.suggestsCopy)
        let now = try await assertAsksAfter(ConflictChoices(divergence, everywhere: .remote)) { try await self.edit(self.app.mac, "Written on.") }
        XCTAssertTrue(try app.mac.text("texts/arrival.md").hasPrefix("Written on."))
        XCTAssertEqual(now.conflicts.map(\.id), divergence.conflicts.map(\.id))
    }
    /// Both gave the text another file.
    func testATextWithTwoSourcesIsNotDroppedByAnOldDecision() async throws {
        func move(_ mac: Mac, to path: String) async throws {
            let project = ["texts": self.others.merging(["arrival": path]) { $1 }], change: [String: Any] = ["project": project, "texts": [path: "From \(path)\n"]]
            try await mac.edit(String(decoding: JSONSerialization.data(withJSONObject: change), as: UTF8.self))
        }
        let divergence = try await diverge(impatient, mine: { try await move($0.mac, to: "texts/mine.md") }, theirs: { try await move($0, to: "texts/theirs.md") })
        XCTAssertEqual(divergence.conflicts.map(\.id), ["text-ref:texts/arrival"])
        XCTAssertTrue(divergence.suggestsCopy)
        _ = try await assertAsksAfter(ConflictChoices(divergence, everywhere: .remote)) { try await self.edit(self.app.mac, "Written on.", in: "texts/mine.md") }
        XCTAssertTrue(try app.mac.text("texts/mine.md").hasPrefix("Written on."))
    }
    /// That the text is gone on the other Mac is only a question once its box is to stay. What is answered then holds for what was seen then.
    func testADecisionThatFollowsFromAnotherIsCheckedToo() async throws {
        for isText in [true, false] {
            try await begin()
            let first = try await diverge(impatient, mine: { try await self.place(text: "arrival", in: 0, of: $0.mac) }, theirs: {
                try await $0.changeSpread(0) { $0["boxes"] = ["hero": ["photo": "peaks", "params": [:] as [String: Any]] as [String: Any]] }
                try await $0.edit(self.texts(self.others))
            })
            XCTAssertFalse(first.conflicts.contains { $0.path.last == "referenced" })
            guard case .asks(let both, _) = await resolver.answer(.merge(ConflictChoices(first, everywhere: .local)), to: first) else { return XCTFail("not asked") }
            let gone = try XCTUnwrap(both.conflicts.first { $0.path.last == "referenced" })
            var choices = ConflictChoices(both, everywhere: .local)
            choices.choose(.remote, for: gone.id)
            // The text itself; or the rest of the book, which only the second question is about.
            let now = try await assertAsksAfter(choices) { if isText { try await self.edit(self.app.mac, "Written on.") } else { try await self.app.mac.title("Another") } }
            XCTAssertNotNil(try? app.mac.text("texts/arrival.md"), "\(isText)")
            if !isText { XCTAssertTrue(now.conflicts.contains { $0.id == gone.id }, "found as it was merged") }
            // Answered anew, it is done: also with an answer to something that another answer takes out of question.
            guard case .inSync = await resolver.answer(.merge(ConflictChoices(now, everywhere: .remote)), to: now) else { return XCTFail("not in sync") }
            try await inSync(other.engine.sync())
            try await assertSame(app.mac, other)
        }
    }

    func testADecisionWaitsForTheStorage() async throws {
        let divergence = try await diverge()
        app.mac.store.step = { _, _ in throw SyncStoreError(.offline) }
        guard case .waitsForStorage = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: .local)), to: divergence) else { return XCTFail("no failure") }
        await app.rest()
        // The state is what it was, or that there is no network: neither is a reason to try again.
        var end = await resolver.goOn(userIsDone: true)
        XCTAssertNil(end)
        app.mac.store.step = { _, _ in }
        await app.scheduler.syncNow(app.id)
        await eventually("found again") { await self.app.divergence != nil }
        await app.rest()
        end = await resolver.goOn(userIsDone: true)
        guard case .inSync? = end else { return XCTFail("\(String(describing: end))") }
        try await assertBothHave("Mine")
    }

    // MARK: Keeping both

    func testKeepingBoth() async throws {
        let divergence = try await diverge()
        guard case .inSync(let copies) = await resolver.answer(.keepBoth(goingOnWith: nil), to: divergence) else { return XCTFail("not in sync") }
        XCTAssertEqual(copies, try self.copies(app.mac))
        XCTAssertEqual(try app.mac.title(in: copies[0]), "Mine")
        try await assertBothHave("Theirs")
    }

    /// The copy is made before the version waits: it is told of, and is not made twice.
    func testKeepingBothOutlivesASyncThatIsHeldBack() async throws {
        let divergence = try await diverge(impatient), typing = try app.mac.session.beginEdit()
        guard case .waitsForUser = await resolver.answer(.keepBoth(goingOnWith: nil), to: divergence) else { return XCTFail("not held back") }
        await app.rest()
        let made = try copies(app.mac), status = await app.status
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(status.conflictCopies, made)
        XCTAssertTrue(try XCTUnwrap(SyncWords(status, syncs: true, place: "Shared")).detail.contains(made[0].lastPathComponent))
        XCTAssertEqual(try app.mac.title(), "Mine")
        typing.end()
        let end = await resolver.goOn(userIsDone: true)
        guard case .inSync(let copies)? = end else { return XCTFail("\(String(describing: end))") }
        XCTAssertEqual(copies, made)
        XCTAssertEqual(try self.copies(app.mac), made)
        try await assertBothHave("Theirs")
    }

    /// The network goes right after the book has become the other version: that was the decision, and what the user does then is not part of it.
    func testKeepingBothIsDoneOnceTheBookIsTheOtherVersion() async throws {
        let divergence = try await diverge(), mac = app.mac
        mac.store.step = { _, _ in if (try? mac.title()) == "Theirs" { throw SyncStoreError(.offline) } }
        guard case .tookIn(let kept, _) = await resolver.answer(.keepBoth(goingOnWith: nil), to: divergence) else { return XCTFail("not taken in") }
        XCTAssertEqual(kept.count, 1)
        await app.rest()
        XCTAssertEqual(try mac.title(), "Theirs")
        let made = try copies(mac), isPending = await resolver.isPending
        XCTAssertEqual(made.count, 1)
        XCTAssertFalse(isPending)
        try await app.title("Mine, later")
        try await other.title("Theirs, later")
        try await inSync(other.engine.sync())
        clock.wait(1)
        mac.store.step = { _, _ in }
        await app.scheduler.syncNow(app.id)
        await eventually("found") { await self.app.divergence != nil }
        await app.rest()
        let end = await resolver.goOn(userIsDone: true)
        XCTAssertNil(end)
        XCTAssertEqual(try mac.title(), "Mine, later")
        XCTAssertEqual(try copies(mac), made)
    }

    /// With two versions of other Macs this one's makes room for the one that is chosen, and what that and the other differ in is the next question.
    func testKeepingBothLeavesTheOtherVersionsToDecide() async throws {
        let (one, other) = try await pair(), third = try await second("Third", of: one)
        clock.wait(1)
        try await other.title("Theirs")
        try await third.title("Third")
        try await fork(third, other)
        (app, self.other) = (app(one), other)
        try await one.title("Mine")
        try await one.session.save()
        try await app.open()
        await app.rest()
        resolver = ConflictResolver(app.scheduler, app.id)
        let found = await app.divergence, divergence = try XCTUnwrap(found), words = ConflictWords(divergence)
        XCTAssertEqual(words.versions.map(\.id), divergence.versions.reversed().map(\.id))
        XCTAssertTrue(words.versions.allSatisfy { $0.text.contains("synced") })

        guard case .asks(let same, _) = await resolver.answer(.keepBoth(goingOnWith: "gone"), to: divergence) else { return XCTFail("a version that is not there") }
        XCTAssertEqual(same.id, divergence.id)
        let chosen = try XCTUnwrap(divergence.versions.first { $0.title == "Theirs" })
        guard case .asks(let next, let copies) = await resolver.answer(.keepBoth(goingOnWith: chosen.id), to: divergence) else { return XCTFail("nothing left to decide") }
        XCTAssertEqual(copies.count, 1)
        XCTAssertEqual(try one.title(in: copies[0]), "Mine")
        XCTAssertEqual(try one.title(), "Theirs")
        XCTAssertNotEqual(next.id, divergence.id)
        guard case .inSync = await resolver.answer(.merge(ConflictChoices(next, everywhere: .local)), to: next) else { return XCTFail("not in sync") }
        try await assertBothHave("Theirs")
    }

    func testAClosedBookIsNotDecided() async throws {
        let divergence = try await diverge()
        await app.close()
        guard case .over = await resolver.answer(.keepBoth(goingOnWith: nil), to: divergence) else { return XCTFail("decided") }
        let isPending = await resolver.isPending
        XCTAssertFalse(isPending)
        XCTAssertEqual(try app.mac.title(), "Mine")
    }
}
