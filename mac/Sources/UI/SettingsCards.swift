import Foundation
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// How something the app works with stands, in one line: green, orange or grey, the words, and the one action that moves it forward.
public struct SourceStatus: Equatable, Sendable {
    public enum Tone: String, Sendable { case ok, attention, off }
    public enum Action: String, Sendable {
        case installPlugin, updatePlugin, openLightroom, allowPhotos, openSystemSettings
        public var title: String {
            switch self {
            case .installPlugin: "Install Plugin"
            case .updatePlugin: "Update Plugin"
            case .openLightroom: "Open Lightroom Classic"
            case .allowPhotos: "Allow Access…"
            case .openSystemSettings: "Open System Settings"
            }
        }
    }
    public let tone: Tone, text: String, action: Action?
    public init(_ tone: Tone, _ text: String, _ action: Action? = nil) { (self.tone, self.text, self.action) = (tone, text, action) }
}

/// Lightroom Classic and its plugin, as src/LightroomSettings.tsx puts them into words.
public struct LightroomFacts: Equatable, Sendable {
    public enum Plugin: Sendable { case missing, linked, unknown, outdated, newer, current }
    public var isInstalled = false, isRunning = false
    public var plugin: Plugin, installed: String?, available: String?
    /// The version and the catalog of the plugin that is connected.
    public var connected: (version: String, catalog: String?)?

    public init(isInstalled: Bool, isRunning: Bool, plugin: Plugin, installed: String? = nil, available: String? = nil, connected: (version: String, catalog: String?)? = nil) {
        (self.isInstalled, self.isRunning, self.plugin, self.installed, self.available, self.connected) = (isInstalled || isRunning, isRunning, plugin, installed, available, connected)
    }
    public static func == (a: Self, b: Self) -> Bool {
        (a.isInstalled, a.isRunning, a.plugin, a.installed, a.available) == (b.isInstalled, b.isRunning, b.plugin, b.installed, b.available)
            && a.connected?.version == b.connected?.version && a.connected?.catalog == b.connected?.catalog
    }

    /// From the most pressing problem down: the app, the plugin, whether Lightroom runs, whether it loaded the plugin that is installed, and the catalog.
    public var status: SourceStatus { status(on: .current) }
    func status(on platform: PlatformCapabilities) -> SourceStatus {
        if !isInstalled, plugin == .missing { return .init(.off, "Not installed on " + platform.deviceName) }
        if plugin == .missing { return .init(.attention, "Plugin not installed", .installPlugin) }
        if plugin == .outdated { return .init(.attention, "Plugin update available", .updatePlugin) }
        if let connected {
            if let installed, connected.version != installed { return .init(.attention, "Restart Lightroom Classic to load the new plugin") }
            return .init(.ok, connected.catalog.map { "Connected · " + $0 } ?? "Connected")
        }
        if !isRunning { return .init(.off, "Not running", isInstalled ? .openLightroom : nil) }
        // It may still be starting, run from before the plugin was installed, or be connected to another copy of ImageFlow.
        return .init(.attention, "Not connected. If it stays so, restart Lightroom Classic or quit other copies of ImageFlow")
    }
    /// The plugin's version, or what is unusual about it.
    public var pluginLabel: String {
        switch plugin {
        case .missing: "Plugin not installed"
        case .linked: "Plugin linked to a development copy"
        case .unknown: "Plugin version unknown"
        case .newer: "Plugin \(installed ?? "") (newer than this app)"
        case .outdated: "Plugin \(installed ?? "") → \(available ?? "")"
        case .current: "Plugin \(installed ?? "")"
        }
    }
    public var canReinstall: Bool { available != nil && (plugin == .current || plugin == .newer || plugin == .unknown) }
}

