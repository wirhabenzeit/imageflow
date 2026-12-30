import Foundation
import ImageFlowLibrary
import ImageFlowSyncSetup
import Observation

/// The panes of Settings, as tabs of its window.
public enum SettingsPane: String, CaseIterable, Identifiable, Sendable {
    case general, sources, sync, agents
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var symbol: String {
        switch self { case .general: "gearshape"; case .sources: "photo.on.rectangle"; case .sync: "arrow.triangle.2.circlepath"; case .agents: "sparkles" }
    }
}

/// What the panes of Settings show and ask for (`SettingsPaneView`).
@MainActor @Observable
public final class AppSettingsState {
    public enum SyncChoice: String, CaseIterable, Sendable {
        case off, iCloud, folder
        public var title: String {
            switch self { case .off: "Off"; case .iCloud: "iCloud"; case .folder: "Folder" }
        }
        public init(_ setting: SyncSetting?) {
            switch setting { case nil: self = .off; case .iCloud: self = .iCloud; case .folder: self = .folder }
        }
    }

    // MARK: General
    public var appearance: AppAppearance = .system
    public var version = ""
    public var showsBooksWithWebKit = false
    /// What shows books until the app is opened again.
    public var isShowingBooksWithWebKit = false
    public let updates: UpdatesState

    // MARK: Sources (macOS)
    /// nil: not looked at yet.
    public var lightroom: LightroomFacts?
    public var lightroomIcon: URL?
    public var lightroomError: String?
    public var lightroomNotice: String?
    public var isLightroomBusy = false
    /// The access to the Photos library, as desktop/photos-library.ts names it.
    public var photosAccess: String?
    public var photosIcon: URL?

    // MARK: Agent access (macOS)
    public var agentsEnabled = false
    public var agentsStatus = "Off"
    public var agentsHasProblem = false
    public var agentApps: [AgentAppRow] = []
    /// The app ImageFlow is being added to.
    public var addingTo: String?
    public var agentNotice: String?
    public var agentError: String?
    public var hasCopiedConfiguration = false

    // MARK: Sync
    public var syncChoice: SyncChoice = .off
    public var canChooseICloud = false
    /// A folder as the storage is for tests and development (docs/decisions/0012): a release build offers iCloud alone, and shows a folder only where one is set.
    public var canChooseFolder = true
    public var offersFolder: Bool { canChooseFolder || syncChoice == .folder }
    public var folderName = ""
    public var folderPath = ""
    public var syncStatus = "Off"
    public var syncHasProblem = false
    /// Whose iCloud, in words; nil when books do not sync through iCloud.
    public var syncAccount: String?
    public var syncWayOut: SyncWayOut?
    /// How the template library syncs, in words; nil while nothing does. It waits for the user while it `canSyncTemplatesHere`.
    public var templatesStatus: String?
    public var templatesHaveProblem = false
    public var canSyncTemplatesHere = false
    public var syncAutomatically = true
    public var keepOriginals = true
    public var syncIsConfigured = false

    // MARK: Actions
    @ObservationIgnored public var onSetAppearance: ((AppAppearance) -> Void)?
    @ObservationIgnored public var onSetShowsBooksWithWebKit: ((Bool) -> Void)?
    @ObservationIgnored public var onSource: ((SourceStatus.Action) -> Void)?
    @ObservationIgnored public var onAddAgent: ((String) -> Void)?
    @ObservationIgnored public var onCopyConfiguration: (() -> Void)?
    @ObservationIgnored public var onSyncWayOut: ((SyncWayOut) -> Void)?
    @ObservationIgnored public var onSyncTemplatesHere: (() -> Void)?
    @ObservationIgnored public var onSetAgents: ((Bool) -> Void)?
    @ObservationIgnored public var onChooseSync: ((SyncChoice) -> Void)?
    @ObservationIgnored public var onChangeFolder: (() -> Void)?
    @ObservationIgnored public var onSetAutomatically: ((Bool) -> Void)?
    @ObservationIgnored public var onSetKeepOriginals: ((Bool) -> Void)?
    @ObservationIgnored public var onManageSyncedBooks: (() -> Void)?

    static let webKitTitle = "Show books with WebKit"
    static let engineNote = "Quit ImageFlow and open it again to change this."

    public init(updates: UpdatesState? = nil) { self.updates = updates ?? UpdatesState() }

    // MARK: - Test hooks (preserving DocumentTestControl JSON contract)

