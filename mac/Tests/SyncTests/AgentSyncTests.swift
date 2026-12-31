import XCTest
@testable import ImageFlowAgentTools
@testable import ImageFlowAgents
@testable import ImageFlowBook
@testable import ImageFlowBookCore
@testable import ImageFlowSync
@testable import ImageFlowSyncSchedule
@testable import ImageFlowSyncSetup

/// What agents are told of a book's sync, and how they decide its conflicts, over a sync folder.
final class AgentSyncTests: ScheduleTestCase {
    private var app: App!, other: Mac!, resolver: ConflictResolver!, tool: AgentSync!
    private let agent = AgentCaller(name: "Agent", session: "one"), second = AgentCaller(name: "Another", session: "two")

    /// How often a call has asked how sync is set up; and with which of these the call is cancelled.
    private let facts = Locked(0), cancels = Locked<Int?>(nil)
    /// What the window is told.
    private let decisions = Locked<[ConflictResolver.Decision]>([])

    private var impatient: SyncTiming {
        var timing = SyncTiming()
        timing.heldBack = 0
        return timing
    }
    /// Two Macs with one book, of which one has the app.
    private func start(_ timing: SyncTiming = SyncTiming()) async throws {
        store = FolderStore(root: work.appendingPathComponent("Shared", isDirectory: true))
        let (one, two) = try await pair()
        (app, other) = (app(one, nil, timing), two)
        try await app.open()
        await app.rest()
        resolver = ConflictResolver(app.scheduler, app.id)
        tool = AgentSync("the book", app.mac.session, BookSyncAccess(app.scheduler, app.id, resolver) { [facts, cancels] in
            let count = facts.change { $0 += 1; return $0 }
            if count == cancels.value { withUnsafeCurrentTask { $0?.cancel() } }
            return .init(place: "Shared", syncs: true, isAutomatic: true)
        } tookIn: { [decisions] decision in decisions.change { $0.append(decision) } }) { $0.contents }
    }
    private func diverge(_ timing: SyncTiming = SyncTiming(), mine: (Mac) async throws -> Void = { try await $0.title("Mine") }, theirs: (Mac) async throws -> Void = { try await $0.title("Theirs") }) async throws {
        try await start(timing)
        try await theirs(other)
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await mine(app.mac)
        try await app.save()
    }
    private func resolve(_ side: AgentSyncSide = .remote, _ choices: AgentMap<AgentSyncSide>? = nil, copy: Bool? = nil, dryRun: Bool = false, by caller: AgentCaller? = nil) async throws -> ResolveSyncConflictsResult {
        try await tool.resolve(ResolveSyncConflictsArguments(project: "the book", defaultSide: side, dryRun: dryRun, choices: choices, keepBackup: copy), by: caller ?? agent)
    }
    private func assertRefused(_ code: String, line: UInt = #line, _ body: () async throws -> Any) async {
        do { XCTFail("not refused: \(try await body())", line: line) } catch let failure as AgentFailure { XCTAssertEqual(failure.code, code, failure.message, line: line) } catch { XCTFail("\(error)", line: line) }
    }
    private func assertBothHave(_ title: String, line: UInt = #line) async throws {
        try await inSync(other.engine.sync())
        XCTAssertEqual(try app.mac.title(), title, line: line)
        try await assertSame(app.mac, other, line: line)
    }
    /// As `list_books` does it.
    private func told(_ caller: AgentCaller) async -> AgentValue? {
        guard let state = await tool.state() else { return nil }
        await tool.wasShown(state, to: caller)
        return state.value
    }
    private func field(_ name: String, of value: AgentValue?) -> Value? { value?.value.record?[ExactString(name)] }
    private func state() async -> String? { field("state", of: await told(agent))?.text?.text }

    private func plain(_ value: AgentValue) throws -> NSDictionary {
        let fields = NSMutableDictionary(dictionary: try object(Data(JSONText.compact(value.value))))
        if let copy = fields["conflictCopy"] as? String, let notice = fields["notice"] as? String { (fields["notice"], fields["conflictCopy"]) = (notice.replacingOccurrences(of: copy, with: "COPY"), true) }
        for name in ["pulled", "remoteDate"] where fields[name] != nil { fields[name] = true }
        if let pushed = fields["pushed"] as? [String] { fields["pushed"] = pushed.count }
        // Electron leaves it out where it is null, as here for the test.
        fields.removeObjects(forKeys: ["revision", "sync", "history"])
        return fields
    }
    private func answer(_ arguments: NSDictionary) async throws -> NSDictionary {
        var all = arguments as! [String: Any]
        all["project"] = "the book"
        if all["defaultSide"] == nil { all["defaultSide"] = "remote" }
        if all["dryRun"] == nil { all["dryRun"] = false }
        let asked = try AgentValue(Value(XCTUnwrap(JSONParser.parse(JSONSerialization.data(withJSONObject: all))))).decoded(as: ResolveSyncConflictsArguments.self)
        do {
            let result = try await tool.resolve(asked, by: agent)
            return try plain(AgentValue(encoding: result))
        } catch let failure as AgentFailure { return ["error": try object(Data(JSONText.compact(failure.error)))] }
    }

