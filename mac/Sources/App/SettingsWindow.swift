import AppKit
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Settings… of the app menu: hosts the cross-platform SwiftUI `AppSettingsContentView` inside a macOS window.
@MainActor
final class SettingsWindow: NSWindowController {
    private let access: AgentAccess
    private let sync: AppSync
    let state = AppSettingsState()
    private let host: NSHostingView<AppSettingsContentView>
    /// Checks choose the folder without the panel.
    static var folder: URL?

    init(_ access: AgentAccess, _ sync: AppSync) {
        (self.access, self.sync) = (access, sync)
        host = NSHostingView(rootView: AppSettingsContentView(state: state))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = host
        wire()
        access.onChange = { [weak self] in self?.refresh() }
        sync.onChange { [weak self] in self?.refresh() }
        refresh()
        host.layoutSubtreeIfNeeded()
        window.setContentSize(host.fittingSize)
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func wire() {
        state.onSetAgents = { [weak self] enabled in self?.setAgents(enabled) }
        state.onChooseSync = { [weak self] choice in self?.chooseSync(choice) }
        state.onChangeFolder = { [weak self] in self?.changeFolder() }
        state.onSetAutomatically = { [weak self] isOn in self?.setAutomatically(isOn) }
        state.onSetKeepOriginals = { [weak self] isOn in self?.setKeepOriginals(isOn) }
        state.onManageSyncedBooks = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil) }
    }

    func setAgents(_ enabled: Bool) {
        do { try access.set(enabled) } catch {
            refresh()
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }

    private func chooseSync(_ choice: AppSettingsState.SyncChoice) {
        switch choice {
        case .off: set(sync: nil)
        case .iCloud: set(sync: .iCloud)
        case .folder: if AppSettingsState.SyncChoice(sync.setting) != .folder { changeFolder() }
        }
    }

    private func setAutomatically(_ isOn: Bool) {
        do { try sync.set(automatically: isOn) } catch { show(error) }
        refresh()
    }

    private func setKeepOriginals(_ isOn: Bool) {
        do { try sync.set(originals: isOn) } catch { show(error) }
        refresh()
    }

    private func changeFolder() {
        refresh()
        if BookJobs.automated { return use(Self.folder) }
        guard let window else { return }
        let panel = NSOpenPanel()
        (panel.canChooseFiles, panel.canChooseDirectories, panel.canCreateDirectories, panel.prompt) = (false, true, true, "Choose")
        panel.message = "Choose the folder that books sync through, such as one on a drive that you use with several Macs."
        panel.beginSheetModal(for: window) { [weak self] response in if response == .OK { self?.use(panel.url) } }
    }

    private func use(_ folder: URL?) {
        guard let folder else { return }
        do { set(sync: try SyncSetting.choosing(folder)) } catch { show(error) }
    }

    private func set(sync next: SyncSetting?) {
        do { try sync.choose(next) } catch { show(error) }
        refresh()
    }

    private func show(_ error: Error) {
        DispatchQueue.main.async { [weak self] in if let window = self?.window { NSAlert(error: error).beginSheetModal(for: window) } }
    }

    private func refresh() {
        let chosen = AppSettingsState.SyncChoice(sync.setting)
        state.syncChoice = chosen
        state.canChooseICloud = SyncConnection.hasICloud
        if case .folder(let folder)? = sync.setting {
            state.folderName = folder.lastPathComponent
            state.folderPath = folder.path
        } else {
            state.folderName = ""
            state.folderPath = ""
        }
        state.syncAutomatically = sync.settings.syncAutomatically
        state.keepOriginals = sync.settings.keepOriginals
        state.syncIsConfigured = sync.setting != nil
        state.syncStatus = syncWords
        state.syncHasProblem = sync.problem != nil

        state.agentsEnabled = access.isOn
        state.agentsStatus = agentWords
        state.agentsHasProblem = access.problem != nil
    }

    private var syncWords: String {
        if let problem = sync.problem { return problem }
        guard sync.setting != nil else { return SyncConnection.hasICloud ? "Off" : "Off. iCloud sync requires a signed release of ImageFlow." }
        switch sync.overview.summary {
        case .unavailable: return "Connecting…"
        case .syncing: return "Syncing…"
        case .needsUser(let count): return count == 1 ? "On. One book needs you." : "On. \(count) books need you."
        case .waitingForNetwork: return "On. Waiting for the network."
        case .failing: return "On. Some books could not be synced. ImageFlow tries again."
        case .idle: return "On"
        }
    }

    private var agentWords: String {
        if let problem = access.problem { return problem }
        guard access.isOn else { return "Off" }
        let names = Set(access.clients.map(\.name)).sorted()
        return names.isEmpty ? "On. No agent is connected." : "Connected: " + names.formatted(.list(type: .and))
    }
}