    /// What the pane says.
    public func texts(of pane: SettingsPane) -> [String] {
        let list: [String?]
        switch pane {
        case .general: list = ["Appearance", appearance.title, "Version", version, "Update channel", updates.channel.title, updates.text]
        case .sources:
            let photos = photosAccess.map(SourceStatus.init(photos:))
            list = ["Lightroom Classic", lightroom?.status.text ?? "Checking…", lightroom?.pluginLabel, lightroomError, lightroomNotice, "Apple Photos", photos?.text ?? "Checking…"]
        case .sync:
            list = ["Sync", "Keeps books and your imported templates the same on your Macs. Choosing a storage merges the templates there with those of this Mac. A book syncs once you choose File → Sync → Start Syncing for it.", "Sync through:", syncChoice == .folder ? folderName : nil, syncStatus, syncAccount, templatesStatus.map { "Templates: " + $0 }]
        case .agents:
            list = ["Agent access", "Lets agents such as Claude Code and Codex on this Mac use the books that are open.", agentsStatus] + agentApps.flatMap { [$0.name, $0.stateText] } + [agentNotice, agentError]
        }
        return list.compactMap { $0 }.filter { !$0.isEmpty }
    }
    public var texts: [String] { SettingsPane.allCases.flatMap(texts(of:)) }

    /// The buttons that go somewhere else or change another app.
    public func buttonTitles(of pane: SettingsPane) -> [String] {
        switch pane {
        case .general: updates.commands.map(\.rawValue)
        case .sources: [lightroom?.status.action?.title, lightroom?.canReinstall == true ? "Reinstall" : nil, photosAccess.map(SourceStatus.init(photos:))?.action?.title].compactMap { $0 }
        case .sync: [syncWayOut?.title].compactMap { $0 } + enabledButtonTitles
        case .agents: agentApps.compactMap { app in app.buttonTitle.map { $0 + ": " + app.name } } + [hasCopiedConfiguration ? "Copied" : "Copy MCP Configuration"]
        }
    }
    /// Presses one of `buttonTitles(of:)`, or chooses an appearance.
    @discardableResult
    public func press(_ title: String, in pane: SettingsPane) -> Bool {
        if pane == .general, title == Self.webKitTitle { onSetShowsBooksWithWebKit?(!showsBooksWithWebKit); return true }
        if pane == .general, let next = AppAppearance.allCases.first(where: { $0.title == title }) { onSetAppearance?(next); return true }
        guard buttonTitles(of: pane).contains(title) else { return false }
        switch pane {
        case .general: return updates.press(title)
        case .sources:
            let action = title == "Reinstall" ? .installPlugin : [lightroom?.status.action, photosAccess.map(SourceStatus.init(photos:))?.action].compactMap { $0 }.first { $0.title == title }
            guard let action else { return false }
            onSource?(action)
        case .sync:
            guard let way = syncWayOut, way.title == title else { return choose(buttonTitle: title) }
            onSyncWayOut?(way)
        case .agents:
            if let app = agentApps.first(where: { title == ($0.buttonTitle ?? "") + ": " + $0.name }) { onAddAgent?(app.id) } else { onCopyConfiguration?() }
        }
        return true
    }

    public var chosenButtonTitles: [String] {
        var titles: [String] = [syncChoice.title]
        if syncAutomatically { titles.append("Sync automatically") }
        if keepOriginals { titles.append("Keep originals on this Mac") }
        return titles
    }

    public var enabledButtonTitles: [String] {
        var titles: [String] = ["Off"]
        if canChooseICloud || syncChoice == .iCloud { titles.append("iCloud") }
        if offersFolder { titles.append("Folder") }
        if canSyncTemplatesHere { titles.append(LibrarySyncNotice.Answer.syncHere.rawValue) }
        if syncChoice == .folder { titles.append("Change…") }
        if syncIsConfigured {
            titles += ["Sync automatically", "Keep originals on this Mac", "Manage Synced Books…"]
        }
        return titles
    }

    @discardableResult
    public func choose(buttonTitle title: String) -> Bool {
        switch title {
        case "Off": onChooseSync?(.off); return true
        case "iCloud" where canChooseICloud || syncChoice == .iCloud: onChooseSync?(.iCloud); return true
        case "Folder" where offersFolder: onChooseSync?(.folder); return true
        case "Change…" where syncChoice == .folder: onChangeFolder?(); return true
        case LibrarySyncNotice.Answer.syncHere.rawValue where canSyncTemplatesHere: onSyncTemplatesHere?(); return true
        case "Sync automatically" where syncIsConfigured: onSetAutomatically?(!syncAutomatically); return true
        case "Keep originals on this Mac" where syncIsConfigured: onSetKeepOriginals?(!keepOriginals); return true
        case "Manage Synced Books…" where syncIsConfigured: onManageSyncedBooks?(); return true
        default: return false
        }
    }
}
