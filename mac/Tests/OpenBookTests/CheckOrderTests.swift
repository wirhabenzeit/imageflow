import XCTest
@testable import ImageFlowOpenBook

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

    /// A user asks for a check of the book as it is, and one is begun for them.
    private func ask(_ state: String, _ inputs: String = "") throws -> Order.Run {
        guard case .begun(let run) = order.ask(of: state, inputs: inputs, since: order.changes) else { throw CocoaError(.featureUnsupported) }
        return run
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

    /// The template may not reach its sites any more: also a check that the user asked for ends, and its report is not taken.
    func testWithdrawnSitesEndEveryCheck() throws {
        order.changed(at: 0, quiet: 4)
        let own = try XCTUnwrap(order.beginDue(at: 4))
        order.withdrawn()
        XCTAssertFalse(order.isRunning(own))
        let asked = try ask("a")
        order.withdrawn()
        order.finished(asked, "with its sites", isLasting: true)
        XCTAssertNil(order.report)
        XCTAssertNotEqual(try ask("a"), asked, "They get another one")
    }

    /// Whoever it was begun for, in whichever window.
    func testWhoAsksGetsTheCheckThatRunsOfTheSameBook() throws {
        order.changed(at: 0, quiet: 4)
        let own = try XCTUnwrap(order.beginDue(at: 4))
        XCTAssertFalse(order.isKnown(own, "a", inputs: "drawn"))
        XCTAssertEqual(order.ask(of: "a", inputs: "drawn", since: order.changes), .joined(try XCTUnwrap(order.running)))
        XCTAssertTrue(order.isRunning(own))
        // It is theirs now: an edit does not end it, and it is not put off.
        order.outdated()
        XCTAssertTrue(order.isRunning(own))
        guard case .joined = order.ask(of: "a", inputs: "drawn", since: order.changes) else { return XCTFail("It still reads the same") }
        // A picture came that is not drawn yet, or the book is another one: they get the next one.
        guard case .waits(let current) = order.ask(of: "a", inputs: "a picture more", since: order.changes), case .waits = order.ask(of: "b", inputs: "drawn", since: order.changes) else { return XCTFail("It is of another book") }
        XCTAssertEqual(current.id, own.id)
        order.finished(own, "A", isLasting: true)
        XCTAssertEqual(order.report, "A")
        // What was said is never the answer.
        _ = try ask("a")
    }

    func testACheckOfAnotherBookThatNobodyAskedForMakesRoom() throws {
        order.changed(at: 0, quiet: 4)
        let own = try XCTUnwrap(order.beginDue(at: 4)), asked = try ask("a")
        XCTAssertFalse(order.isRunning(own), "It did not know yet what it is of")
        XCTAssertTrue(order.isRunning(asked))
    }

    func testACheckThatIsPutOffIsDueAtOnce() throws {
        order.changed(at: 0, quiet: 4)
        let own = try XCTUnwrap(order.beginDue(at: 4))
        order.postponed(own, at: 5)
        XCTAssertNil(order.running)
        XCTAssertNotNil(order.beginDue(at: 5))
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

    func testACheckByHandAlwaysRunsAndToItsEnd() throws {
        try check("a", says: "A")
        let run = try ask("a")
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
        let run = try ask("c")
        order.printed("late", state: "a")
        XCTAssertTrue(order.isRunning(run))
        XCTAssertEqual(order.report, "half")
    }
}
