import ImageFlowSyncSetup
import XCTest
@testable import ImageFlowUI

final class SettingsTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-settings-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func electron(_ text: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent("settings.json")) }

    func testTheSettingsOfTheElectronAppAreTakenOverOnce() throws {
        try electron(#"{"appearance":"dark","agentAccess":true,"sync":{"kind":"folder","path":"/Volumes/Shared"},"syncAutomatically":false,"keepOriginals":true,"updateChannel":"beta","updateChannelGraduated":true,"automaticUpdates":false,"recent":[1]}"#)
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try settings.takeOverElectronSettings(), ["agentAccess", "appearance", "automaticUpdates", "sync", "syncAutomatically", "updateChannel"])
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertTrue(settings.agentAccess)
        XCTAssertEqual(settings.sync, .folder(URL(fileURLWithPath: "/Volumes/Shared", isDirectory: true)))
        XCTAssertFalse(settings.syncAutomatically)
        XCTAssertTrue(settings.keepOriginals)
        XCTAssertFalse(settings.automaticUpdates)
        XCTAssertEqual(settings.updateChannel, .beta)
        // What is changed in either app afterwards stays in that app.
        try settings.set(agentAccess: false)
        try settings.set(appearance: .system)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertFalse(settings.agentAccess)
        XCTAssertEqual(settings.appearance, .system)
    }

    /// Its betas wrote their own channel without being asked.
    func testTheUpdateChannelIsTakenOverOnlyIfItWasChosen() throws {
        let settings = NativeSettings(userData: folder)
        for (text, channel) in [(#"{"updateChannel":"beta"}"#, nil), (#"{"updateChannel":"stable"}"#, .stable), (#"{"updateChannel":"nightly","updateChannelGraduated":true}"#, nil)] as [(String, UpdateChannel?)] {
            try electron(text)
            try settings.takeOverElectronSettings()
            XCTAssertEqual(settings.updateChannel, channel, text)
            XCTAssertTrue(settings.automaticUpdates)
            try? FileManager.default.removeItem(at: settings.file)
        }
    }

    /// The Electron app syncs no book until its question is answered. Those that have a record of syncing would start here.
    func testSyncIsNotTakenOverWhereTheElectronAppHoldsItBackOrCannotReadIt() throws {
        let settings = NativeSettings(userData: folder)
        for text in [#""sync":{"kind":"icloud"},"syncBooksUnchosen":true"#, #""sync":{"kind":"icloud","zone":"b"}"#, #""sync":{"kind":"folder","path":"/a","zone":"b"}"#, #""sync":{"kind":"folder","path":"a"}"#] {
            try electron(#"{"agentAccess":true,"# + text + "}")
            XCTAssertEqual(try settings.takeOverElectronSettings(), ["agentAccess"], text)
            XCTAssertNil(settings.sync, text)
            try FileManager.default.removeItem(at: settings.file)
        }
        try electron(#"{"sync":{"kind":"icloud"},"syncSetup":"0b1c2d3e-0000-4000-8000-000000000000"}"#)
        XCTAssertEqual(try settings.takeOverElectronSettings(), ["sync"])
        XCTAssertEqual(settings.sync, .iCloud)
    }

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
        try Data(#"{"showsBooksWithWebKit":"yes"}"#.utf8).write(to: settings.file)
        XCTAssertFalse(settings.showsBooksWithWebKit)
        XCTAssertTrue(PlatformCapabilities.macOS.choosesEngine)
        XCTAssertFalse(PlatformCapabilities.iPadOS.choosesEngine)
    }

    func testSettingsThatCannotBeReadKeepTheirDefaults() throws {
        try electron(#"{"appearance":"blue","agentAccess":"yes","sync":{"kind":"s3","bucket":"books"},"keepOriginals":0.5}"#)
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertNil(settings.sync)
        // It was looked at, so another app's later choices are not taken.
        try electron(#"{"agentAccess":true}"#)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertFalse(settings.agentAccess)
    }

    func testWithoutAnElectronAppNothingIsWritten() throws {
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.file.path))
        XCTAssertEqual(settings.appearance, .system)
    }

    /// Builds before 1.2.0-beta.1 wrote `native-settings.json`. With it the Electron app's settings are not read a second time.
    func testTheSettingsOfAnEarlierNameAreKept() throws {
        try electron(#"{"appearance":"dark"}"#)
        try Data(#"{"appearance":"light","syncedBooks":[]}"#.utf8).write(to: folder.appendingPathComponent("native-settings.json"))
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(settings.file.lastPathComponent, "preferences.json")
        XCTAssertEqual(settings.appearance, .light)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("native-settings.json").path))
        // One of the present name is not replaced by an older one.
        try Data(#"{"appearance":"dark"}"#.utf8).write(to: folder.appendingPathComponent("native-settings.json"))
        XCTAssertEqual(NativeSettings(userData: folder).appearance, .light)
    }

    /// A folder as the storage is for tests and development (docs/decisions/0012): a release offers iCloud alone.
    @MainActor
    func testAReleaseOffersNoFolderToSyncThrough() {
        let state = AppSettingsState()
        var chosen: [AppSettingsState.SyncChoice] = []
        state.onChooseSync = { chosen.append($0) }
        state.canChooseICloud = true
        XCTAssertTrue(state.enabledButtonTitles.contains("Folder"))
        state.canChooseFolder = false
        XCTAssertEqual(Array(state.enabledButtonTitles.prefix(2)), ["Off", "iCloud"])
        XCTAssertFalse(state.enabledButtonTitles.contains("Folder"))
        XCTAssertFalse(state.choose(buttonTitle: "Folder"))
        XCTAssertEqual(chosen, [])
        // One that is set, by a development build, is shown and can be left.
        state.syncChoice = .folder
        XCTAssertTrue(state.offersFolder)
    }
}
