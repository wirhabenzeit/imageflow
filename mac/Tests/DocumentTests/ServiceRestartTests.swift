import XCTest
@testable import ImageFlowDocument

/// What the window decides when its document service ends by itself: whether to start another, what to say about the
/// request that was in flight, what to do with text that was being typed, and what the coordinator allows meanwhile.
final class ServiceRestartTests: XCTestCase {
    // MARK: - Whether to restart

    func testFirstDeathsRestartAndTheThirdWithinAMinuteStops() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 100, closing: false), .restart)
        XCTAssertTrue(supervisor.isReconnecting)
        supervisor.opened()
        XCTAssertEqual(supervisor.phase, .running)
        XCTAssertEqual(supervisor.died(at: 110, closing: false), .restart)
        supervisor.opened()
        guard case .stop(let reason) = supervisor.died(at: 120, closing: false) else { return XCTFail("no stop") }
        XCTAssertTrue(reason.contains("3 times"))
        XCTAssertEqual(supervisor.stoppedReason, reason)
        XCTAssertFalse(supervisor.isReconnecting)
    }

    func testAServiceThatIsReplacedDidNotDie() {
        var supervisor = ServiceSupervisor()
        XCTAssertFalse(supervisor.replace(), "the book never opened")
        supervisor.opened()
        for _ in 0..<5 {
            XCTAssertTrue(supervisor.replace())
            XCTAssertFalse(supervisor.replace(), "it is being replaced already")
            supervisor.opened()
        }
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .restart)
    }

    func testDeathsOlderThanTheWindowAreForgotten() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 0, closing: false), .restart)
        XCTAssertEqual(supervisor.died(at: 10, closing: false), .restart)
        // The first death is 70 s old by now: only two count.
        XCTAssertEqual(supervisor.died(at: 70, closing: false), .restart)
        XCTAssertEqual(supervisor.restarts, 3)
    }

    func testDeathsDuringTheReopenCountToo() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .restart)
        // The new service died before the book opened again: no opened() in between.
        XCTAssertEqual(supervisor.died(at: 2, closing: false), .restart)
        if case .stop = supervisor.died(at: 3, closing: false) {} else { XCTFail("a loop") }
    }

    func testClosingAndNeverOpenedAreNoCrash() {
        var supervisor = ServiceSupervisor()
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .ignore, "a start that fails is not a crash")
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 2, closing: true), .ignore, "an orderly stop is silent")
        XCTAssertEqual(supervisor.restarts, 0)
        XCTAssertEqual(supervisor.phase, .running)
    }

    func testAfterGivingUpFurtherDeathsAreIgnoredUntilRetry() {
        var supervisor = ServiceSupervisor(limit: 2)
        supervisor.opened()
        _ = supervisor.died(at: 1, closing: false)
        guard case .stop = supervisor.died(at: 2, closing: false) else { return XCTFail("no stop") }
        XCTAssertEqual(supervisor.died(at: 3, closing: false), .ignore)
        XCTAssertTrue(supervisor.retry())
        XCTAssertTrue(supervisor.isReconnecting)
        // Try Again forgets the old deaths: one more death restarts again.
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 4, closing: false), .restart)
    }

    func testRetryOnlyAfterGivingUp() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertFalse(supervisor.retry())
        XCTAssertEqual(supervisor.restarts, 0)
    }

    func testAReopenThatFailsStopsWithItsOwnReason() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .restart)
        supervisor.reopenFailed("This book is open in another window.")
        XCTAssertEqual(supervisor.stoppedReason, "This book is open in another window.")
        XCTAssertEqual(supervisor.died(at: 2, closing: false), .ignore)
        XCTAssertTrue(supervisor.retry())
    }

    func testAFailedFirstOpenIsNotARestartFailure() {
        var supervisor = ServiceSupervisor()
        supervisor.reopenFailed("anything")
        XCTAssertNil(supervisor.stoppedReason)
    }

    // MARK: - The request that was in flight

    private func lost(old: String? = "A", new: String = "B") -> LostRequest<String> {
        .parameter(spread: "coast", page: nil, key: "heading", scope: "spread", old: old, new: new)
    }

    func testAParameterTheBookAlreadyHoldsIsApplied() {
        XCTAssertEqual(lost().reconcile(with: .value("B")), .applied)
    }

    func testAParameterTheBookStillHoldsOldIsSentAgain() {
        XCTAssertEqual(lost().reconcile(with: .value("A")), .resend)
    }

    func testAParameterThatIsNeitherIsNotSentBlindly() {
        guard case .tell(let message) = lost().reconcile(with: .value("C")) else { return XCTFail("no notice") }
        XCTAssertTrue(message.contains("heading"))
        XCTAssertTrue(message.contains("may not have been applied"))
    }

    func testAParameterWithoutAnOldValueIsNeverSentAgain() {
        guard case .tell = lost(old: nil).reconcile(with: .value("A")) else { return XCTFail("sent again") }
    }

    func testAParameterWhoseFieldIsGoneIsTold() {
        guard case .tell = lost().reconcile(with: .missing) else { return XCTFail("no notice") }
    }

    func testAnythingElseIsAlwaysTold() {
        let request = LostRequest<String>.other("the import of 3 photos")
        for reopened in [ReopenedValue<String>.value("B"), .missing] {
            guard case .tell(let message) = request.reconcile(with: reopened) else { return XCTFail("resent") }
            XCTAssertTrue(message.contains("the import of 3 photos"))
        }
    }

    // MARK: - Text that was being typed

    private func field(_ key: String, page: String = "") -> DraftField {
        let backup = String(data: try! JSONEncoder().encode(["book", "coast", page, key]), encoding: .utf8)!
        return DraftField(backup: backup)!
    }

    func testFieldKeys() {
        XCTAssertEqual(field("heading").parameter?.scope, "spread")
        XCTAssertEqual(field("heading").parameter?.key, "heading")
        XCTAssertEqual(field("document.title").parameter?.scope, "document")
        XCTAssertEqual(field("document.title").parameter?.key, "title")
        XCTAssertNil(field("boxes.a.text").parameter, "a path through a box is not a parameter")
        XCTAssertNil(field("caption:photo1").parameter)
        XCTAssertTrue(field("caption:photo1").isCaption)
        XCTAssertEqual(field("heading", page: "left").page, "left")
        XCTAssertNil(DraftField(backup: "not json"))
        XCTAssertNil(DraftField(backup: "[\"book\",\"\",\"\",\"x\"]"), "no spread")
    }

    private func rescued(_ key: String, text: String = "Typed", before: String = "Old") -> RescuedText {
        RescuedText(field: field(key), draft: InlineDraft(session: "s", text: text, before: before, at: 1),
                    label: "Heading")
    }

    func testTextIsAppliedWhenTheFieldStillHoldsWhatItStartedFrom() {
        XCTAssertEqual(rescued("heading").outcome(saved: "Old"), .apply)
    }

    func testTextTheServiceAlreadySavedNeedsNothing() {
        XCTAssertEqual(rescued("heading").outcome(saved: "Typed"), .alreadySaved)
        XCTAssertEqual(rescued("heading", text: "Old").outcome(saved: "Old"), .alreadySaved, "typed back to the start")
    }

    func testTextIsOfferedWhenTheFieldChangedIsGoneOrIsACaption() {
        XCTAssertEqual(rescued("heading").outcome(saved: "Something else"), .offer)
        XCTAssertEqual(rescued("heading").outcome(saved: nil), .offer)
        XCTAssertEqual(rescued("caption:photo1").outcome(saved: "Old"), .offer)
        XCTAssertEqual(rescued("boxes.a.text").outcome(saved: "Old"), .offer)
    }

    // MARK: - The store the app keeps for the page

    private let now: Double = 1_000_000_000_000

    private func pageJSON(_ fieldKey: String, _ drafts: [(String, String, String, Double)]) -> String {
        let list = drafts.map { "{\"session\":\"\($0.0)\",\"text\":\"\($0.1)\",\"before\":\"\($0.2)\",\"at\":\($0.3)}" }
        let key = String(data: try! JSONEncoder().encode(fieldKey), encoding: .utf8)!
        return "{\(key):[\(list.joined(separator: ","))]}"
    }

    func testStoreReadsThePagesCopyAndDropsWhatItWouldDrop() {
        let key = field("heading").backup
        let old = now - InlineDraftStore.maximumAge - 1
        let store = InlineDraftStore(pageJSON: pageJSON(key, [("a", "x", "y", now), ("b", "old", "y", old)]), now: now)
        XCTAssertEqual(store.drafts[key]?.map(\.session), ["a"])
        XCTAssertTrue(InlineDraftStore(pageJSON: "garbage", now: now).isEmpty)
        XCTAssertTrue(InlineDraftStore(pageJSON: nil, now: now).isEmpty)
        XCTAssertTrue(InlineDraftStore(pageJSON: "{\"k\":[{\"nonsense\":1}]}", now: now).isEmpty)
    }

    func testStoreKeepsThreePerFieldAndForgets() {
        var store = InlineDraftStore()
        let key = field("heading").backup
        for index in 0..<5 { store.record(field: key, InlineDraft(session: "s\(index)", text: "t", before: "b", at: Double(index))) }
        XCTAssertEqual(store.drafts[key]?.map(\.session), ["s4", "s3", "s2"])
        store.record(field: key, InlineDraft(session: "s3", text: "b", before: "b", at: 9))
        XCTAssertEqual(store.drafts[key]?.map(\.session), ["s4", "s2"], "typing back to the start removes it")
        store.forget(field: key, session: "s4")
        XCTAssertEqual(store.draft(field: key, session: "s2")?.text, "t")
        store.forget(field: key)
        XCTAssertTrue(store.isEmpty)
    }

    func testStoreMirrorsThePageAndRoundTripsThroughJSON() {
        let key = field("heading").backup
        var store = InlineDraftStore()
        store.record(field: "other", InlineDraft(session: "z", text: "t", before: "b", at: now))
        store.mirror(pageJSON: pageJSON(key, [("a", "Hello \\\"you\\\"", "Hi", now)]), now: now)
        XCTAssertNil(store.drafts["other"], "the page's copy replaces ours")
        XCTAssertEqual(store.draft(field: key, session: "a")?.text, "Hello \"you\"")
        XCTAssertEqual(InlineDraftStore(pageJSON: store.json, now: now), store)
    }

    func testStoreFileRoundTripAndMissingFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("nested/inline-drafts.json")
        XCTAssertTrue(InlineDraftStore.load(from: url).isEmpty)
        var store = InlineDraftStore()
        store.record(field: field("heading").backup, InlineDraft(session: "a", text: "Typed", before: "Old", at: Date().timeIntervalSince1970 * 1000))
        store.save(to: url)
        XCTAssertEqual(InlineDraftStore.load(from: url), store)
    }

    // MARK: - A second death during the reopen

    func testAServiceThatEndsWhileTheBookOpensIsCountedNotTakenForARefusedReopen() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .restart)
        // The new service died before it answered: the failed request reaches the window first, then its end.
        XCTAssertFalse(supervisor.reopenFailed("The document service stopped.", serviceEnded: true), "no give-up")
        XCTAssertTrue(supervisor.isReconnecting)
        XCTAssertEqual(supervisor.died(at: 2, closing: false), .restart, "the second death restarts")
        XCTAssertFalse(supervisor.reopenFailed("The document service stopped.", serviceEnded: true))
        guard case .stop = supervisor.died(at: 3, closing: false) else { return XCTFail("the third stops") }
        XCTAssertEqual(supervisor.restarts, 2)
    }

    func testARefusedReopenStillStopsAtOnce() {
        var supervisor = ServiceSupervisor()
        supervisor.opened()
        XCTAssertEqual(supervisor.died(at: 1, closing: false), .restart)
        XCTAssertTrue(supervisor.reopenFailed("The book is open in another window."))
        XCTAssertEqual(supervisor.stoppedReason, "The book is open in another window.")
    }

    // MARK: - Edits held back

    func testAnEditIsHeldBackUnlessItsOwnCommandWasOut() {
        typealias Operation = DocumentCoordinator.Operation
        XCTAssertTrue(Operation.heldBack(by: [.inspector, .layouts], whileSending: .finish), "behind the live editor's save")
        XCTAssertTrue(Operation.heldBack(by: [.sidebar], whileSending: .open))
        XCTAssertTrue(Operation.heldBack(by: [.sidebar], whileSending: nil), "no command was out")
        XCTAssertFalse(Operation.heldBack(by: [.inspector, .layouts], whileSending: .inspector))
        XCTAssertFalse(Operation.heldBack(by: [.sidebar], whileSending: .sidebar))
    }

    func testAHeldBackParameterIsComparedLikeTheOneInFlightAndNamedWhenItCannotBeSent() {
        let held = LostRequest<String>.parameter(spread: "title", page: nil, key: "heading", scope: "spread", old: "A", new: "B",
                                                 text: "B", sent: false)
        XCTAssertEqual(held.reconcile(with: .value("A")), .resend, "the book still has the old value: it is applied now")
        XCTAssertEqual(held.reconcile(with: .value("B")), .applied)
        guard case .tell(let message) = held.reconcile(with: .value("C")) else { return XCTFail("no notice") }
        XCTAssertEqual(message, "Your change to “heading” was not saved, because the field holds something else now.")
        XCTAssertFalse(message.contains("may not have been"), "it is known not to have been sent: \(message)")
        guard case .tell(let gone) = held.reconcile(with: .missing) else { return XCTFail("no notice") }
        XCTAssertEqual(gone, "Your change to “heading” was not saved, because that field is gone.")
        XCTAssertTrue(held.notice.contains("“B”"), "the typed text is named before the book is open again: \(held.notice)")
    }

    func testAnEditNeverSentIsToldAsNotApplied() {
        let lost = LostRequest<String>.notSent("Duplicate Spread was not applied")
        guard case .tell(let message) = lost.reconcile(with: .value("x")) else { return XCTFail("no notice") }
        XCTAssertEqual(message, "Duplicate Spread was not applied, because the document service stopped first.")
        XCTAssertEqual(LostRequest<String>.notSent("The PDF export was not started").notice,
                       "The PDF export was not started, because the document service stopped first.")
    }

    func testTypedTextLongerThanANoticeIsCut() {
        let text = String(repeating: "x", count: 500)
        let lost = LostRequest<String>.parameter(spread: "s", page: nil, key: "k", scope: "spread", old: "a", new: text, text: text, sent: true)
        XCTAssertTrue(lost.notice.contains("…"))
        XCTAssertLessThan(lost.notice.count, 500)
    }

    // MARK: - Where a book's backups are kept

    func testBackupsArePerBookAndUnderTheWorkFolderInATestRun() {
        let work = URL(fileURLWithPath: "/tmp/work", isDirectory: true)
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let normal = InlineDraftStore.folder(environment: [:], work: work, support: support, bundleIdentifier: "app.imageflow")
        XCTAssertEqual(normal.path, "/Users/someone/Library/Application Support/app.imageflow/inline-drafts")
        let test = InlineDraftStore.folder(environment: ["IMAGEFLOW_TEST_CONTROL": "1"], work: work, support: support, bundleIdentifier: "x")
        XCTAssertEqual(test.path, "/tmp/work/inline-drafts", "a test run never reaches the account's folder")
        let chosen = InlineDraftStore.folder(environment: ["IMAGEFLOW_TEST_CONTROL": "1", "IMAGEFLOW_DRAFT_STORE": "/tmp/mine"],
                                             work: work, support: support, bundleIdentifier: "x")
        XCTAssertEqual(chosen.path, "/tmp/mine")
        let one = InlineDraftStore.file(in: normal, bookKey: "/Books/One.imageflow")
        let two = InlineDraftStore.file(in: normal, bookKey: "/Books/Two.imageflow")
        XCTAssertNotEqual(one, two)
        XCTAssertEqual(one, InlineDraftStore.file(in: normal, bookKey: "/Books/One.imageflow"))
        XCTAssertEqual(one.deletingLastPathComponent(), normal)
    }

    func testTheFileIsPrivateAndLeavesNothingBehind() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = InlineDraftStore.file(in: folder, bookKey: "book")
        var store = InlineDraftStore()
        store.record(field: "f", InlineDraft(session: "a", text: "Typed", before: "Old", at: Date().timeIntervalSince1970 * 1000))
        store.save(to: url)
        store.save(to: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [url.lastPathComponent],
                       "no temporary file is left")
    }

    // MARK: - Labels, whole texts and the drafts' files

    func testNoticesNameTheFieldByItsLabel() {
        let sent = LostRequest<String>.parameter(spread: "s", page: nil, key: "heading", scope: "spread", old: "a", new: "b",
                                                 text: nil, sent: true, label: "Heading")
        XCTAssertTrue(sent.notice.contains("“Heading”"), sent.notice)
        XCTAssertFalse(sent.notice.contains("heading"), sent.notice)
    }

    func testAShortenedTextIsMarkedAndTheWholeIsNotTheNoticesToKeep() {
        let text = String(repeating: "y", count: 500)
        XCTAssertTrue(InlineDraft.shown(text).hasSuffix("…”"))
        XCTAssertEqual(InlineDraft.shown("short"), "“short”")
    }

    func testTheBackupKeyIsWhatThePageWrites() {
        XCTAssertEqual(DraftField.backup(book: "abc", spread: "coast", page: nil, key: "heading"), #"["abc","coast","","heading"]"#)
        XCTAssertEqual(DraftField.backup(book: "abc", spread: "a/b", page: "left", key: "document.title"),
                       #"["abc","a/b","left","document.title"]"#, "a slash stays as the page writes it")
        let field = DraftField(backup: DraftField.backup(book: "abc", spread: "coast", page: nil, key: "document.title"))
        XCTAssertEqual(field?.parameter?.scope, "document")
        XCTAssertEqual(field?.parameter?.key, "title")
    }

    func testATemporaryCopyKeepsItsBackupsInItsWorkFolder() {
        let work = URL(fileURLWithPath: "/tmp/work", isDirectory: true)
        let support = URL(fileURLWithPath: "/Users/someone/Library/Application Support", isDirectory: true)
        let temporary = InlineDraftStore.folder(environment: [:], work: work, support: support, bundleIdentifier: "app", inPlace: false)
        XCTAssertEqual(temporary.path, "/tmp/work/inline-drafts")
    }

    func testTheFileGoesWithItsLastDraftAndOldFilesAreSwept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = InlineDraftStore.file(in: folder, bookKey: "book")
        var store = InlineDraftStore()
        store.record(field: "f", InlineDraft(session: "a", text: "Typed", before: "Old", at: Date().timeIntervalSince1970 * 1000))
        store.save(to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        store.forget(field: "f")
        store.save(to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "no drafts left, no file")

        let fresh = folder.appendingPathComponent("fresh.json"), stale = folder.appendingPathComponent("stale.json")
        for file in [fresh, stale] { try Data("{}".utf8).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -31 * 24 * 3600)], ofItemAtPath: stale.path)
        InlineDraftStore.removeExpired(in: folder)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path), "older than the 30 days a draft is kept")
    }

    // MARK: - What the coordinator allows meanwhile (the Inspector's and every other control's gate)

    private func readyCoordinator() -> DocumentCoordinator {
        var coordinator = DocumentCoordinator()
        coordinator.serviceReady()
        return coordinator
    }

    func testNoEditIsAcceptedWhileReconnectingAndAgainAfterResume() {
        var coordinator = readyCoordinator()
        XCTAssertTrue(coordinator.acceptsEdits)
        _ = coordinator.serviceStopped(message: "The document service stopped.", sidebarBusy: false, restarting: true)
        XCTAssertFalse(coordinator.acceptsEdits)
        XCTAssertTrue(coordinator.reconnecting)
        coordinator.serviceReady()
        XCTAssertFalse(coordinator.acceptsEdits, "the service is up, the window is not rebuilt yet")
        XCTAssertEqual(coordinator.resumeAfterReconnect(sidebarBusy: false), [.openSheet(0)])
        XCTAssertTrue(coordinator.acceptsEdits)
    }

    func testAStoppedServiceWithoutRestartNeverAcceptsEdits() {
        var coordinator = readyCoordinator()
        _ = coordinator.serviceStopped(message: "x", sidebarBusy: false)
        XCTAssertFalse(coordinator.acceptsEdits)
        XCTAssertFalse(coordinator.reconnecting)
        coordinator.reconnectResumed()
        XCTAssertTrue(coordinator.reconnecting)
        coordinator.reconnectAbandoned()
        XCTAssertFalse(coordinator.reconnecting)
        XCTAssertFalse(coordinator.acceptsEdits)
    }

    func testNothingOpensWhileReconnectingAndTheSelectionIsKept() {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.select(2, sidebarBusy: false), [.openSheet(2)])
        _ = coordinator.serviceStopped(message: "x", sidebarBusy: false, restarting: true)
        XCTAssertEqual(coordinator.select(3, sidebarBusy: false), [])
        coordinator.serviceReady()
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [], "still rebuilding")
        XCTAssertEqual(coordinator.resumeAfterReconnect(sidebarBusy: false), [.openSheet(3)])
    }

    func testTheRestartFailsABusySidebarAndForgetsQueuedWork() {
        var coordinator = readyCoordinator()
        coordinator.bookChangeQueued = true
        coordinator.bookLoading = true
        let effects = coordinator.serviceStopped(message: "gone", sidebarBusy: true, restarting: true)
        XCTAssertTrue(effects.contains(.failSidebar("gone")))
        XCTAssertFalse(coordinator.bookChangeQueued)
        XCTAssertFalse(coordinator.bookLoading)
        XCTAssertNil(coordinator.pending)
        XCTAssertNil(coordinator.active)
    }

    func testClosingWhileReconnectingStaysClosing() {
        var coordinator = readyCoordinator()
        _ = coordinator.serviceStopped(message: "x", sidebarBusy: false, restarting: true)
        _ = coordinator.beginClosing(sidebarBusy: false)
        XCTAssertFalse(coordinator.acceptsEdits)
        XCTAssertTrue(coordinator.isClosing)
        // A death while closing is not a restart.
        _ = coordinator.serviceStopped(message: "x", sidebarBusy: false, restarting: true)
        XCTAssertFalse(coordinator.reconnecting)
    }
}
