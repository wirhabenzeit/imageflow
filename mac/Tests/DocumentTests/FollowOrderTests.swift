import XCTest
@testable import ImageFlowDocument

final class FollowOrderTests: XCTestCase {
    private func send(_ order: FollowOrder, file: StaticString = #filePath, line: UInt = #line) throws -> FollowOrder.Send {
        guard case .send(let send) = order.next() else {
            XCTFail("\(order.next())", file: file, line: line)
            throw CancellationError()
        }
        return send
    }

    func testTheBookAsOpenedIsSentWithoutAReload() throws {
        var order = FollowOrder(opened: 4)
        let first = try send(order)
        XCTAssertEqual(first, .init(number: 4, reload: false, approvals: false))
        order.took(first, drawing: "a")
        XCTAssertEqual(order.next(), .wait)
    }

    func testOnlyTheNewestBookIsSentAndAnOlderOneIsNoNews() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        order.heard(2, needsReload: false)
        order.heard(5, needsReload: false)
        order.heard(3, needsReload: true)
        XCTAssertEqual(try send(order), .init(number: 5, reload: false, approvals: false))
    }

    func testAReloadWaitsForTheDiskAndCoversWhatCameBefore() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        order.heard(2, needsReload: true)
        order.heard(3, needsReload: false)
        XCTAssertEqual(order.next(), .save)
        // An edit that came while the book was saved is not on the disk.
        order.heard(4, needsReload: false)
        order.saved(3)
        XCTAssertEqual(order.next(), .save)
        order.saved(4)
        let reload = try send(order)
        XCTAssertTrue(reload.reload)
        order.took(reload, drawing: "b")
        order.heard(5, needsReload: false)
        XCTAssertFalse(try send(order).reload)
    }

    func testABookThatCannotBeSavedIsShownWithoutAReloadWhichFollowsLater() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        order.heard(2, needsReload: true)
        order.couldNotSave()
        let partly = try send(order)
        XCTAssertFalse(partly.reload)
        order.took(partly, drawing: "b")
        XCTAssertEqual(order.next(), .wait)
        order.saved(2)
        XCTAssertEqual(try send(order), .init(number: 2, reload: true, approvals: false))
    }

    func testALinkedTextThatChangedIsReadWithTheSameBook() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        XCTAssertEqual(order.next(), .wait)
        order.readAgain()
        XCTAssertEqual(order.shows(1), true)
        let next = try send(order)
        XCTAssertEqual(next, .init(number: 1, reload: true, approvals: false))
        order.took(next, drawing: "b")
        XCTAssertEqual(order.next(), .wait)
    }
    func testARefusedBookIsNotSentAgainAndTheNextBringsTheApprovals() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        order.heard(2, needsReload: true)
        order.saved(2)
        order.refused(try send(order), "Refused.")
        XCTAssertEqual(order.next(), .wait)
        order.heard(3, needsReload: false)
        order.saved(3)
        // The reload is still owed.
        let next = try send(order)
        XCTAssertEqual(next, .init(number: 3, reload: true, approvals: true))
        order.took(next, drawing: "b")
        XCTAssertEqual(order.next(), .wait)
    }

    func testChangedApprovalsAreSentWithTheSameBookAlsoAfterARefusal() throws {
        var order = FollowOrder(opened: 1)
        order.refused(try send(order), "Refused.")
        XCTAssertEqual(order.next(), .wait)
        order.approvalsChanged()
        XCTAssertEqual(try send(order), .init(number: 1, reload: false, approvals: true))
    }

    func testWhatChangesWhileABookIsSentIsSentAfterIt() throws {
        var order = FollowOrder(opened: 1)
        order.approvalsChanged()
        let first = try send(order)
        order.began()
        order.approvalsChanged()
        order.readAgain()
        order.took(first, drawing: "a")
        let second = try send(order)
        XCTAssertEqual(second, .init(number: 1, reload: true, approvals: true))
        order.began()
        order.took(second, drawing: "b")
        XCTAssertEqual(order.next(), .wait)
        // One that was refused may be taken with it.
        order.approvalsChanged()
        order.began()
        order.approvalsChanged()
        order.refused(second, "No")
        let third = try send(order)
        order.began()
        order.refused(third, "No")
        XCTAssertEqual(order.next(), .wait)
    }
    func testAnAnswerOfAnOlderDrawingIsNotCurrent() throws {
        var order = FollowOrder(opened: 1)
        order.took(try send(order), drawing: "a")
        order.drew("a, again", 1)
        XCTAssertTrue(order.isCurrent("a") && order.isCurrent("a, again"))
        order.heard(2, needsReload: false)
        XCTAssertTrue(order.isCurrent("a"), "the service has not followed yet")
        order.took(try send(order), drawing: "b")
        XCTAssertFalse(order.isCurrent("a") || order.isCurrent("a, again"))
        XCTAssertTrue(order.isCurrent("b") && order.isCurrent("not heard of"))
    }

    func testWhoWaitsForABookIsToldWhenItWasRefusedAndWhy() throws {
        var order = FollowOrder(opened: 1)
        XCTAssertNil(order.shows(1), "it is still to be sent")
        order.took(try send(order), drawing: "a")
        XCTAssertEqual(order.shows(1), true)
        XCTAssertNil(order.shows(2), "not heard of yet")
        order.heard(2, needsReload: false)
        XCTAssertNil(order.shows(2))
        order.refused(try send(order), "The template has an error.")
        // An export would print book 1.
        XCTAssertEqual(order.shows(2), false)
        XCTAssertEqual(order.shows(1), true)
        XCTAssertEqual(order.problem, "The template has an error.")
        // The next one brings what 2 had.
        order.heard(3, needsReload: false)
        XCTAssertNil(order.shows(2))
        order.took(try send(order), drawing: "b")
        XCTAssertEqual(order.shows(2), true)
        XCTAssertNil(order.problem)
    }
}
