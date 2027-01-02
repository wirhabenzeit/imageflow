import Foundation
import ImageFlowAppSupport
import XCTest

final class WorkNoticeTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    func testOnlyWhatTookLongAndEndsBehindAnotherAppIsSaid() {
        func says(_ kind: WorkNoticeRule.Kind, after seconds: TimeInterval, isInFront: Bool = false, _ notice: WorkNotice? = .pdfSaved) -> Bool {
            var rule = WorkNoticeRule()
            rule.began("a", kind, at: start)
            defer { XCTAssertFalse(rule.isRunning("a")) }
            return rule.ended("a", notice, at: start + seconds, isInFront: isInFront)
        }
        XCTAssertEqual([says(.job, after: 9), says(.job, after: 10), says(.job, after: 100, isInFront: true), says(.job, after: 100, nil)], [false, true, false, false])
        XCTAssertEqual([says(.sync, after: 30), says(.sync, after: 60)], [false, true], "A sync that comes by itself is short")
        var rule = WorkNoticeRule()
        XCTAssertFalse(rule.ended("never begun", .pdfSaved, at: start + 100, isInFront: false))
    }

    func testTheSameIsSaidOnceUntilTheUserHasBeenThere() {
        var rule = WorkNoticeRule()
        func run(_ notice: WorkNotice) -> Bool {
            rule.began("sync", .sync, at: start)
            // It began then, whatever is told of it later.
            rule.began("sync", .sync, at: start + 90)
            return rule.ended("sync", notice, at: start + 100, isInFront: false)
        }
        XCTAssertEqual([run(.syncFailed), run(.syncFailed), run(.synced), run(.synced), run(.syncFailed)], [true, false, true, false, true])
        rule.cameToFront()
        XCTAssertTrue(run(.syncFailed))
        // A question comes before the end, and does not end the work.
        rule.began("export", .job, at: start)
        XCTAssertTrue(rule.waits("export", .pdfHasProblems, at: start + 20, isInFront: false))
        XCTAssertTrue(rule.isRunning("export"))
        XCTAssertTrue(rule.ended("export", .pdfSaved, at: start + 30, isInFront: false))
    }
}