extension SourceStatus {
    /// Of Apple Photos. `access`: as desktop/photos-library.ts names it.
    public init(photos access: String) { self.init(photos: access, on: .current) }
    init(photos access: String, on platform: PlatformCapabilities) {
        switch access {
        case "authorized": self.init(.ok, "Allowed to read the Photos library")
        case "limited": self.init(.ok, "Allowed to read selected photos", .openSystemSettings)
        case "notDetermined": self.init(.attention, "Not asked yet", .allowPhotos)
        case "denied": self.init(.attention, "Not allowed to read the Photos library", .openSystemSettings)
        case "restricted": self.init(.off, "Access is restricted on " + platform.deviceName)
        case "unsupported-system": self.init(.off, "Needs macOS 15.2 or later")
        default: self.init(.off, "Not available in this build")
        }
    }
}

/// A row of the Agents pane.
public struct AgentAppRow: Identifiable, Equatable, Sendable {
    /// `nil`: ImageFlow is not in it. The others as `AgentAppState` has them.
    public enum State: String, Sendable { case added, outdated, off, plugin }
    public let id: String, name: String
    public var state: State?
    /// The place of the app, for its icon.
    public var application: URL?
    public init(id: String, name: String, state: State? = nil, application: URL? = nil) { (self.id, self.name, self.state, self.application) = (id, name, state, application) }

    /// What is wrong, in words; nil when nothing is.
    public var problem: String? {
        switch state {
        case .outdated: "Added for another copy of ImageFlow"
        case .off: "Turned off in " + name
        default: nil
        }
    }
    public var stateText: String {
        switch state {
        case nil: "Not added"
        case .added: "Added"
        case .plugin: "Installed as a plugin"
        case .outdated, .off: problem ?? ""
        }
    }
    /// The button's; nil where there is nothing to do: Claude Code's plugin brings the connection itself.
    public var buttonTitle: String? {
        switch state {
        case nil: "Add"
        case .added: "Add Again"
        case .outdated: "Update"
        case .off: id == "claude" ? "Reinstall" : "Turn On"
        case .plugin: nil
        }
    }
}

/// What helps when iCloud does not take the books.
public enum SyncWayOut: String, Sendable {
    case manageStorage, signIn
    public var title: String { self == .manageStorage ? "Manage Storage…" : "Open System Settings" }
}

/// How sync stands, in words for the Sync pane.
public struct SyncStanding: Equatable, Sendable {
    public let text: String, isProblem: Bool, account: String?, wayOut: SyncWayOut?

    /// `problem`: why nothing syncs though a storage is chosen. `isConnected`: the storage could be reached; nil while it is being asked. `needsSignIn`, `hasNoRoom`: what a book said.
    public init(_ setting: SyncSetting?, hasICloud: Bool, problem: String?, isConnected: Bool?, summary: SyncOverview.Summary, needsSignIn: Bool = false, hasNoRoom: Bool = false,
                on platform: PlatformCapabilities = .current) {
        let isCloud = setting == .iCloud
        func words() -> String {
            if let problem { return problem }
            guard setting != nil else { return hasICloud ? "Off" : "Off. iCloud sync requires a signed release of ImageFlow." }
            if needsSignIn { return "Sign in to iCloud in System Settings to sync." }
            if hasNoRoom { return (isCloud ? "Your iCloud storage is full." : "The sync folder’s disk is full.") + " Changes that do not fit are saved on \(platform.deviceName)." }
            switch summary {
            case .unavailable: return "Connecting…"
            case .syncing: return "Syncing…"
            case .needsUser(let count): return count == 1 ? "On. One book needs you." : "On. \(count) books need you."
            case .waitingForNetwork: return "On. Waiting for the network."
            case .failing: return "On. Some books could not be synced. ImageFlow tries again."
            case .idle: return "On"
            }
        }
        text = words()
        isProblem = problem != nil || setting != nil && (needsSignIn || hasNoRoom)
        account = !isCloud || !hasICloud ? nil : isConnected == nil ? "Checking…" : isConnected == true && !needsSignIn ? "Signed in" : "Not connected"
        // Without the entitlements there is nothing in System Settings that helps.
        wayOut = !isCloud || !hasICloud ? nil : problem != nil || needsSignIn ? .signIn : hasNoRoom ? .manageStorage : nil
    }
}
