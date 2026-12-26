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
        try electron(#"{"appearance":"dark","agentAccess":true,"sync":{"kind":"folder","path":"/Volumes/Shared"},"syncAutomatically":false,"keepOriginals":true,"updateChannel":"beta","recent":[1]}"#)
        let settings = NativeSettings(userData: folder)
        XCTAssertEqual(try settings.takeOverElectronSettings(), ["agentAccess", "appearance", "sync", "syncAutomatically"])
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertTrue(settings.agentAccess)
        XCTAssertEqual(settings.sync, .folder(URL(fileURLWithPath: "/Volumes/Shared", isDirectory: true)))
        XCTAssertFalse(settings.syncAutomatically)
        XCTAssertTrue(settings.keepOriginals)
        // What is changed in either app afterwards stays in that app.
        try settings.set(agentAccess: false)
        try settings.set(appearance: .system)
        XCTAssertEqual(try settings.takeOverElectronSettings(), [])
        XCTAssertFalse(settings.agentAccess)
        XCTAssertEqual(settings.appearance, .system)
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

    func testLightroomIsPutIntoWordsFromTheMostPressingProblemDown() {
        func facts(_ app: Bool, _ running: Bool, _ plugin: LightroomFacts.Plugin, _ installed: String? = nil, connected: (String, String?)? = nil) -> LightroomFacts {
            LightroomFacts(isInstalled: app, isRunning: running, plugin: plugin, installed: installed, available: "1.4.0", connected: connected.map { ($0.0, $0.1) })
        }
        XCTAssertEqual(facts(false, false, .missing).status, .init(.off, "Not installed on this Mac"))
        XCTAssertEqual(facts(true, true, .missing).status, .init(.attention, "Plugin not installed", .installPlugin))
        let old = facts(true, true, .outdated, "1.2.0", connected: ("1.2.0", "Trips"))
        XCTAssertEqual(old.status, .init(.attention, "Plugin update available", .updatePlugin))
        XCTAssertEqual(old.pluginLabel, "Plugin 1.2.0 → 1.4.0")
        XCTAssertFalse(old.canReinstall)
        XCTAssertEqual(facts(true, true, .current, "1.4.0", connected: ("1.2.0", "Trips")).status.text, "Restart Lightroom Classic to load the new plugin")
        XCTAssertEqual(facts(true, true, .current, "1.4.0", connected: ("1.4.0", "Trips")).status, .init(.ok, "Connected · Trips"))
        XCTAssertEqual(facts(true, false, .current, "1.4.0").status, .init(.off, "Not running", .openLightroom))
        XCTAssertEqual(facts(true, true, .current, "1.4.0").status.tone, .attention)
        XCTAssertTrue(facts(true, true, .current, "1.4.0").canReinstall)
        XCTAssertFalse(facts(true, true, .linked).canReinstall)
    }

    func testTheAccessToPhotosSaysWhatHelps() {
        XCTAssertEqual(SourceStatus(photos: "authorized").tone, .ok)
        XCTAssertEqual(SourceStatus(photos: "notDetermined").action, .allowPhotos)
        XCTAssertEqual(SourceStatus(photos: "denied").action, .openSystemSettings)
        XCTAssertNil(SourceStatus(photos: "restricted").action)
        XCTAssertEqual(SourceStatus(photos: "unsupported-build").text, "Not available in this build")
    }

    func testSyncSaysWhoIsSignedInAndWhatHelps() {
        func standing(_ setting: SyncSetting?, problem: String? = nil, connected: Bool? = true, signIn: Bool = false, full: Bool = false) -> SyncStanding {
            SyncStanding(setting, hasICloud: true, problem: problem, isConnected: connected, summary: .idle, needsSignIn: signIn, hasNoRoom: full)
        }
        XCTAssertEqual(standing(nil).text, "Off")
        XCTAssertNil(standing(nil).account)
        XCTAssertEqual(standing(.iCloud).account, "Signed in")
        XCTAssertEqual(standing(.iCloud, connected: nil).account, "Checking…")
        let out = standing(.iCloud, problem: "Sign in to iCloud in System Settings.", connected: false)
        XCTAssertEqual([out.text, out.account, out.wayOut?.title], ["Sign in to iCloud in System Settings.", "Not connected", "Open System Settings"])
        XCTAssertTrue(out.isProblem)
        XCTAssertEqual(standing(.iCloud, full: true).wayOut?.title, "Manage Storage…")
        // A folder has nothing to manage in System Settings.
        let folder = standing(.folder(URL(fileURLWithPath: "/Volumes/Shared")), full: true)
        XCTAssertTrue(folder.isProblem)
        XCTAssertNil(folder.wayOut)
    }

    @MainActor
    func testEveryButtonOfAPaneAsksForItsOwnThing() {
        let state = AppSettingsState()
        var asked: [String] = []
        state.onSource = { asked.append($0.rawValue) }
        state.onAddAgent = { asked.append($0) }
        state.onCopyConfiguration = { asked.append("copy") }
        state.onSetAppearance = { asked.append($0.rawValue) }
        state.lightroom = LightroomFacts(isInstalled: true, isRunning: false, plugin: .current, installed: "1.4.0", available: "1.4.0")
        state.photosAccess = "denied"
        state.agentApps = [.init(id: "claude", name: "Claude Desktop", state: .off), .init(id: "codex", name: "ChatGPT & Codex"), .init(id: "claude-code", name: "Claude Code", state: .plugin)]
        XCTAssertEqual(state.buttonTitles(of: .sources), ["Open Lightroom Classic", "Reinstall", "Open System Settings"])
        XCTAssertEqual(state.buttonTitles(of: .agents), ["Reinstall: Claude Desktop", "Add: ChatGPT & Codex", "Copy MCP Configuration"])
        for (title, pane) in [("Reinstall", SettingsPane.sources), ("Open System Settings", .sources), ("Add: ChatGPT & Codex", .agents), ("Copy MCP Configuration", .agents), ("Dark", .general)] {
            XCTAssertTrue(state.press(title, in: pane), title)
        }
        XCTAssertEqual(asked, ["installPlugin", "openSystemSettings", "codex", "copy", "dark"])
        XCTAssertFalse(state.press("Add: Claude Code", in: .agents))
    }
}
