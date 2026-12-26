import XCTest
@testable import ImageFlowUI

final class LogAndProgressTests: XCTestCase {
    func testALogHasALineForEachThingAndStartsAgainWhenItIsLarge() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-log-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = LogFile(folder: folder, name: "app", maximumBytes: 120), date = Date(timeIntervalSince1970: 1_767_225_600.25)
        log.note("quit: closing\n 2 books …", at: date)
        log.finish()
        XCTAssertEqual(try String(contentsOf: log.file, encoding: .utf8), "2026-01-01T00:00:00.250Z quit: closing 2 books …\n")
        log.note(String(repeating: "x", count: 60), at: date)
        log.finish()
        let former = folder.appendingPathComponent("app.1.log")
        XCTAssertTrue(try String(contentsOf: former, encoding: .utf8).hasSuffix("2 books …\n"))
        XCTAssertEqual(try String(contentsOf: log.file, encoding: .utf8).split(separator: "\n").count, 1)
    }

    func testWhatRunsAtTheSameTimeCountsTogether() {
        var all = CombinedProgress()
        XCTAssertNil(all.share)
        all.update("export", done: nil, total: nil)
        XCTAssertNil(all.share)
        all.update("export", done: 1, total: 4)
        XCTAssertEqual(all.share, 0.25)
        // A stage that is not counted keeps the share.
        all.update("export", done: nil, total: nil)
        XCTAssertEqual(all.share, 0.25)
        all.update("download", done: 20, total: 12)
        XCTAssertEqual(all.share, 13.0 / 16)
        all.finish("export")
        XCTAssertEqual(all.share, 1)
        all.finish("download")
        XCTAssertNil(all.share)
    }
}
