import XCTest
@testable import ImageFlowDocument

final class DocumentCoordinatorTests: XCTestCase {
    private func begin(_ action: DocumentCoordinator.Operation, _ sheet: Int, in coordinator: inout DocumentCoordinator) throws -> DocumentCoordinator.Command {
        try XCTUnwrap(coordinator.beginCommand(action, sheet: sheet))
    }
    /// With this sheet in the editor.
    private func opened(_ sheet: Int) throws -> DocumentCoordinator {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        XCTAssertEqual(coordinator.select(sheet), [.openSheet(sheet)])
        let open = try begin(.open, sheet, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(open.id), open)
        XCTAssertEqual(coordinator.openSucceeded(open), [])
        return coordinator
    }

    func testNothingOpensBeforeTheBookDoes() {
        var coordinator = DocumentCoordinator()
        XCTAssertEqual(coordinator.select(1), [])
        coordinator.bookOpened()
        XCTAssertEqual(coordinator.advance(), [.openSheet(1)])
    }

    // MARK: Selections

    func testOnlyTheLastOfSelectionsDuringAnOpenOpens() throws {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        XCTAssertEqual(coordinator.select(0), [.openSheet(0)])
        let open = try begin(.open, 0, in: &coordinator)
        for sheet in 1...3 { XCTAssertEqual(coordinator.select(sheet), []) }
        XCTAssertEqual(coordinator.acknowledgeReply(open.id), open)
        XCTAssertNil(coordinator.acknowledgeReply(open.id), "a second answer")
        XCTAssertEqual(coordinator.openSucceeded(open), [.finishSheet(0)])
        let finish = try begin(.finish, 0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(3)])
        XCTAssertEqual(coordinator.active, 3)
    }

    func testOnlyTheLastOfSelectionsDuringAFinishOpens() throws {
        var coordinator = try opened(0)
        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish = try begin(.finish, 0, in: &coordinator)
        XCTAssertEqual(coordinator.select(2), [])
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(2)])
    }

    func testACaptureHoldsBackTheNextSheet() throws {
        var coordinator = try opened(0)
        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish = try begin(.finish, 0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertTrue(coordinator.beginCapture())
        XCTAssertEqual(coordinator.blockingID, finish.id)
        XCTAssertNil(coordinator.beginCommand(.open, sheet: 1))
        XCTAssertEqual(coordinator.advance(), [])
        XCTAssertEqual(coordinator.completeCapture(), [.openSheet(1)])
        XCTAssertNil(coordinator.blockingID)
    }

    func testASheetOpensOnceItIsDrawn() {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        coordinator.undrawn = [1]
        XCTAssertEqual(coordinator.select(1), [])
        coordinator.undrawn = []
        XCTAssertEqual(coordinator.advance(), [.openSheet(1)])
    }

    // MARK: Failures

    func testASheetThatCannotBeFinishedStaysUntilTheNextSelection() throws {
        var coordinator = try opened(0)
        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
        let finish = try begin(.finish, 0, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.fail(finish, message: "Save failed"), [.report("Save failed")])
        XCTAssertEqual(coordinator.active, 0, "with what was typed there")
        XCTAssertEqual(coordinator.advance(), [], "not again and again")
        XCTAssertEqual(coordinator.select(1), [.finishSheet(0)])
    }

    func testASheetThatDidNotOpenCanBeSelectedAgain() throws {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        XCTAssertEqual(coordinator.select(0), [.openSheet(0)])
        XCTAssertEqual(coordinator.openFailed(0, message: "No editor"), [.report("No editor")])
        XCTAssertNil(coordinator.active)
        XCTAssertEqual(coordinator.advance(), [])
        XCTAssertEqual(coordinator.select(0), [.openSheet(0)])
        let open = try begin(.open, 0, in: &coordinator)
        XCTAssertEqual(coordinator.fail(open, message: "No answer"), [.report("No answer")])
        coordinator.bookLoaded()
        XCTAssertEqual(coordinator.advance(), [.openSheet(0)], "the book was drawn again")
    }

    // MARK: Closing

    func testNothingOpensInAClosingWindow() throws {
        var coordinator = try opened(0)
        coordinator.close()
        XCTAssertFalse(coordinator.isOpen)
        XCTAssertEqual(coordinator.select(1), [])
        XCTAssertEqual(coordinator.advance(), [])
        XCTAssertNil(coordinator.beginCommand(.finish, sheet: 0))
    }

    // MARK: The sheets change

    func testAMovedSheetKeepsItsEditor() throws {
        var coordinator = try opened(1)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        XCTAssertEqual(coordinator.active, 2)
        XCTAssertEqual(coordinator.advance(), [])
    }

    func testAGoneSheetFinishesItsEditorAndOpensTheSheetNowInItsPlace() throws {
        var coordinator = try opened(1)
        coordinator.sheetsChanged(selected: 1, place: { $0 == 1 ? nil : $0 == 0 ? 0 : 1 })
        XCTAssertEqual(coordinator.advance(), [.finishSheet(1)])
        let finish = try begin(.finish, 1, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(1)])
    }

    func testASheetThatMovesWhileItOpensOpensAgain() throws {
        var coordinator = DocumentCoordinator()
        coordinator.bookOpened()
        XCTAssertEqual(coordinator.select(1), [.openSheet(1)])
        let open = try begin(.open, 1, in: &coordinator)
        coordinator.sheetsChanged(selected: 2, place: { [0, 2, 1][$0] })
        let answered = try XCTUnwrap(coordinator.acknowledgeReply(open.id))
        XCTAssertEqual(coordinator.openSucceeded(answered), [.finishSheet(2)])
        let finish = try begin(.finish, 2, in: &coordinator)
        XCTAssertEqual(coordinator.acknowledgeReply(finish.id), finish)
        XCTAssertEqual(coordinator.finishSucceeded(finish), [.openSheet(2)])
    }
}
