import XCTest
@testable import ImageFlowDocument

/// Which check of the book runs, which is useless, and which need not run at all.
final class CheckOrderTests: XCTestCase {
    private typealias Order = CheckOrder<String, String>
    private var order = Order()

    /// The book becomes `state` and is checked by itself. False if its report was known.
    @discardableResult
    private func check(_ state: String, says report: String, isLasting: Bool = true) throws -> Bool {
        order.changed(at: 0, quiet: 4)
        let run = try XCTUnwrap(order.beginDue(at: 4))
        if order.isKnown(run, state) { return false }
        order.finished(run, report, isLasting: isLasting)
        return true
    }

    func testEditsInARowShareOneCheck() {
        order.changed(at: 0, quiet: 4)
        order.changed(at: 2.5, quiet: 4)
        XCTAssertNil(order.beginDue(at: 6.4))
        XCTAssertFalse(order.isDue(at: 6.4))
        XCTAssertTrue(order.isDue(at: 6.5))
        XCTAssertNotNil(order.beginDue(at: 6.5))
        XCTAssertNil(order.beginDue(at: 20), "nothing changed since")
    }

    func testAChangeEndsTheRunningCheckAndOneFollows() throws {
        order.changed(at: 0, quiet: 4)
        let first = try XCTUnwrap(order.beginDue(at: 4))
        XCTAssertFalse(order.isKnown(first, "a"))
        order.outdated()
        XCTAssertFalse(order.isRunning(first))
        XCTAssertNil(order.beginDue(at: 5), "the next one waits for its book")
        order.changed(at: 5, quiet: 4)
        // It had ended when it was told to stop.
        order.finished(first, "old", isLasting: true)
        XCTAssertNil(order.report)
        let second = try XCTUnwrap(order.beginDue(at: 9))
        XCTAssertFalse(order.isKnown(second, "b"))
        order.finished(second, "new", isLasting: true)
        XCTAssertEqual(order.report, "new")
        XCTAssertNil(order.beginDue(at: 20))
        XCTAssertTrue(try check("a", says: "A"), "the stopped check says nothing of its book")
    }

    /// The template may not reach its sites any more: also a check that the user asked for ends, and they get another.
    func testWithdrawnSitesEndEveryCheck() throws {
        XCTAssertFalse(order.withdrawn())
        order.changed(at: 0, quiet: 4)
        let own = try XCTUnwrap(order.beginDue(at: 4))
        XCTAssertFalse(order.withdrawn())
        XCTAssertFalse(order.isRunning(own))
        let asked = try XCTUnwrap(order.beginByHand())
        XCTAssertFalse(order.isKnown(asked, "a"))
        XCTAssertTrue(order.withdrawn())
        order.finished(asked, "with its sites", isLasting: true)
        XCTAssertNil(order.report)
        XCTAssertNotNil(order.beginByHand())
    }

    func testAChangeWhileACheckIsPreparedEndsItToo() throws {
        order.changed(at: 0, quiet: 4)
        let run = try XCTUnwrap(order.beginDue(at: 4))
        order.outdated()
        XCTAssertFalse(order.isKnown(run, "a"))
        XCTAssertFalse(order.isRunning(run))
    }

    func testABookCheckedBeforeIsNotCheckedAgain() throws {
        XCTAssertTrue(try check("a", says: "A"))
        XCTAssertTrue(try check("b", says: "B"))
        XCTAssertFalse(try check("a", says: "never"))
        XCTAssertEqual(order.report, "A")
        XCTAssertNil(order.running)
        XCTAssertFalse(try check("b", says: "never"))
        XCTAssertEqual(order.report, "B")
    }

    func testAReportThatMayChangeIsNotKept() throws {
        XCTAssertTrue(try check("a", says: "no map", isLasting: false))
        XCTAssertEqual(order.report, "no map")
        XCTAssertTrue(try check("a", says: "A"))
        XCTAssertFalse(try check("a", says: "never"))
    }

    func testTheReportsNotUsedForLongestGo() throws {
        for index in 0..<Order.mostKnown { try check("\(index)", says: "\(index)") }
        XCTAssertFalse(try check("0", says: "never"))
        try check("one more", says: "one more")
        XCTAssertFalse(try check("0", says: "never"))
        XCTAssertTrue(try check("1", says: "again"))
    }

    func testACheckByHandAlwaysRunsAndToItsEnd() throws {
        try check("a", says: "A")
        let run = try XCTUnwrap(order.beginByHand())
        XCTAssertFalse(order.isKnown(run, "a"))
        order.changed(at: 10, quiet: 4)
        XCTAssertTrue(order.isRunning(run))
        XCTAssertNil(order.beginDue(at: 14), "the next one waits for it")
        order.finished(run, "by hand", isLasting: true)
        XCTAssertEqual(order.report, "by hand")
        let next = try XCTUnwrap(order.beginDue(at: 15))
        // The book changed under the check: nobody knows which one it saw.
        XCTAssertFalse(order.isKnown(next, "a"))
    }

    func testACheckByHandReplacesWhatWasKnownAndTheOneThatRunsByItself() throws {
        order.changed(at: 0, quiet: 4)
        let automatic = try XCTUnwrap(order.beginDue(at: 4))
        let first = try XCTUnwrap(order.beginByHand())
        XCTAssertFalse(order.isRunning(automatic))
        XCTAssertNil(order.beginByHand())
        XCTAssertTrue(order.isAskedAgain)
        XCTAssertFalse(order.isKnown(first, "a"))
        order.finished(first, "one", isLasting: true)
        let second = try XCTUnwrap(order.beginByHand())
        XCTAssertFalse(order.isAskedAgain)
        XCTAssertFalse(order.isKnown(second, "a"))
        order.finished(second, "two", isLasting: true)
        XCTAssertFalse(try check("a", says: "never"))
        XCTAssertEqual(order.report, "two")
    }

    func testACheckThatCouldNotBeMadeLeavesTheReport() throws {
        try check("a", says: "A")
        order.changed(at: 0, quiet: 1)
        order.gaveUp(try XCTUnwrap(order.beginDue(at: 1)))
        XCTAssertNil(order.running)
        order.changed(at: 0, quiet: 1)
        let run = try XCTUnwrap(order.beginDue(at: 1))
        order.stopped()
        XCTAssertFalse(order.isRunning(run))
        XCTAssertEqual(order.report, "A")
    }

    func testWhatAPrintFoundIsTheReportOfItsBookAndNoCheckFollows() throws {
        try check("a", says: "A")
        XCTAssertEqual(order.report(of: "a"), "A")
        order.changed(at: 0, quiet: 4)
        order.printed("printed", state: "a")
        XCTAssertFalse(order.isDue(at: 9))
        XCTAssertEqual(order.report, "printed")
        try check("b", says: "B")
        XCTAssertFalse(try check("a", says: "never"))
        XCTAssertEqual(order.report, "printed")
        // Of a book nobody checked it says too little: a check follows.
        order.changed(at: 0, quiet: 4)
        order.printed("half", state: nil)
        XCTAssertEqual(order.report, "half")
        XCTAssertTrue(order.isDue(at: 4))
        // What the user asked for goes on.
        let run = try XCTUnwrap(order.beginByHand())
        order.printed("late", state: "a")
        XCTAssertTrue(order.isRunning(run))
        XCTAssertEqual(order.report, "half")
    }
}
