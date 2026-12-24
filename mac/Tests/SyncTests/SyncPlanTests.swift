import XCTest
@testable import ImageFlowSyncSchedule

/// When the next sync is due, by the times of mac/README.md.
final class SyncPlanTests: XCTestCase {
    /// A plan whose first sync ended at 0.
    private func synced() -> SyncPlan {
        var plan = SyncPlan(SyncTiming())
        XCTAssertNil(plan.next)
        plan.opened()
        XCTAssertEqual(plan.next?.at, -.infinity)
        plan.began(plan.next!, 0)
        plan.succeeded(0)
        return plan
    }

    func testThePoll() {
        var plan = synced()
        XCTAssertEqual(plan.next, .init(at: 60, isForSave: false))
        plan.becameActive(3)
        XCTAssertEqual(plan.next, .init(at: 15, isForSave: false), "it has only just been synced")
        plan.isSlow = true
        XCTAssertEqual(plan.next?.at, 60)
        plan.becameActive(5)
        XCTAssertEqual(plan.next?.at, -.infinity)
    }
    func testASaveWaitsForTheBookToRest() {
        var plan = synced()
        plan.saved(10)
        XCTAssertEqual(plan.next, .init(at: 18, isForSave: true))
        plan.saved(16)
        XCTAssertEqual(plan.next, .init(at: 24, isForSave: true))
        // Not for ever, and no poll in between.
        for time in stride(from: 20.0, through: 68, by: 4) { plan.saved(time) }
        XCTAssertEqual(plan.next, .init(at: 70, isForSave: true))
        plan.began(plan.next!, 70)
        XCTAssertEqual(plan.next?.at, 60, "the poll was put off")
        plan.saved(80)
        plan.agentFinished(80)
        XCTAssertEqual(plan.next, .init(at: 81.5, isForSave: true))
    }
    func testNotificationsOfOneMomentAreOne() {
        var plan = synced()
        plan.remoteChanged(10)
        plan.remoteChanged(10.9)
        XCTAssertEqual(plan.next, .init(at: 11, isForSave: false))
        // A save that is due with it is sent by the same sync.
        plan.saved(3)
        plan.began(plan.next!, 11)
        plan.succeeded(11)
        XCTAssertEqual(plan.next?.at, 71)
    }
    func testFailuresBackOff() {
        var plan = synced(), now: TimeInterval = 100
        for wait in [30.0, 60, 120, 240, 480, 900, 900] {
            plan.failed(now)
            XCTAssertEqual(plan.next, .init(at: now + wait, isForSave: false))
            plan.saved(now + 1)
            plan.becameActive(now + 10)
            plan.remoteChanged(now + 10)
            XCTAssertEqual(plan.next, .init(at: now + wait, isForSave: false), "nothing but the network ends it")
            now += wait
            plan.began(plan.next!, now)
        }
        plan.failed(now, retryAfter: 2000)
        XCTAssertEqual(plan.next?.at, now + 2000)
        plan.resumed()
        XCTAssertEqual(plan.next?.at, -.infinity)
        plan.began(plan.next!, now)
        plan.failed(now)
        XCTAssertEqual(plan.next?.at, now + 30)
    }
    func testAFullRemote() {
        var plan = synced()
        plan.hasNoRoom(100)
        XCTAssertEqual(plan.next?.at, 1000)
        plan.saved(200)
        XCTAssertEqual(plan.next, .init(at: 208, isForSave: true))
        plan.began(plan.next!, 208)
        plan.hasNoRoom(208)
        plan.becameActive(300)
        XCTAssertEqual(plan.next?.at, -.infinity)
    }
    func testNothingWithoutANetworkButWhatTheUserAsksFor() {
        var plan = synced()
        plan.isOnline = false
        plan.saved(10)
        plan.becameActive(10)
        XCTAssertNil(plan.next)
        plan.asked()
        XCTAssertNotNil(plan.next)
        plan.began(plan.next!, 11)
        plan.failed(11)
        XCTAssertNil(plan.next)
        plan.isOnline = true
        plan.resumed()
        XCTAssertEqual(plan.next?.at, -.infinity)
    }
    func testAStoppedBook() {
        var plan = synced()
        plan.stop()
        plan.opened()
        plan.saved(10)
        plan.remoteChanged(10)
        plan.resumed()
        XCTAssertNil(plan.next)
        plan.asked()
        XCTAssertEqual(plan.next?.at, -.infinity)
    }
    func testOriginals() {
        var plan = synced()
        XCTAssertTrue(plan.mayMoveOriginals)
        plan.originalsFailed(0, isFull: false)
        XCTAssertEqual(plan.next, .init(at: 30, isForSave: false))
        XCTAssertFalse(plan.mayMoveOriginals, "a sync of an edit does not try them again")
        plan.began(plan.next!, 30)
        XCTAssertTrue(plan.mayMoveOriginals)
        plan.succeeded(30)
        XCTAssertEqual(plan.next?.at, 90)
        plan.originalsFailed(30, isFull: false)
        XCTAssertEqual(plan.next?.at, 90)
        plan.originalsMoved()
        plan.originalsFailed(30, isFull: true)
        plan.resumed()
        XCTAssertFalse(plan.mayMoveOriginals)
        plan.asked()
        XCTAssertTrue(plan.mayMoveOriginals)
    }
}
