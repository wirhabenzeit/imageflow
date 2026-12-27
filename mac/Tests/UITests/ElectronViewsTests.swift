import XCTest
@testable import ImageFlowUI

/// `Fixtures/Electron` was written by Electron 45 with the origin and the keys of the app: older entries are in a compressed table, the last changes in the log.
@MainActor
final class ElectronViewsTests: XCTestCase {
    private let electron = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/Electron", isDirectory: true)

    func testHowTheWindowsOfTheElectronAppWereIsTakenOverOnceAndNeverOverAChoiceMadeHere() throws {
        let suite = "imageflow-views-" + UUID().uuidString, store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        store.set("compact", forKey: "panels.sidebar.mode")
        let files = electron.appendingPathComponent("Local Storage/leveldb"), names = try FileManager.default.contentsOfDirectory(atPath: files.path).sorted()
        let before = try names.map { try Data(contentsOf: files.appendingPathComponent($0)) }
        let views = ElectronViews(store)
        XCTAssertFalse(views.takeOver(from: electron.appendingPathComponent("nowhere")))
        XCTAssertTrue(views.takeOver(from: electron))

        XCTAssertEqual(store.string(forKey: "panels.sidebar.mode"), "compact", "chosen here")
        XCTAssertEqual(store.double(forKey: "panels.sidebar.size"), 333, "the last change, not the older one in the table")
        XCTAssertEqual(store.string(forKey: "panels.inspector.mode"), "hidden")
        XCTAssertEqual(store.string(forKey: "panels.assets.mode"), "compact")
        XCTAssertTrue(views.hidesCover("book-a"))
        XCTAssertTrue(views.hidesCover("Köln → Wien"), "UTF-16")
        XCTAssertFalse(views.hidesCover("book-b"))
        let view = try XCTUnwrap(views.photoView("book-a"))
        XCTAssertEqual([view.photoSort.rawValue, view.grouping.rawValue, view.textSort.rawValue], ["name", "gap", "name"])
        XCTAssertEqual([view.gapMinutes, Int(view.height ?? 0)], [45, 210])
        XCTAssertEqual([view.showCaptureTime, view.showSourceIndicators], [true, false])
        XCTAssertEqual(view.hiddenMarks, [.stars])
        XCTAssertEqual(views.photoView("book-b")?.photoSort, .importOrder)

        store.set("expanded", forKey: "panels.inspector.mode")
        XCTAssertFalse(views.takeOver(from: electron))
        XCTAssertEqual(store.string(forKey: "panels.inspector.mode"), "expanded")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.path).sorted(), names)
        XCTAssertEqual(try names.map { try Data(contentsOf: files.appendingPathComponent($0)) }, before, "nothing is written there")
    }
}