    // MARK: What a decision is about

    /// The contract names a conflict by its place. What was shown there is what the decision is about.
    /// Electron's words, and the conflicts with them, which the agent then knows.
    func testAWriteToABookThatDiffersOnTwoMacsSaysSo() async throws {
        try await start()
        let quiet = await tool.noticeForWrite()
        XCTAssertNil(quiet)
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await app.mac.title("Mine")
        try await app.save()
        await eventually("the conflict is known") { await self.pass(10, self.app); return await self.state() == "diverged" }
        let said = await tool.noticeForWrite(), notice = try XCTUnwrap(said)
        XCTAssertTrue(notice.hasPrefix("This book has conflicting edits on two Macs, so it does not sync by itself. Call resolve_sync_conflicts"), notice)
        let written = AgentValue(.record(AgentFailure.record([("state", .text("ready"))]))), failed = AgentValue(.record(AgentFailure.record([("state", .text("error"))])))
        let untold = await tool.told(notice, in: failed, to: agent)
        XCTAssertNil(field("sync", of: untold))
        let answer = await tool.told(notice, in: written, to: agent), sync = field("sync", of: answer)?.record
        XCTAssertEqual(sync?["notice"]?.text?.text, notice)
        XCTAssertEqual(sync?["state"]?.text?.text, "diverged")
        let decided = try await resolve(.local)
        XCTAssertEqual(decided.action, .merged)
    }

    /// A header with a placeholder has a conflict for each field, and the ID of the whole text is none of them: an agent that gives it is told, and no side wins.
    func testAChoiceForNoConflictIsRefused() async throws {
        let path = "texts/arrival.md", whole = "text-content:content/" + path
        func text(_ created: String, _ title: String) -> String { "---\ncreated: \(created)\ntitle: \(title)\n---\nOne.\n" }
        try await diverge(mine: { try await $0.write(path, text("{{date}}", "Mine")) }, theirs: { try await $0.write(path, text("2026-01-01", "Theirs")) })
        let shown = try await resolve(dryRun: true)
        XCTAssertEqual(shown.conflicts.map(\.id), [whole + "/created", whole + "/title"])
        await assertRefused("INVALID_TOOL_ARGUMENTS") { try await self.resolve(.remote, [whole: .local]) }
        XCTAssertEqual(try app.mac.text(path), text("{{date}}", "Mine"))
        let merged = try await resolve(.remote, [whole + "/title": .local])
        XCTAssertEqual(merged.action, .merged)
        XCTAssertEqual(try app.mac.text(path), text("2026-01-01", "Mine"))
    }

    func testADecisionIsRefusedOnceTheConflictIsAnother() async throws {
        try await diverge()
        let shown = try await resolve(dryRun: true)
        XCTAssertEqual(shown.conflicts.map(\.localSummary), ["“Mine”"])
        try await app.title("Mine, again")
        let refused = try await resolve(.remote, [shown.conflicts[0].id: .remote])
        XCTAssertEqual(refused.action, .diverged)
        XCTAssertEqual(refused.canMerge, true)
        XCTAssertEqual(refused.changed, false)
        XCTAssertEqual(refused.conflicts.map(\.localSummary), ["“Mine, again”"])
        XCTAssertTrue(refused.notice.hasPrefix("The book has changed on one of the Macs since you were shown its conflicts"))
        XCTAssertEqual(try app.mac.title(), "Mine, again")
        // It has been shown that now. An edit elsewhere takes nothing from the decision.
        try await app.mac.caption("segla", "Written meanwhile")
        try await app.save()
        let merged = try await resolve(.remote)
        XCTAssertEqual(merged.action, .merged)
        XCTAssertEqual(try app.mac.caption("segla"), "Written meanwhile")
        try await assertBothHave("Theirs")
        // The merged version was saved, which is no edit that is still to be sent.
        let after = await state()
        XCTAssertEqual(after, "in-sync")
    }
    /// The same from the other side, and where the summaries do not tell the difference.
    func testMoreEditsOfTheOtherMacAreNotDecidedUnseen() async throws {
        try await diverge(mine: { try await $0.removeLastSpread() }, theirs: { try await $0.changeSpread(1) { $0["params"] = ["heading": "Theirs"] } })
        let shown = try await resolve(dryRun: true)
        try await other.changeSpread(1) { $0["params"] = ["heading": "Theirs, and more"] }
        try await inSync(other.engine.sync())
        let refused = try await resolve(.local)
        XCTAssertEqual(refused.action, .diverged)
        XCTAssertEqual(refused.conflicts.map(\.remoteSummary), shown.conflicts.map(\.remoteSummary))
        let merged = try await resolve(.local)
        XCTAssertEqual(merged.action, .merged)
        XCTAssertEqual(try app.mac.spreads().count, 1)
    }

