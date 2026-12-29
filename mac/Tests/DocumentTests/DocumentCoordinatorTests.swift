import XCTest
@testable import ImageFlowAppSupport

final class DocumentCoordinatorTests: XCTestCase {
    private func readyCoordinator() -> DocumentCoordinator {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        return coordinator
    }

    private func open(_ sheet: Int, in coordinator: inout DocumentCoordinator) throws -> DocumentCoordinator.Command {
        XCTAssertEqual(coordinator.select(sheet), [.openSheet(sheet)])
        return try XCTUnwrap(coordinator.beginCommand(.open, sheet: sheet))
    }

    // MARK: - Transitions

    func testRapidSelectionsDuringOpenOnlyOpenLatest() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.pending, open0)

        // Selections while the open is in flight only update the requested sheet.
        XCTAssertEqual(coordinator.select(1), [])
        XCTAssertEqual(coordinator.select(2), [])
        XCTAssertEqual(coordinator.select(3), [])
        XCTAssertEqual(coordinator.requested, 3)
        XCTAssertEqual(coordinator.pending, open0)

        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)

        // Finishing 0 opens the latest request (3), never 1 or 2.
        XCTAssertEqual(coordinator.finishSucceeded(finish0), [.openSheet(3)])
        XCTAssertEqual(coordinator.active, 3)

        let open3 = try XCTUnwrap(coordinator.beginCommand(.open, sheet: 3))
        XCTAssertEqual(coordinator.acknowledgeReply(open3.id), open3)
        XCTAssertEqual(coordinator.openSucceeded(open3), [])
        XCTAssertEqual(coordinator.active, 3)
        XCTAssertNil(coordinator.pending)
    }

    func testRapidSelectionsDuringFinishSwitchToLatest() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0), [])

        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.select(2), [])
        XCTAssertEqual(coordinator.requested, 2)
        XCTAssertEqual(coordinator.pending, finish0)

        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertEqual(coordinator.finishSucceeded(finish0), [.openSheet(2)])
        XCTAssertEqual(coordinator.active, 2)
    }

    func testFailedFinishKeepsLiveSheetAndRetriesOnNextSelection() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0), [])

        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        // The page keeps the live sheet after a rejected finish; do not discard it or retry in a loop.
        XCTAssertEqual(coordinator.fail(finish0, message: "Save failed"),
                       [.report("Save failed")])
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.requested, 1)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.advance(), [])

        // Selecting again retries the save, and a successful retry opens the requested sheet.
        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let retry = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(retry.id), retry)
        XCTAssertEqual(coordinator.finishSucceeded(retry), [.openSheet(1)])
        XCTAssertEqual(coordinator.active, 1)
    }

    func testBrowserCreationFailureIsRecoverable() throws {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.select(0), [.openSheet(0)])
        XCTAssertEqual(coordinator.active, 0)
        XCTAssertEqual(coordinator.openFailed(0, message: "Cannot create the embedded editor."),
                       [.report("Cannot create the embedded editor.")])
        XCTAssertNil(coordinator.active)
        XCTAssertNil(coordinator.pending)
        XCTAssertEqual(coordinator.select(0), [.openSheet(0)])
    }

    func testCaptureBlocksCommandsUntilItCompletes() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0), [])

        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish0 = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 0))
        XCTAssertEqual(coordinator.acknowledgeReply(finish0.id), finish0)
        XCTAssertTrue(coordinator.beginCapture())
        XCTAssertEqual(coordinator.blockingID, finish0.id)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 1))
        XCTAssertEqual(coordinator.advance(), [])
        XCTAssertEqual(coordinator.completeCapture(), [.openSheet(1)])
        XCTAssertEqual(coordinator.active, 1)
        XCTAssertNil(coordinator.blockingID)
    }

    func testNothingOpensOnceTheWindowCloses() throws {
        var coordinator = readyCoordinator()
        let open0 = try open(0, in: &coordinator)
        coordinator.beginClosing()
        XCTAssertFalse(coordinator.acceptsEdits)
        XCTAssertEqual(coordinator.acknowledgeReply(open0.id), open0)
        XCTAssertEqual(coordinator.openSucceeded(open0), [])
        XCTAssertEqual(coordinator.select(1), [])
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 1))
    }

    // MARK: - Sheets changed outside the app

    private func openedCoordinator(_ sheet: Int) throws -> DocumentCoordinator {
        var coordinator = readyCoordinator()
        let command = try open(sheet, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        XCTAssertEqual(coordinator.openSucceeded(command), [])
        return coordinator
    }

    func testAMovedSheetKeepsItsEditor() throws {
        var coordinator = try openedCoordinator(1)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        XCTAssertEqual(coordinator.active, 2)
        XCTAssertEqual(coordinator.advance(), [])
    }

    func testAGoneSheetFinishesItsEditorAndOpensTheSheetNowInItsPlace() throws {
        var coordinator = try openedCoordinator(1)
        coordinator.sheetsChanged(selected: 1, place: { $0 == 1 ? nil : $0 == 0 ? 0 : 1 })
        XCTAssertEqual(coordinator.advance(), [.finishSheet(1)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 1))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(1)])
    }

    func testAnOpenInFlightWhenSheetsMoveOpensAgain() throws {
        var coordinator = readyCoordinator()
        let first = try open(1, in: &coordinator)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        let answered = try XCTUnwrap(coordinator.acknowledgeReply(first.id))
        XCTAssertEqual(coordinator.openSucceeded(answered), [.finishSheet(2)])
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: 2))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(2)])
    }

    func testEarlySelectionBeforeCanvasSheetsWaitsForAdvance() {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.select(2, canOpen: false), [])
        XCTAssertEqual(coordinator.requested, 2)
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(), [.openSheet(2)])
        XCTAssertEqual(coordinator.active, 2)
    }
}
