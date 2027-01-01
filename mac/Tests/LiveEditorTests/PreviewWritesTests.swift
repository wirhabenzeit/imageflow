import Foundation
import ImageFlowLiveEditor
import XCTest

/// Two pages of a preview pass and a capture of the live sheet write previews at the same time.
final class PreviewWritesTests: XCTestCase {
    private let live = URL(fileURLWithPath: "/previews/live.png"), other = URL(fileURLWithPath: "/previews/other.png")

    func testAWriteOfAnotherSheetLeavesACaptureTheLatest() {
        var writes = PreviewWrites()
        let drawn = writes.begin(live, by: .pass), captured = writes.begin(live, by: .capture)
        // The other page of the pass comes to its next sheet before the first one is back from the disk.
        let next = writes.begin(other, by: .pass)
        XCTAssertFalse(writes.isLatest(drawn), "the capture replaced it")
        XCTAssertTrue(writes.isCaptured(live))
        XCTAssertTrue(writes.isLatest(captured))
        XCTAssertTrue(writes.isLatest(next))
        XCTAssertFalse(writes.isCaptured(other))
    }

    func testALaterPreviewOfTheSameSheetReplacesTheCapture() {
        var writes = PreviewWrites()
        let captured = writes.begin(live, by: .capture), drawn = writes.begin(live, by: .pass)
        XCTAssertFalse(writes.isLatest(captured))
        XCTAssertTrue(writes.isLatest(drawn))
        XCTAssertFalse(writes.isCaptured(live))
    }
}
