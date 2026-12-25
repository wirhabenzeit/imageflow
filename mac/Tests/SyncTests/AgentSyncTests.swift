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
        tool = AgentSync("the book", app.mac.session, BookSyncAccess(app.scheduler, app.id, resolver) { .init(place: "Shared", syncs: true, isAutomatic: true) }) { $0.contents }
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
    private func field(_ name: String, of value: AgentValue?) -> Value? { value?.value.record?[ExactString(name)] }
    private func state() async -> String? { field("state", of: await tool.state(for: agent))?.text?.text }

    // MARK: Against the Electron app

    /// Fixtures/sync.json of the agent tools: what the Electron app's own code answers over a sync folder.
    private static func cases() throws -> [NSDictionary] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../AgentToolsTests/Fixtures/sync.json").standardizedFileURL
        return try XCTUnwrap(object(Data(contentsOf: file))["cases"] as? [NSDictionary])
    }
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
    func testAnswersAreThoseOfElectron() async throws {
        for one in try Self.cases() {
            let name = one["name"] as! String
            try await begin()
            let write = { (files: Any?) in { (mac: Mac) in
                guard let files = files as? [String: String], !files.isEmpty else { return }
                try await mac.edit(String(decoding: JSONSerialization.data(withJSONObject: ["texts": files]), as: UTF8.self))
                try await mac.session.save()
            } }
            try await start()
            try await write(one["theirs"])(other)
            try await inSync(other.engine.sync())
            clock.wait(1)
            try await write(one["mine"])(app.mac)
            let before = try (app.mac.json("project.json"), app.mac.json("photos.json"), app.mac.text("texts/arrival.md"))
            for step in one["answers"] as! [NSDictionary] {
                let expected = NSMutableDictionary(dictionary: step["answer"] as! NSDictionary), found = NSMutableDictionary(dictionary: try await answer(step["args"] as! NSDictionary))
                // The words for versions that cannot be merged are the app's own.
                if name.contains("cannot be merged"), expected["action"] as? String == "preview" { for answer in [expected, found] { answer["notice"] = nil } }
                // Electron says so of every merge. Here it is about the book on this Mac, which may already be what was decided.
                if found["action"] as? String == "merged", found["changed"] as? Bool == false {
                    let now = try (app.mac.json("project.json"), app.mac.json("photos.json"), app.mac.text("texts/arrival.md"))
                    XCTAssertTrue(now == before, name)
                    XCTAssertEqual(expected["changed"] as? Bool, true, name)
                    expected["changed"] = false
                }
                XCTAssertEqual(found, expected, "\(name): \(step["args"]!)")
                clock.wait(1)
            }
            let after = one["after"] as! NSDictionary
            XCTAssertEqual(try app.mac.json("project.json"), after["project"] as? NSDictionary, name)
            XCTAssertEqual(try app.mac.json("photos.json"), after["photos"] as? NSDictionary, name)
            XCTAssertEqual(try app.mac.text("texts/arrival.md"), after["arrival"] as? String, name)
        }
    }

    // MARK: What a decision is about

    /// The contract names a conflict by its place. What was shown there is what the decision is about.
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
        await eventually("the save is known") { await self.app.status.hasEdits }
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
    func testNobodyDecidesWhatTheyWereNotShown() async throws {
        try await diverge()
        let first = try await resolve(.remote)
        XCTAssertEqual(first.action, .diverged)
        XCTAssertEqual(first.conflicts.count, 1)
        XCTAssertEqual(try app.mac.title(), "Mine")
        // Another agent was not shown them. What a book's state says counts, too.
        let theirs = try await resolve(.remote, by: second)
        XCTAssertEqual(theirs.action, .diverged)
        _ = await tool.state(for: second)
        let merged = try await resolve(.remote, by: second)
        XCTAssertEqual(merged.action, .merged)
        try await assertBothHave("Theirs")
    }
    /// That the text is gone on the other Mac is only a question once its box is to stay.
    func testAConflictThatAChoiceRaisesIsAskedAbout() async throws {
        let texts = ["notebook": "texts/notebook.md", "return": "texts/return.md"]
        try await diverge(mine: { try await $0.changeSpread(0) { $0["boxes"] = ["hero": ["text": "arrival", "params": [:] as [String: Any]] as [String: Any]] } }, theirs: {
            try await $0.changeSpread(0) { $0["boxes"] = ["hero": ["photo": "peaks", "params": [:] as [String: Any]] as [String: Any]] }
            try await $0.edit(String(decoding: JSONSerialization.data(withJSONObject: ["project": ["texts": texts]]), as: UTF8.self))
        })
        let shown = try await resolve(dryRun: true)
        let asked = try await resolve(.local)
        XCTAssertEqual(asked.action, .diverged)
        XCTAssertGreaterThan(asked.conflicts.count, shown.conflicts.count)
        XCTAssertNotNil(try? app.mac.text("texts/arrival.md"))
        let merged = try await resolve(.local)
        XCTAssertEqual(merged.action, .merged, merged.notice)
        XCTAssertNotNil(try? app.mac.text("texts/arrival.md"))
        try await inSync(other.engine.sync())
        try await assertSame(app.mac, other)
    }
    /// Keep Both is about whole versions.
    func testKeepingBothIsRefusedOnceAVersionIsAnother() async throws {
        try await diverge(mine: { try await $0.edit(#"{"project": {"template.id": "other"}}"#) })
        let shown = try await resolve(dryRun: true)
        XCTAssertEqual(shown.canMerge, false)
        try await app.mac.caption("segla", "Written meanwhile")
        try await app.save()
        let refused = try await resolve()
        XCTAssertEqual(refused.action, .diverged)
        XCTAssertNil(refused.conflictCopy)
        XCTAssertEqual(try copies(app.mac), [])
        let kept = try await resolve()
        let copy = try XCTUnwrap(kept.conflictCopy)
        XCTAssertEqual(try app.mac.title(in: URL(fileURLWithPath: copy)), "Along the coast")
        XCTAssertEqual(kept.canMerge, false)
        XCTAssertNotNil(kept.pulled)
        try await assertBothHave("Theirs")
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
        let waiting = await tool.state(for: agent)
        XCTAssertEqual(field("state", of: waiting)?.text?.text, "diverged")
        XCTAssertTrue(field("detail", of: waiting)?.text?.text.hasSuffix("A choice was made, and is carried out as soon as it can be.") == true)
        typing.end()
        let ended = await resolver.goOnWithDecision(userIsDone: true)
        XCTAssertEqual(ended?.by, .agent)
        guard case .inSync? = ended?.end else { return XCTFail("\(String(describing: ended))") }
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
    /// The user opens the sheet while an agent's decision waits: that one is forgotten.
    func testTheUserDecidesInTheAgentsPlace() async throws {
        try await diverge(impatient)
        _ = try await resolve(dryRun: true)
        let typing = try app.mac.session.beginEdit(), result = try await resolve(.remote)
        XCTAssertEqual(result.action, .deferred)
        typing.end()
        let mayAsk = await resolver.userChooses(), ended = await resolver.goOn(userIsDone: true)
        XCTAssertTrue(mayAsk)
        XCTAssertNil(ended)
        XCTAssertEqual(try app.mac.title(), "Mine")
    }
    /// The sheet does not open while an agent's decision is carried out, and no second agent decides.
    func testTheUserIsNotAskedWhileAnAgentsDecisionIsCarriedOut() async throws {
        try await diverge()
        _ = try await resolve(dryRun: true)
        _ = try await resolve(dryRun: true, by: second)
        let gate = Gate(), resolver = resolver!
        // The look before the decision reads the remote, too.
        app.mac.store.step = { now, _ in if now == .before, await resolver.isPending { try await gate.pass() } }
        let work = Task { try await self.resolve(.remote, by: self.agent) }
        await eventually("the decision is under way") { gate.count > 0 }
        let mayAsk = await resolver.userChooses()
        XCTAssertFalse(mayAsk)
        await assertRefused("EDIT_IN_PROGRESS") { try await self.resolve(.local, by: self.second) }
        gate.open()
        let result = try await work.value
        XCTAssertEqual(result.action, .merged)
        try await assertBothHave("Theirs")
    }
    func testADecisionWaitsForTheStorage() async throws {
        try await diverge()
        _ = try await resolve(dryRun: true)
        // The look succeeds, and what follows does not.
        app.mac.store.step = { _, _ in if await self.resolver.isPending { throw SyncStoreError(.offline) } }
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
        tool = AgentSync("the book", one.session, BookSyncAccess(app.scheduler, app.id, resolver) { .init(place: "Shared", syncs: true, isAutomatic: true) }) { $0.contents }
        _ = try await resolve(dryRun: true)
        let result = try await resolve()
        XCTAssertEqual(result.action, .diverged)
        XCTAssertEqual(result.changed, false)
        XCTAssertTrue(result.notice.contains("The remote has 2 competing versions. Ask the user"), result.notice)
        XCTAssertEqual(try copies(one), [])
    }

    // MARK: How it stands

    func testTheStateThroughOneSync() async throws {
        try await start()
        var now = await tool.state(for: agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "in-sync")
        XCTAssertEqual(field("automatic", of: now), .bool(true))
        XCTAssertNotNil(field("checked", of: now))
        XCTAssertNil(field("lastPush", of: now))
        try await app.title("Mine")
        await eventually("the edit is known") { await self.state() == "to-send" }
        await pass(8, app)
        now = await tool.state(for: agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "in-sync")
        XCTAssertNotNil(field("lastPush", of: now))
        XCTAssertNil(field("lastPull", of: now))
        try await inSync(other.engine.sync())
        try await other.title("Theirs")
        try await inSync(other.engine.sync())
        await pass(60, app)
        now = await tool.state(for: agent)
        XCTAssertNotNil(field("lastPull", of: now))
        try await other.title("Theirs, again")
        try await inSync(other.engine.sync())
        clock.wait(1)
        try await app.title("Mine, again")
        await pass(60, app)
        now = await tool.state(for: agent)
        XCTAssertEqual(field("state", of: now)?.text?.text, "diverged")
        XCTAssertTrue(field("detail", of: now)?.text?.text.hasPrefix("Conflicting edits: Book title") == true)
        let conflicts = field("conflicts", of: now)?.list ?? []
        XCTAssertEqual(conflicts.count, 1)
        let first = try XCTUnwrap(conflicts.first?.record)
        XCTAssertEqual(first.entries.map(\.key.text).sorted(), ["id", "kind", "label", "localSummary", "location", "remoteSummary", "winner"])
    }
    /// Every state this app knows is one of the contract's, and a book that does not sync has none.
    func testEachStateHasAName() throws {
        let store = SyncStoreError(.full)
        let expected: [(BookSyncState, String?, Bool)] = [
            (.off(.neverStarted), nil, false), (.off(.stopped), nil, false), (.off(.otherRemote), nil, false), (.off(.otherAccount), nil, false),
            (.notYetKnown, "unknown", false), (.inSync, "in-sync", false), (BookSyncState(store), "to-send", true), (.waitingForUser, "to-fetch", true),
            (.remoteBehind, "arriving", false), (.stuck(.closed, repairs: []), "interrupted", true), (.templateMissing, "interrupted", true), (.needsUpdate, "needs-update", false),
            (.deleted(at: nil), "removed", false), (.unavailable(reason: "Away"), "unavailable", true), (.failed("Why"), "unavailable", true), (.waitingForNetwork, "unavailable", true),
            (.signInNeeded, "unavailable", true),
        ]
        let facts = BookSyncAccess.Facts(place: "Shared", syncs: true, isAutomatic: false)
        for (state, name, hasDetail) in expected {
            let found = AgentSyncState(BookSyncStatus(state), facts, decisionWaits: false)
            XCTAssertEqual(found?.name.rawValue, name, "\(state)")
            XCTAssertEqual(found?.detail != nil, hasDetail, "\(state)")
        }
        var status = BookSyncStatus(.inSync)
        status.isSyncing = true
        XCTAssertEqual(AgentSyncState(status, facts, decisionWaits: false)?.name, .syncing)
        XCTAssertNil(AgentSyncState(BookSyncStatus(.unavailable(reason: "Away")), .init(place: "Shared", syncs: false, isAutomatic: true), decisionWaits: false))
        XCTAssertNil(AgentSyncState(BookSyncStatus(.inSync), .init(place: nil, syncs: true, isAutomatic: true), decisionWaits: false))
    }
    func testWhatKeepsABookFromSyncingIsSaid() async throws {
        try await start()
        try await app.scheduler.turnOff(app.id, on: app.scheduler.asked)
        await assertRefused("SYNC_NOT_CONFIGURED") { try await self.resolve(dryRun: true) }
        let none = await tool.state(for: agent)
        XCTAssertNil(none)
        await app.scheduler.use(.none(reason: "The disk is away."))
        await eventually("no storage") { if case .unavailable = await self.app.state { return true }; return false }
        await assertRefused("SYNC_UNAVAILABLE") { try await self.resolve() }
        await app.close()
        await assertRefused("PROJECT_CLOSED") { try await self.resolve() }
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
