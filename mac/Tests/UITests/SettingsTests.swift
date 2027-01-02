import ImageFlowSettings
import ImageFlowSyncSetup
import ImageFlowUIChecks
import XCTest
@testable import ImageFlowUI

final class SettingsTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-settings-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    func testADamagedFileOutlivesTheChoiceOfAnAppearance() throws {
        let settings = NativeSettings(userData: folder) { _ in }, damaged = Data(#"{"sync":{"kind":"icloud"},"#.utf8)
        try damaged.write(to: settings.file)
        try settings.set(appearance: .dark)
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).contains { try Data(contentsOf: $0) == damaged })
    }

    func testTheEngineThatShowsBooks() throws {
        let settings = NativeSettings(userData: folder)
        XCTAssertFalse(settings.showsBooksWithWebKit)
        try settings.set(showsBooksWithWebKit: true)
        XCTAssertTrue(NativeSettings(userData: folder).showsBooksWithWebKit)
        try settings.set(showsBooksWithWebKit: false)
        XCTAssertFalse(NativeSettings(userData: folder).showsBooksWithWebKit)
        XCTAssertFalse(settings.notifiesOfLongWork, "Only for who wants them")
        try settings.set(notifiesOfLongWork: true)
        XCTAssertTrue(NativeSettings(userData: folder).notifiesOfLongWork)
        try Data(#"{"showsBooksWithWebKit":"yes"}"#.utf8).write(to: settings.file)
        XCTAssertFalse(settings.showsBooksWithWebKit)
        XCTAssertTrue(PlatformCapabilities.macOS.choosesEngine)
        XCTAssertFalse(PlatformCapabilities.iPadOS.choosesEngine)
    }

    /// A folder as the storage is for tests and development (docs/decisions/0012): a release offers iCloud alone.
    @MainActor
    func testAReleaseOffersNoFolderToSyncThrough() {
        let state = AppSettingsState()
        var chosen: [AppSettingsState.SyncChoice] = []
        state.onChooseSync = { chosen.append($0) }
        var syncing = AppSettingsState.Syncing()
        syncing.canChooseICloud = true
        state.readSyncing = { syncing }
        XCTAssertTrue(state.enabledButtonTitles.contains("Folder"))
        state.canChooseFolder = false
        XCTAssertEqual(Array(state.enabledButtonTitles.prefix(2)), ["Off", "iCloud"])
        XCTAssertFalse(state.enabledButtonTitles.contains("Folder"))
        XCTAssertFalse(state.choose(buttonTitle: "Folder"))
        XCTAssertEqual(chosen, [])
        // One that is set, by a development build, is shown and can be left.
        syncing.setting = .folder(URL(fileURLWithPath: "/Storage"))
        XCTAssertTrue(state.offersFolder)
    }
}
