import ImageFlowOpenBook
import XCTest

/// How the log of the tiles comes together, from the choice of a sheet to its tiles on screen.
final class TileClockTests: XCTestCase {
    func testStepsComeInOrderAndInTime() {
        var clock = TileClock(sheet: 3)
        clock.mark("asked")
        clock.mark("begun")
        clock.mark("pictured")
        XCTAssertEqual(clock.steps.map(\.name), ["asked", "begun", "pictured"])
        // No step is before the one before it, and none is in the future.
        XCTAssertTrue(zip(clock.steps, clock.steps.dropFirst()).allSatisfy { $0.at <= $1.at })
        XCTAssertLessThanOrEqual(clock.steps.last?.at ?? 0, clock.milliseconds)
        XCTAssertFalse(clock.isDone)
    }

    func testFinishIsKeptAndFurtherMarksAreIgnored() {
        var clock = TileClock(sheet: 0)
        clock.mark("asked")
        clock.finish(cached: false, page: "tiles 12, tsc 45")
        XCTAssertTrue(clock.isDone)
        XCTAssertFalse(clock.isCached)
        XCTAssertEqual(clock.steps.last?.name, "shown")
        let atEnd = clock.steps

        clock.mark("late")
        clock.finish(cached: true)
        XCTAssertEqual(clock.steps.map(\.name), atEnd.map(\.name), "a second finish changes nothing")
        XCTAssertEqual(clock.steps.map(\.at), atEnd.map(\.at), "a second finish changes nothing")
        XCTAssertFalse(clock.isCached, "the first finish is the one that counts")
    }
}
