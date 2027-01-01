import XCTest
@testable import ImageFlowAppSupport

/// The live editor follows the selected sheet, which the workspace has: here it is handed in with every step.
final class DocumentCoordinatorTests: XCTestCase {
    private func readyCoordinator() -> DocumentCoordinator {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        return coordinator
    }

    /// The page is asked to open this sheet.
    private func open(_ sheet: String, in coordinator: inout DocumentCoordinator) throws -> DocumentCoordinator.Command {
        XCTAssertEqual(coordinator.advance(to: sheet), .open(sheet))
        return try XCTUnwrap(coordinator.beginCommand(.open, sheet: sheet))
    }
    private func opened(_ sheet: String) throws -> DocumentCoordinator {
        var coordinator = readyCoordinator()
        let command = try open(sheet, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        XCTAssertNil(coordinator.advance(to: sheet))
        return coordinator
    }
    /// The page has finished this sheet, on the way to another one.
    private func finish(_ sheet: String, for selected: String?, in coordinator: inout DocumentCoordinator) throws {
        XCTAssertEqual(coordinator.advance(to: selected), .finish(sheet))
        let command = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: sheet))
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        coordinator.finishSucceeded(command)
    }

    // MARK: - Transitions

    func testRapidSelectionsDuringOpenOnlyOpenLatest() throws {
        var coordinator = readyCoordinator()
        let open = try open("a", in: &coordinator)
        XCTAssertEqual(coordinator.active, "a")
        XCTAssertEqual(coordinator.pending, open)
        for sheet in ["b", "c", "d"] {
            coordinator.selected()
            XCTAssertNil(coordinator.advance(to: sheet), "the open is in flight")
        }
        XCTAssertEqual(coordinator.acknowledgeReply(open.id), open)
        XCTAssertNil(coordinator.acknowledgeReply(open.id), "once")
        // Finishing it opens the latest, never b or c.
        try finish("a", for: "d", in: &coordinator)
        let last = try self.open("d", in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(last.id), last)
        XCTAssertNil(coordinator.advance(to: "d"))
        XCTAssertEqual(coordinator.active, "d")
        XCTAssertNil(coordinator.pending)
    }

    func testRapidSelectionsDuringFinishSwitchToLatest() throws {
        var coordinator = try opened("a")
        XCTAssertEqual(coordinator.advance(to: "b"), .finish("a"))
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: "a"))
        XCTAssertNil(coordinator.advance(to: "c"))
        XCTAssertEqual(coordinator.pending, finish)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        coordinator.finishSucceeded(finish)
        XCTAssertEqual(coordinator.advance(to: "c"), .open("c"))
        XCTAssertEqual(coordinator.active, "c")
    }

    func testFailedFinishKeepsLiveSheetAndRetriesOnNextSelection() throws {
        var coordinator = try opened("a")
        XCTAssertEqual(coordinator.advance(to: "b"), .finish("a"))
        let command = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: "a"))
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        // The page keeps the live sheet after a rejected finish; do not discard it or retry in a loop.
        coordinator.fail(command)
        XCTAssertEqual(coordinator.active, "a")
        XCTAssertNil(coordinator.pending)
        XCTAssertNil(coordinator.advance(to: "b"))
        // Selecting again retries the save, and a successful retry opens the selected sheet.
        coordinator.selected()
        try finish("a", for: "b", in: &coordinator)
        XCTAssertEqual(coordinator.advance(to: "b"), .open("b"))
    }

    func testBrowserCreationFailureIsRecoverable() throws {
        var coordinator = readyCoordinator()
        XCTAssertEqual(coordinator.advance(to: "a"), .open("a"))
        XCTAssertEqual(coordinator.active, "a")
        coordinator.openFailed("a")
        XCTAssertNil(coordinator.active)
        XCTAssertNil(coordinator.advance(to: "a"), "not in a loop")
        coordinator.selected()
        XCTAssertEqual(coordinator.advance(to: "a"), .open("a"))
    }

    func testAnOpenThatFailedIsTriedAgainWithAnotherDrawing() throws {
        var coordinator = readyCoordinator()
        let command = try open("a", in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        coordinator.fail(command)
        XCTAssertNil(coordinator.active)
        XCTAssertNil(coordinator.advance(to: "a"))
        coordinator.bookLoaded()
        XCTAssertEqual(coordinator.advance(to: "a"), .open("a"))
    }

    func testCaptureBlocksCommandsUntilItCompletes() throws {
        var coordinator = try opened("a")
        XCTAssertEqual(coordinator.advance(to: "b"), .finish("a"))
        let finish = try XCTUnwrap(coordinator.beginCommand(.finish, sheet: "a"))
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertTrue(coordinator.beginCapture())
        XCTAssertEqual(coordinator.blockingID, finish.id)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: "b"))
        XCTAssertNil(coordinator.advance(to: "b"))
        coordinator.completeCapture()
        XCTAssertEqual(coordinator.advance(to: "b"), .open("b"))
        XCTAssertNil(coordinator.blockingID)
    }

    func testNothingOpensOnceTheWindowCloses() throws {
        var coordinator = readyCoordinator()
        let open = try open("a", in: &coordinator)
        coordinator.beginClosing()
        XCTAssertFalse(coordinator.acceptsEdits)
        XCTAssertEqual(coordinator.acknowledgeReply(open.id), open)
        coordinator.selected()
        XCTAssertNil(coordinator.advance(to: "b"))
        XCTAssertNil(coordinator.beginCommand(.open, sheet: "b"))
    }

    // MARK: - Sheets that come and go

    func testASheetOpensOnceItIsDrawn() {
        var coordinator = readyCoordinator()
        coordinator.undrawn = ["new"]
        XCTAssertNil(coordinator.advance(to: "new"))
        XCTAssertNil(coordinator.active)
        coordinator.undrawn = []
        XCTAssertEqual(coordinator.advance(to: "new"), .open("new"))
    }

    func testTheEditorOfASheetThatIsGoneFinishesBeforeTheOneInItsPlaceOpens() throws {
        var coordinator = try opened("gone")
        try finish("gone", for: "next", in: &coordinator)
        XCTAssertEqual(coordinator.advance(to: "next"), .open("next"))
    }

    func testASheetThatIsGoneBeforeItOpenedIsNoFailure() throws {
        var coordinator = readyCoordinator()
        let command = try open("gone", in: &coordinator)
        XCTAssertNil(coordinator.advance(to: "next"))
        XCTAssertEqual(coordinator.acknowledgeReply(command.id), command)
        coordinator.openOvertaken(command)
        XCTAssertEqual(coordinator.advance(to: "next"), .open("next"))
    }

    func testABookWithoutAnySheetLeavesTheEditorEmpty() throws {
        var coordinator = try opened("last")
        try finish("last", for: nil, in: &coordinator)
        XCTAssertNil(coordinator.advance(to: nil))
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(to: "first"), .open("first"))
    }
}
