import ImageFlowSyncSetup
import Observation
import SwiftUI

/// Observable state for application Settings (Agent access on macOS, Sync on macOS & iPadOS).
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

    // MARK: Agent access (macOS)
    public var showsAgents = true
    public var agentsEnabled = false
    public var agentsStatus = "Off"
    public var agentsHasProblem = false

    // MARK: Sync
    public var syncChoice: SyncChoice = .off
    public var canChooseICloud = false
    public var folderName = ""
    public var folderPath = ""
    public var syncStatus = "Off"
    public var syncHasProblem = false
    public var syncAutomatically = true
    public var keepOriginals = true
    public var syncIsConfigured = false

    // MARK: Actions
    @ObservationIgnored public var onSetAgents: ((Bool) -> Void)?
    @ObservationIgnored public var onChooseSync: ((SyncChoice) -> Void)?
    @ObservationIgnored public var onChangeFolder: (() -> Void)?
    @ObservationIgnored public var onSetAutomatically: ((Bool) -> Void)?
    @ObservationIgnored public var onSetKeepOriginals: ((Bool) -> Void)?
    @ObservationIgnored public var onManageSyncedBooks: (() -> Void)?

    public init() {}

    // MARK: - Test hooks (preserving DocumentTestControl JSON contract)

    public var texts: [String] {
        var list: [String] = []
        if showsAgents {
            list += ["Agent access", "Lets agents such as Claude Code and Codex on this Mac use the books that are open.", agentsStatus]
        }
        list += ["Sync", "Keeps books the same on your Macs. A book syncs once you choose File → Sync → Start Syncing for it.", "Sync through:"]
        if syncChoice == .folder, !folderName.isEmpty { list.append(folderName) }
        list.append(syncStatus)
        return list.filter { !$0.isEmpty }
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
        titles.append("Folder")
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
        case "Folder": onChooseSync?(.folder); return true
        case "Change…" where syncChoice == .folder: onChangeFolder?(); return true
        case "Sync automatically" where syncIsConfigured: onSetAutomatically?(!syncAutomatically); return true
        case "Keep originals on this Mac" where syncIsConfigured: onSetKeepOriginals?(!keepOriginals); return true
        case "Manage Synced Books…" where syncIsConfigured: onManageSyncedBooks?(); return true
        default: return false
        }
    }
}

/// Cross-platform SwiftUI Settings content view.
public struct AppSettingsContentView: View {
    public let state: AppSettingsState
    public init(state: AppSettingsState) { self.state = state }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if os(macOS)
            if state.showsAgents {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Agent access")
                            .font(.headline)
                        Text("Lets agents such as Claude Code and Codex on this Mac use the books that are open.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(state.agentsStatus)
                            .font(.footnote)
                            .foregroundStyle(state.agentsHasProblem ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 340, alignment: .leading)
                    Spacer(minLength: 0)
                    Toggle("Allow agents to use open books", isOn: Binding { state.agentsEnabled } set: { state.onSetAgents?($0) })
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel("Allow agents to use open books")
                }
                Divider()
            }
            #endif

            VStack(alignment: .leading, spacing: 6) {
                Text("Sync")
                    .font(.headline)
                Text("Keeps books the same on your Macs. A book syncs once you choose File → Sync → Start Syncing for it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Text("Sync through:")
                    Picker("Sync through:", selection: Binding { state.syncChoice } set: { state.onChooseSync?($0) }) {
                        Text("Off").tag(AppSettingsState.SyncChoice.off)
                        Text("iCloud").tag(AppSettingsState.SyncChoice.iCloud)
                            .selectionDisabled(!state.canChooseICloud && state.syncChoice != .iCloud)
                        Text("Folder").tag(AppSettingsState.SyncChoice.folder)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    if state.syncChoice == .folder {
                        Text(state.folderName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 150, alignment: .leading)
                            .help(state.folderPath)
                        Button("Change…") { state.onChangeFolder?() }
                            .controlSize(.small)
                    }
                }

                Text(state.syncStatus)
                    .font(.footnote)
                    .foregroundStyle(state.syncHasProblem ? Color.red : Color.secondary)
                    .frame(maxWidth: 380, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)

                Toggle("Sync automatically", isOn: Binding { state.syncAutomatically } set: { state.onSetAutomatically?($0) })
                    .disabled(!state.syncIsConfigured)
                    .help("Books take changes from your other Macs when they open or come to the front, and send their own after you stop editing and when they close. A book changed on two Macs waits for File → Sync → Sync Now.")

                Toggle("Keep originals on this Mac", isOn: Binding { state.keepOriginals } set: { state.onSetKeepOriginals?($0) })
                    .disabled(!state.syncIsConfigured)
                    .help("Synced books download their originals in the background. Off: only previews, until File → Sync → Download Originals.")
                    .padding(.bottom, 6)

                Button("Manage Synced Books…") { state.onManageSyncedBooks?() }
                    .disabled(!state.syncIsConfigured)
            }
        }
        .padding(20)
        .frame(minWidth: 440, alignment: .leading)
    }
}
