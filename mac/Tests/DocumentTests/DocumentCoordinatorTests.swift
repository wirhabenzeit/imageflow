import XCTest
@testable import ImageFlowDocument

final class DocumentCoordinatorTests: XCTestCase {
    private func readyCoordinator() -> DocumentCoordinator {
        var coordinator = DocumentCoordinator()
        coordinator.serviceReady()
        return coordinator
    }

    private func open(_ sheet: Int, in coordinator: inout DocumentCoordinator) throws -> DocumentCoordinator.Command {
        XCTAssertEqual(coordinator.select(sheet, sidebarBusy: false), [.openSheet(sheet)])
        return try XCTUnwrap(coordinator.beginCommand(.open, sheet: sheet))
    }

    // MARK: - Transitions

    func testRapidSelectionsDuringOpenOnlyOpenLatest() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.pending, open0)

        // Selections while the open is in flight only update the requested sheet.
        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(2, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(3, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.requested, 3)
        XCTAssertEqual(coordinator.pending, open0)

        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)

        // Finishing 0 opens the latest request (3), never 1 or 2.
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: false), [.openSheet(3)])
        XCTAssertEqual(coordinator.active, 3)

        let open3 = try XCTUnwrap(coordinator.beginCommand(.open, sheet: 3))
        XCTAssertEqual(coordinator.acknowledgeReply(open3.id), open3)
        XCTAssertEqual(coordinator.openSucceeded(open3, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.active, 3)
        XCTAssertNil(coordinator.pending)
    }

    func testRapidSelectionsDuringFinishSwitchToLatest() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.select(2, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.requested, 2)
        XCTAssertEqual(coordinator.pending, finish0)

        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: false), [.openSheet(2)])
        XCTAssertEqual(coordinator.active, 2)
    }

    func testStaleReplyIsIgnored() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertNil(coordinator.acknowledgeReply(open0.id + 1))
        XCTAssertEqual(coordinator.pending, open0)
    }

    func testSidebarEditWaitsForActiveFinishThenReopensSelectedSheet() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [])
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: true), [.requestSidebarEdit])

        let edit = try XCTUnwrap(coordinator.beginCommand(.sidebar, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(edit.id), edit)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.openSheet(0)])
        XCTAssertEqual(coordinator.active, 0)
    }

    func testFailedFinishKeepsLiveSheetAndRetriesOnNextSelection() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        // The worker keeps the live sheet after a rejected finish; do not discard it or retry in a loop.
        XCTAssertEqual(coordinator.fail(finish0, message: "Save failed", sidebarBusy: false),
                       [.report("Save failed")])
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.requested, 1)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])

        // Selecting again retries the save, and a successful retry opens the requested sheet.
        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let retry = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(retry.id), retry)
        XCTAssertEqual(coordinator.finishSucceeded(retry, sidebarBusy: false), [.openSheet(1)])
        XCTAssertEqual(coordinator.active, 1)
    }

    func testFailedFinishWithQueuedSidebarEditFailsTheEditAndKeepsLiveSheet() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.fail(finish0, message: "Save failed", sidebarBusy: true),
                       [.report("Save failed"), .failSidebar("Save failed")])
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        // A new sidebar edit retries the pending save instead of leaving the sidebar busy forever.
        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [.finishSheet(0)])
    }

    func testFailedOpenReportsAndWaitsForNextSelection() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.fail(open0, message: "Cannot open", sidebarBusy: false),
                       [.report("Cannot open")])
        XCTAssertNil(coordinator.active)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(0, sidebarBusy: false), [.openSheet(0)])
    }

    func testBrowserCreationFailureIsRecoverable() throws {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.select(0, sidebarBusy: false), [.openSheet(0)])
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.openFailed(0, message: "Cannot create the embedded editor.", sidebarBusy: false),
                       [.report("Cannot create the embedded editor.")])
        XCTAssertNil(coordinator.active)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.select(0, sidebarBusy: false), [.openSheet(0)])
    }

    func testCaptureBlocksCommandsUntilItCompletes() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertTrue(coordinator.beginCapture())
        XCTAssertEqual(coordinator.blockingID, finish0.id)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 1))
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.completeCapture(sidebarBusy: false), [.openSheet(1)])
        XCTAssertEqual(coordinator.active, 1)
        XCTAssertNil(coordinator.blockingID)
    }

    func testWorkerFailureClearsStateFailsSidebarAndStopsCommands() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.serviceStopped(message: "The document service stopped.", sidebarBusy: true),
                       [.report("The document service stopped."), .failSidebar("The document service stopped.")])
        XCTAssertTrue(coordinator.isFailed)
        XCTAssertNil(coordinator.pending)
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(2, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.requested, 2)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 2))
    }

    // MARK: - Orderly close and termination

    func testOrderlyCloseFinishesActiveEditorBeforeStoppingService() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
        XCTAssertTrue(coordinator.isClosing)
        XCTAssertFalse(coordinator.isDrained)
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(2, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.requested, 0)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 2))

        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: false), [.stopService])
        XCTAssertTrue(coordinator.isDrained)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        // The service's exit after an explicit stop is expected and silent.
        XCTAssertEqual(coordinator.serviceStopped(message: "The document service stopped.", sidebarBusy: false), [])
    }

    func testOrderlyCloseDrainsQueuedSidebarEditBeforeStoppingService() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: true), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: true), [.requestSidebarEdit])

        let edit = try XCTUnwrap(coordinator.beginCommand(.sidebar, sheet: 0))
        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [])
        XCTAssertEqual(coordinator.acknowledgeReply(edit.id), edit)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.stopService])
        XCTAssertTrue(coordinator.isDrained)
    }

    func testOrderlyCloseWithOnlyQueuedSidebarEditRequestsIt() throws {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: true), [.requestSidebarEdit])
        let edit = try XCTUnwrap(coordinator.beginCommand(.sidebar, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(edit.id), edit)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.stopService])
    }

    func testOrderlyCloseWhileOpenIsInFlightFinishesTheOpenedSheet() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: false), [.stopService])
    }

    func testCloseDoesNotWaitForASheetOpeningWhileTheBookLoads() throws {
        var coordinator = readyCoordinator()
        coordinator.bookLoading = true
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.stopService])
        XCTAssertNil(coordinator.acknowledgeReply(open0.id))
    }

    func testCloseWaitsForAnOpeningSheetWhenAnEditIsQueued() throws {
        var coordinator = readyCoordinator()
        coordinator.bookLoading = true
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: true), [])
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
    }

    func testCloseWhileTheBookLoadsStillFinishesTheLiveSheet() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])
        coordinator.bookLoading = true
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
    }

    func testFailedSaveCancelsCloseAndAllowsRetry() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.fail(finish0, message: "Save failed", sidebarBusy: false),
                       [.report("Save failed"), .cancelClose])
        XCTAssertFalse(coordinator.isDrained)
        XCTAssertFalse(coordinator.isClosing)
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
    }

    func testWorkerFailureDuringCloseStillStopsService() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
        XCTAssertNotNil(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.serviceStopped(message: "worker exited", sidebarBusy: true),
                       [.report("worker exited"), .failSidebar("worker exited"), .stopService])
        XCTAssertTrue(coordinator.isDrained)
        XCTAssertNil(coordinator.pending)
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
    }

    func testCloseWithoutEditsStopsServiceImmediately() {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.stopService])
        XCTAssertTrue(coordinator.isDrained)
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
    }

    func testCloseCancelsCaptureAndStopsWithoutWaiting() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])
        XCTAssertTrue(coordinator.beginCapture())
        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.stopService])
        XCTAssertNil(coordinator.active)
        XCTAssertFalse(coordinator.capturing)
        XCTAssertTrue(coordinator.isDrained)
    }

    // MARK: - Unreadable replies

    func testUnreadableReplyFailsThePendingCommandWithoutWedging() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        // The reply could not be decoded: the channel fails that command, which must not wait forever.
        XCTAssertEqual(coordinator.fail(open0, message: "Unreadable reply", sidebarBusy: false),
                       [.report("Unreadable reply")])
        XCTAssertNil(coordinator.pending)
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(0, sidebarBusy: false), [.openSheet(0)])
    }

    func testUnreadableReplyAfterRejectedFinishKeepsTheLiveSheet() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.fail(finish0, message: "Unreadable reply", sidebarBusy: false),
                       [.report("Unreadable reply")])
        // A rejected save keeps the live sheet, exactly like an error reply.
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
    }

    func testUnreadableReplyDuringCloseCancelsTheClose() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.beginClosing(sidebarBusy: false), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.fail(finish0, message: "Unreadable reply", sidebarBusy: false),
                       [.report("Unreadable reply"), .cancelClose])
        XCTAssertFalse(coordinator.isClosing)
        XCTAssertFalse(coordinator.isDrained)
        XCTAssertEqual(coordinator.active, 0)
    }

    func testUnreadableReplyFailsAWaitingSidebarEdit() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0, sidebarBusy: false), [])

        XCTAssertEqual(coordinator.advance(sidebarBusy: true), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0, sidebarBusy: true), [.requestSidebarEdit])
        let edit = try XCTUnwrap(coordinator.beginCommand(.sidebar, sheet: 0))
        // The edit is dropped and the coordinator reopens the requested sheet, as after any failed edit.
        XCTAssertEqual(coordinator.fail(edit, message: "Unreadable reply", sidebarBusy: true),
                       [.report("Unreadable reply"), .failSidebar("Unreadable reply"), .openSheet(0)])
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.active, 0)
    }

    // MARK: - Sheets changed outside the app

    private func openedCoordinator(_ sheet: Int) throws -> DocumentCoordinator {
        var coordinator = readyCoordinator()
        let command = try open(sheet, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        XCTAssertEqual(coordinator.openSucceeded(command, sidebarBusy: false), [])
        return coordinator
    }

    func testAMovedSheetKeepsItsEditor() throws {
        var coordinator = try openedCoordinator(1)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        XCTAssertEqual(coordinator.active, 2)
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [])
    }

    func testAGoneSheetFinishesItsEditorAndOpensTheSheetNowInItsPlace() throws {
        var coordinator = try openedCoordinator(1)
        coordinator.sheetsChanged(selected: 1, place: { $0 == 1 ? nil : $0 == 0 ? 0 : 1 })
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.finishSheet(1)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 1))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish, sidebarBusy: false), [.openSheet(1)])
    }

    func testABookWithoutSheetsFinishesItsEditorAndOpensNothingUntilItHasOne() throws {
        var coordinator = try openedCoordinator(0)
        coordinator.hasSheets = false
        coordinator.sheetsChanged(selected: 0, place: { _ in nil })
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.finishSheet(0)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish, sidebarBusy: false), [])
        XCTAssertEqual(coordinator.select(0, sidebarBusy: false), [])
        coordinator.hasSheets = true
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.openSheet(0)])
    }

    func testASheetThatTheServiceDoesNotKnowOpensOnceItDoes() throws {
        var coordinator = try openedCoordinator(0)
        coordinator.sheetsChanged(selected: 0, place: { $0 == 0 ? 0 : $0 + 1 })
        coordinator.undrawn = [1]
        XCTAssertEqual(coordinator.select(1, sidebarBusy: false), [.finishSheet(0)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish, sidebarBusy: false), [])
        // Nothing is in flight: another sheet opens meanwhile, and the window closes.
        XCTAssertNil(coordinator.blockingID)
        var other = coordinator, closing = coordinator
        XCTAssertEqual(other.select(2, sidebarBusy: false), [.openSheet(2)])
        XCTAssertEqual(closing.beginClosing(sidebarBusy: false), [.stopService])
        coordinator.undrawn = []
        XCTAssertEqual(coordinator.advance(sidebarBusy: false), [.openSheet(1)])
    }

    func testAnOpenInFlightWhenSheetsMoveOpensAgain() throws {
        var coordinator = readyCoordinator()
        let first = try open(1, in: &coordinator)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        let answered = try XCTUnwrap(coordinator.acknowledgeReply(first.id))
        XCTAssertEqual(coordinator.openSucceeded(answered, sidebarBusy: false), [.finishSheet(2)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 2))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish, sidebarBusy: false), [.openSheet(2)])
    }

    // MARK: - Preview shutdown timeout

    func testTimeoutReturnsWhenTaskIgnoresCancellation() async {
        let task = Task.detached {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { continuation.resume() }
            }
        }
        task.cancel()
        let began = ProcessInfo.processInfo.systemUptime
        let finished = await TaskTimeout.wait(task, timeout: .milliseconds(50))
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        XCTAssertFalse(finished)
        XCTAssertLessThan(elapsed, 0.4)
    }

    func testTimeoutReturnsTrueWhenTaskFinishes() async {
        let task = Task { _ = try? await Task.sleep(for: .milliseconds(10)) }
        let finished = await TaskTimeout.wait(task, timeout: .seconds(1))
        XCTAssertTrue(finished)
    }
}
