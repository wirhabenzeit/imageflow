#if canImport(ImageFlow)
import AppKit
@testable import ImageFlow
import ImageFlowSettings
import ImageFlowSyncSetup
import ImageFlowUI
import ImageFlowUpdates
import ImageFlowSyncSchedule
import XCTest

/// The Settings window over settings in a folder of its own: its panes, and what each choice writes (mac/checks/settings.mjs).
@MainActor
final class SettingsAppTests: AppTestCase {
    /// A window of Settings with all that is behind it, apart from the app's own.
    @MainActor private struct Made { let window: SettingsWindow, kept: NativeSettings, sync: AppSync, agents: AgentAccess, updates: AppUpdates; var state: AppSettingsState { window.state } }
    private var made: Made?
    private var appearance: NSAppearance?

    override func setUp() async throws {
        try await super.setUp()
        appearance = NSApp.appearance
    }
    override func tearDown() async throws {
        if let made {
            made.window.close()
            made.agents.stop()
            await made.sync.stop()
            NSApp.appearance = appearance
        }
        made = nil
        try await super.tearDown()
    }

    private func make(defaults: UserDefaults? = nil, _ prepare: (NativeSettings) throws -> Void = { _ in }) throws -> Made {
        let userData = folder.appendingPathComponent("settings", isDirectory: true), kept = NativeSettings.ofApp(userData, defaults: defaults), setup = try XCTUnwrap(controller.setup)
        try prepare(kept)
        let templates = AppTemplates(userData, engine: setup.engine, caches: services.caches, trash: services.trashTemplate)
        let sync = AppSync(userData, kept, engine: setup.engine, locations: setup.locations, pictures: nil, timing: SyncTiming(), compiled: services.caches.compiledTemplates) { templates }
        let agents = AgentAccess(userData, kept, controller) { templates }, updates = AppUpdates(kept, services.updates)
        agents.start()
        updates.start()
        let made = Made(window: SettingsWindow(agents, sync, updates.state, userData: userData, pictures: nil, isShowingBooksWithWebKit: false, services: services), kept: kept, sync: sync, agents: agents, updates: updates)
        self.made = made
        made.window.showWindow(nil)
        return made
    }
    private func written() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("settings/preferences.json"))) as? [String: Any])
    }

    func testEachPaneIsATabAndTheWindowIsAsTallAsIt() throws {
        let made = try make(), window = try XCTUnwrap(made.window.window)
        XCTAssertEqual(window.toolbar?.items.map(\.label), ["General", "Sources", "Sync", "Agents"])
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue)
        var heights: Set<CGFloat> = []
        let top = window.frame.maxY
        for pane in SettingsPane.allCases {
            made.window.select(pane)
            XCTAssertEqual([made.window.pane.title, window.title], [pane.title, pane.title])
            XCTAssertEqual(window.frame.maxY, top, accuracy: 1, "The top edge stays")
            heights.insert(window.frame.height)
        }
        XCTAssertGreaterThan(heights.count, 1)
        window.performClose(nil)
        XCTAssertFalse(window.isVisible)
    }

    func testTheAppearanceIsAppliedAndKept() throws {
        let made = try make { try $0.set(appearance: .dark) }
        func isDark() -> Bool { NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
        XCTAssertEqual(made.state.choices.appearance, .dark)
        XCTAssertTrue(made.state.press("Light", in: .general))
        XCTAssertEqual([made.state.choices.appearance, made.kept.appearance], [.light, .light])
        XCTAssertFalse(isDark())
        XCTAssertEqual(try written()["appearance"] as? String, "light")
        made.state.press("Dark", in: .general)
        XCTAssertTrue(isDark())
        made.state.press("System", in: .general)
        XCTAssertNil(NSApp.appearance)
        XCTAssertNil(try written()["appearance"], "The system's is what there is without a choice")
    }

    /// What was not kept is not shown either: the app, the pane and the next launch have the same, in the user's defaults as in a folder of its own.
    func testAnAppearanceThatIsNotKeptIsNotApplied() async throws {
        final class Refusing: UserDefaults {
            var values: [String: Any] = [:], isStuck = false
            override func object(forKey name: String) -> Any? { values[name] }
            override func integer(forKey name: String) -> Int { values[name] as? Int ?? 0 }
            override func set(_ value: Any?, forKey name: String) { if !isStuck { values[name] = value } }
            override func removeObject(forKey name: String) { if !isStuck { values[name] = nil } }
        }
        let defaults = Refusing(), userData = folder.appendingPathComponent("settings", isDirectory: true)
        for isFile in [false, true] {
            let user = Answers(), made = try make(defaults: isFile ? nil : defaults) { try $0.set(appearance: .dark) }
            made.window.window?.orderFront(nil)
            XCTAssertTrue(made.state.press("Dark", in: .general))
            defaults.isStuck = true
            // A full disk, say: what is there can be read, and nothing written.
            if isFile { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: userData.path) }
            try await user.whileAsked {
                made.state.press("Light", in: .general)
                try await wait(for: "the user is told") { !user.alerts.isEmpty }
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: userData.path)
            XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
            XCTAssertEqual(made.state.choices.appearance, .dark)
            let next = NativeSettings.ofApp(userData, defaults: isFile ? nil : defaults)
            XCTAssertEqual(next.appearance, .dark)
            made.window.close()
            made.agents.stop()
            await made.sync.stop()
        }
        self.made = nil
    }

    /// macOS is asked when the user wants notifications, and what it says is shown. Nothing asks the user of this Mac: `Answers` does for macOS.
    func testNotificationsAreTurnedOnAndMacOSMayNotShowThem() async throws {
        let made = try make(), state = made.state, user = Answers()
        made.window.select(.general)
        XCTAssertFalse(state.choices.notifiesOfLongWork)
        func isRefused() -> Bool { state.texts(of: .general).contains(AppSettingsState.noticesRefused) }
        await user.whileAsked {
            XCTAssertEqual(user.askedForNotices, [], "Nobody is asked before")
            state.press(AppSettingsState.noticesTitle, in: .general)
            XCTAssertTrue(made.kept.notifiesOfLongWork)
            XCTAssertEqual(user.askedForNotices, [true])
            XCTAssertTrue(isRefused())
            state.press(AppSettingsState.allowNoticesTitle, in: .general)
            XCTAssertEqual(user.handed.map(\.words).filter { $0.contains("Notifications-Settings") }.count, 1)
            // Allowed in System Settings, which is seen when the window is back.
            user.allowsNotices = true
            made.window.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
            XCTAssertEqual(user.askedForNotices.last, false, "Coming back asks nothing")
            XCTAssertFalse(isRefused())
            let asked = user.askedForNotices.count
            state.press(AppSettingsState.noticesTitle, in: .general)
            XCTAssertFalse(made.kept.notifiesOfLongWork)
            XCTAssertEqual(user.askedForNotices.count, asked)
        }
    }

    func testClosingAWindowReleasesItsNotificationActionAndIgnoresLateResults() async throws {
        let user = Answers()
        try await away(user) { notices in
            let id = UUID().uuidString
            weak var target: NSObject?
            do {
                let window = NSObject()
                target = window
                notices.began(id) { _ = window.description }
            }
            XCTAssertNotNil(target)
            notices.windowClosed(id)
            XCTAssertNil(target)
            notices.ended(id, .pdfSaved)
            XCTAssertTrue(user.notices.isEmpty)
        }
    }

    /// Books that sync one after the other are one sync.
    func testALongSyncSaysOnceHowItEnded() async throws {
        let user = Answers()
        try await away(user) { notices in
            @MainActor func sync(_ standing: SyncOverview.Summary, templatesFailed: Bool = false) { for isWorking in [true, false, true, false] { notices.syncs(isWorking) { (standing, templatesFailed) } } }
            sync(.idle)
            try await wait(for: "the notification") { user.notices == [.synced] }
            sync(.idle)
            sync(.waitingForNetwork)
            sync(.needsUser(2))
            try await wait(for: "the other one") { user.notices == [.synced, .syncWaits(books: 2)] }
            sync(.idle, templatesFailed: true)
            try await wait(for: "what failed") { user.notices.last == .syncFailed }
            XCTAssertEqual(user.notices.count, 3)
            XCTAssertEqual(Set(user.noticeIDs).count, 1, "Each takes the place of the one before")
        }
    }

    func testUpdatesShowWhatWasChosenAndThatADevelopmentBuildHasNone() throws {
        let made = try make {
            try $0.set(automaticUpdates: false)
            try $0.set(updateChannel: .beta)
        }
        XCTAssertEqual([made.state.updates.isAutomatic, made.state.updates.channel == .beta], [false, true])
        XCTAssertEqual(made.state.updates.phase, .unavailable(UpdateLocation.development))
        XCTAssertTrue(made.state.texts(of: .general).contains(UpdateLocation.development))
        XCTAssertEqual(made.state.buttonTitles(of: .general), [])
    }

    func testAgentAccessIsTurnedOnAndOff() throws {
        let made = try make(), connection = folder.appendingPathComponent("settings/mcp-connection.json")
        made.window.select(.agents)
        XCTAssertEqual([made.state.agents.isOn, made.kept.agentAccess], [false, false])
        made.state.onSetAgents?(true)
        XCTAssertEqual([made.state.agents.isOn, made.kept.agentAccess, made.agents.isOn], [true, true, true])
        XCTAssertEqual(made.state.agents.status, "On. No agent is connected.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: connection.path), "Agents find the app by it")
        made.state.onSetAgents?(false)
        XCTAssertEqual([made.state.agents.isOn, made.kept.agentAccess, made.agents.isOn], [false, false, false])
        XCTAssertEqual(made.state.agents.status, "Off")
        XCTAssertFalse(FileManager.default.fileExists(atPath: connection.path))
    }

    func testSyncGoesThroughTheFolderThatIsChosen() async throws {
        let made = try make(), user = Answers(), storage = folder.appendingPathComponent("Storage", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        made.window.select(.sync)
        XCTAssertEqual(made.state.syncing.choice, .off)
        try await user.whileAsked {
            XCTAssertTrue(made.state.choose(buttonTitle: "Folder"))
            XCTAssertEqual(made.state.syncing.choice, .off, "The panel was cancelled")
            user.places = [storage]
            made.state.choose(buttonTitle: "Folder")
            XCTAssertEqual([made.state.syncing.choice == .folder, made.state.syncing.folder?.lastPathComponent == "Storage", made.state.syncing.isConfigured], [true, true, true])
            try await wait(for: "the storage is there") { made.sync.place != nil && !made.state.syncing.standing.isProblem }
        }
        let asked = try XCTUnwrap(user.openings.first)
        XCTAssertEqual([asked.purpose == .syncFolder, asked.folders, asked.makesFolders, asked.files, asked.several], [true, true, true, false, false])
        XCTAssertEqual(user.openings.count, 2)
        XCTAssertEqual(made.kept.sync, made.sync.setting)
        XCTAssertEqual((try written()["sync"] as? [String: Any])?["kind"] as? String, "folder")

        for (title, key) in [("Sync automatically", "syncAutomatically"), ("Keep originals on this Mac", "keepOriginals")] {
            XCTAssertTrue(made.state.chosenButtonTitles.contains(title))
            made.state.choose(buttonTitle: title)
            XCTAssertFalse(made.state.chosenButtonTitles.contains(title))
            XCTAssertEqual(try written()[key] as? Bool, false)
            made.state.choose(buttonTitle: title)
            XCTAssertNil(try written()[key], "On is what there is without a choice")
        }
        made.state.choose(buttonTitle: "Off")
        XCTAssertEqual([made.state.syncing.choice == .off, made.state.syncing.isConfigured, made.kept.sync == nil], [true, false, true])
    }

    func testAFolderInsideABookIsRefusedInWords() async throws {
        let made = try make(), user = Answers(), book = try starterBook()
        made.window.select(.sync)
        user.places = [book.appendingPathComponent("texts", isDirectory: true)]
        try await user.whileAsked {
            made.state.choose(buttonTitle: "Folder")
            try await wait(for: "the refusal") { !user.alerts.isEmpty }
        }
        XCTAssertEqual(user.alerts.count, 1)
        XCTAssertEqual([made.state.syncing.choice == .off, made.kept.sync == nil], [true, true])
    }

    func testTheWaysOutLeadToSystemSettings() async throws {
        let made = try make(), user = Answers()
        await user.whileAsked { made.state.onSource?(.openSystemSettings) }
        XCTAssertEqual(user.handed, [.open(AssetOperationsController.photosPrivacySettings)])
    }
}
#endif