    // MARK: The user goes first

    func testADecisionWaitsUntilTheUserHasFinished() async throws {
        try await diverge(impatient)
        _ = try await resolve(dryRun: true)
        let typing = try app.mac.session.beginEdit(), result = try await resolve(.remote)
        XCTAssertEqual(result.action, .deferred)
        XCTAssertEqual(result.changed, false)
        XCTAssertEqual(try app.mac.title(), "Mine")
        await app.rest()
        let waiting = await told(agent)
        XCTAssertEqual(field("state", of: waiting)?.text?.text, "diverged")
        XCTAssertTrue(field("detail", of: waiting)?.text?.text.hasSuffix("A choice was made, and is carried out as soon as it can be.") == true)
        typing.end()
        let ended = await resolver.goOnWithDecision(userIsDone: true)
        XCTAssertEqual(ended?.by, .agent)
        XCTAssertEqual(ended?.decision.words, "An agent has resolved the conflicts of this book.")
        XCTAssertEqual(decisions.value.count, 0, "it was not in the book when the call ended")
        guard case .inSync? = ended?.decision.end else { return XCTFail("\(String(describing: ended))") }
        try await assertBothHave("Theirs")
    }
    func testNoAgentDecidesWhileTheUserDoes() async throws {
        try await diverge(impatient)
        _ = try await resolve(dryRun: true)
        var mayAsk = await resolver.userChooses()
        XCTAssertTrue(mayAsk)
        await assertRefused("EDIT_IN_PROGRESS") { try await self.resolve(.remote) }
        // Looking is no decision.
        let looked = try await resolve(dryRun: true)
        XCTAssertEqual(looked.conflicts.count, 1)
        // What the user has chosen, and what waits until they have finished, is not replaced either.
        let found = await app.divergence, divergence = try XCTUnwrap(found), typing = try app.mac.session.beginEdit()
        guard case .waitsForUser = await resolver.answer(.merge(ConflictChoices(divergence, everywhere: .local)), to: divergence) else { return XCTFail("not held back") }
        await assertRefused("EDIT_IN_PROGRESS") { try await self.resolve(.remote) }
        typing.end()
        await app.rest()
        guard case .inSync? = await resolver.goOn(userIsDone: true) else { return XCTFail("not in sync") }
        try await assertBothHave("Mine")
        mayAsk = await resolver.userChooses()
        XCTAssertTrue(mayAsk)
        await resolver.userChoseNothing()
        let nothing = try await resolve(.remote)
        XCTAssertEqual(nothing.action, .inSync)
    }
    func testADecisionWaitsForTheStorage() async throws {
        try await diverge()
        _ = try await resolve(dryRun: true)
        // The look succeeds, and what follows does not.
        app.mac.store.step = { [resolver] _, _ in if await resolver!.isPending { throw SyncStoreError(.offline) } }
        let result = try await resolve(.remote)
        XCTAssertEqual(result.action, .deferred, result.notice)
        app.mac.store.step = { _, _ in }
        await app.rest()
        await app.scheduler.syncNow(app.id)
        await eventually("found again") {
            let status = await self.app.status, divergence = await self.app.divergence
            return !status.isSyncing && divergence != nil
        }
        await app.rest()
        guard case .inSync? = await resolver.goOn(userIsDone: true) else { return XCTFail("not in sync") }
        try await assertBothHave("Theirs")
    }

    // MARK: Looking

