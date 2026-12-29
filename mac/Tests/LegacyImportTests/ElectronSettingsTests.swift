import ImageFlowLibrary
import ImageFlowSyncSetup
import ImageFlowUI
import XCTest
@testable import ImageFlowLegacyImport

/// The settings and the recent books of the Electron app, which this app begins with.
final class ElectronSettingsTests: XCTestCase {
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
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), ["agentAccess", "appearance", "automaticUpdates", "sync", "syncAutomatically", "updateChannel"])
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
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), [])
        XCTAssertFalse(settings.agentAccess)
        XCTAssertEqual(settings.appearance, .system)
    }

    /// Its betas wrote their own channel without being asked.
    func testTheUpdateChannelIsTakenOverOnlyIfItWasChosen() throws {
        let settings = NativeSettings(userData: folder)
        for (text, channel) in [(#"{"updateChannel":"beta"}"#, nil), (#"{"updateChannel":"stable"}"#, .stable), (#"{"updateChannel":"nightly","updateChannelGraduated":true}"#, nil)] as [(String, UpdateChannel?)] {
            try electron(text)
            try ElectronSettings.takeOver(into: settings)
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
            XCTAssertEqual(try ElectronSettings.takeOver(into: settings), ["agentAccess"], text)
            XCTAssertNil(settings.sync, text)
            try FileManager.default.removeItem(at: settings.file)
        }
        try electron(#"{"sync":{"kind":"icloud"},"syncSetup":"0b1c2d3e-0000-4000-8000-000000000000"}"#)
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), ["sync"])
        XCTAssertEqual(settings.sync, .iCloud)
    }

    func testSettingsThatCannotBeReadKeepTheirDefaults() throws {
        try electron(#"{"appearance":"blue","agentAccess":"yes","sync":{"kind":"s3","bucket":"books"},"keepOriginals":0.5}"#)
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), [])
        XCTAssertNil(settings.sync)
        // It was looked at, so another app's later choices are not taken.
        try electron(#"{"agentAccess":true}"#)
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), [])
        XCTAssertFalse(settings.agentAccess)
    }

    func testWithoutAnElectronAppNothingIsWritten() throws {
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), [])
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
        XCTAssertEqual(try ElectronSettings.takeOver(into: settings), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("native-settings.json").path))
        // One of the present name is not replaced by an older one.
        try Data(#"{"appearance":"dark"}"#.utf8).write(to: folder.appendingPathComponent("native-settings.json"))
        XCTAssertEqual(NativeSettings(userData: folder).appearance, .light)
    }

    @MainActor
    func testTheElectronAppsListIsTakenOverOnce() throws {
        let id = UUID().uuidString.lowercased(), cover = "data:image/jpeg;base64," + Data("cover".utf8).base64EncodedString()
        let old = #"[{"id":"\#(id)","path":"/books/A.imageflow","identity":"1:2","title":"A","openedAt":"2026-05-06T07:08:09.123Z","cover":"\#(cover)","syncs":true},{"id":"bad"},7]"#
        try Data(old.utf8).write(to: folder.appendingPathComponent("recent-documents.json"))
        let recents = RecentBooks(folder: folder)
        XCTAssertEqual(recents.books, [], "the list itself reads nothing of the other app")
        XCTAssertTrue(recents.begin(with: ElectronRecents.books(folder)))
        XCTAssertEqual(recents.books.map(\.title), ["A"])
        XCTAssertEqual(recents.books[0].openedAt, try Date("2026-05-06T07:08:09Z", strategy: .iso8601).addingTimeInterval(0.123))
        XCTAssertEqual(try Data(contentsOf: recents.cover(id)), Data("cover".utf8))
        recents.clear()
        XCTAssertFalse(RecentBooks(folder: folder).begin(with: ElectronRecents.books(folder)), "a list that was emptied here is this app's own")
        XCTAssertEqual(RecentBooks(folder: folder).books, [])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("recent-documents.json"), encoding: .utf8), old)
    }
}
