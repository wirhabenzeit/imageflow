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
}