    func testALookChangesNothing() async throws {
        try await diverge(mine: { try await $0.caption("segla", "Mine") })
        let sent = try await commits().count, before = try app.mac.json("project.json")
        let look = try await resolve(dryRun: true)
        XCTAssertEqual(look.canMerge, true)
        XCTAssertEqual(look.conflicts, [])
        XCTAssertNil(look.changed)
        let after = try await commits().count
        XCTAssertEqual(after, sent)
        XCTAssertEqual(try app.mac.json("project.json"), before)
    }
    /// Only the user picks one of several versions, as in the Electron app.
    func testSeveralVersionsThatCannotBeMergedAreTheUsersToDecide() async throws {
        let (one, two) = try await pair(), third = try await second("Third", of: one)
        clock.wait(1)
        try await two.title("Theirs")
        try await third.title("Third")
        try await fork(third, two)
        try await one.edit(#"{"project": {"template.id": "other"}}"#)
        try await one.session.save()
        app = app(one)
        try await app.open()
        await app.rest()
        resolver = ConflictResolver(app.scheduler, app.id)
        tool = AgentSync("the book", one.session, BookSyncAccess(app.scheduler, app.id, resolver) { .init(place: "Shared", syncs: true, isAutomatic: true) } tookIn: { _ in }) { $0.contents }
        _ = try await resolve(dryRun: true)
        let result = try await resolve()
        XCTAssertEqual(result.action, .diverged)
        XCTAssertEqual(result.changed, false)
        XCTAssertTrue(result.notice.contains("The remote has 2 competing versions. Ask the user"), result.notice)
        XCTAssertEqual(try copies(one), [])
    }

    // MARK: What a look knows

    func testAnEditDuringASyncIsStillToBeSent() async throws {
        try await start()
        let gate = hold(app.mac, "/snapshots/")
        try await app.title("First")
        time.advance(8)
        await eventually("the version is being sent") { gate.count > 0 }
        try await app.title("Second")
        gate.open()
        await app.rest()
        let name = await state()
        XCTAssertEqual(name, "to-send")
        await eventually("the window says so, too") { await self.app.status.hasEdits }
        await pass(8, app)
        let after = await state()
        XCTAssertEqual(after, "in-sync")
        try await assertBothHave("Second")
    }

    // MARK: What was shown when

    // MARK: What is replaced

    func testNoTextOfThisMacGoesWithoutACopy() async throws {
        let mine: (Mac) async throws -> Void = { try await $0.write("texts/arrival.md", "Mine.\n") }, theirs: (Mac) async throws -> Void = { try await $0.write("texts/arrival.md", "Theirs.\n") }
        try await diverge(mine: mine, theirs: theirs)
        _ = try await resolve(dryRun: true)
        let merged = try await resolve(.remote, copy: false)
        XCTAssertEqual(merged.action, .merged)
        let copy = try XCTUnwrap(merged.conflictCopy)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: copy).appendingPathComponent("texts/arrival.md"), encoding: .utf8), "Mine.\n")
        XCTAssertTrue(merged.notice.contains("keepBackup"), merged.notice)
        XCTAssertEqual(try app.mac.text("texts/arrival.md"), "Theirs.\n")
        // With this Mac's text nothing goes.
        try await begin()
        try await diverge(mine: mine, theirs: theirs)
        _ = try await resolve(dryRun: true)
        let kept = try await resolve(.local, copy: false)
        XCTAssertNil(kept.conflictCopy)
        XCTAssertEqual(try copies(app.mac), [])
    }

    // MARK: How it stands

    func testTheStateThroughOneSync() async throws {
        try await start()
        var now = await told(agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "in-sync")
        XCTAssertEqual(field("automatic", of: now), .bool(true))
        XCTAssertNotNil(field("checked", of: now))
        XCTAssertNil(field("lastPush", of: now))
        try await app.title("Mine")
        await eventually("the edit is known") { await self.state() == "to-send" }
        await pass(8, app)
        now = await told(agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "in-sync")
        XCTAssertNotNil(field("lastPush", of: now))
        XCTAssertNil(field("lastPull", of: now))
        try await inSync(other.engine.sync())
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        await pass(60, app)
        now = await told(agent)
        XCTAssertNotNil(field("lastPull", of: now))
        try await other.title("Theirs, again")
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await app.title("Mine, again")
        await pass(60, app)
        now = await told(agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "diverged")
        XCTAssertTrue(field("detail", of: now)?.text?.text.hasPrefix("Conflicting edits: Book title") == true)
        let conflicts = field("conflicts", of: now)?.list ?? []
        XCTAssertEqual(conflicts.count, 1)
        let first = try XCTUnwrap(conflicts.first?.record)
        XCTAssertEqual(first.entries.map(\.key.text).sorted(), ["id", "kind", "label", "localSummary", "location", "remoteSummary", "winner"])
    }
    func testABookThatWasDeletedElsewhere() async throws {
        try await start()
        try await other.engine.deleteFromRemote()
        let look = try await resolve(dryRun: true)
        XCTAssertEqual(look.canMerge, false)
        XCTAssertEqual(look.notice, "This book was deleted from sync on another Mac.")
        await assertRefused("BOOK_DELETED") { try await self.resolve() }
        XCTAssertEqual(try app.mac.title(), "Along the coast")
    }
}
