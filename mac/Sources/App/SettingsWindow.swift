import AppKit
import ImageFlowSyncSetup

/// Settings… of the app menu. The switch for agents, and what books sync through.
@MainActor
final class SettingsWindow: NSWindowController {
    private let access: AgentAccess
    private let sync: AppSync
    private let choices = SyncChoice.allCases.map { NSButton(radioButtonWithTitle: $0.title, target: nil, action: nil) }
    private let place = NSTextField(labelWithString: ""), change = NSButton(title: "Change…", target: nil, action: nil), syncStatus = NSTextField(wrappingLabelWithString: "")
    private let automatically = NSButton(checkboxWithTitle: "Sync automatically", target: nil, action: nil), originals = NSButton(checkboxWithTitle: "Keep originals on this Mac", target: nil, action: nil)
    private let manage = NSButton(title: "Manage Synced Books…", target: nil, action: #selector(DocumentAppDelegate.showSyncedBooks(_:)))
    /// Checks choose the folder without the panel.
    static var folder: URL?
    private enum SyncChoice: CaseIterable {
        case off, iCloud, folder
        var title: String { switch self { case .off: return "Off"; case .iCloud: return "iCloud"; case .folder: return "Folder" } }
        init(_ setting: SyncSetting?) { switch setting { case nil: self = .off; case .iCloud: self = .iCloud; case .folder: self = .folder } }
    }
    private let toggle = NSSwitch(), status = NSTextField(wrappingLabelWithString: "")

    init(_ access: AgentAccess, _ sync: AppSync) {
        (self.access, self.sync) = (access, sync)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = content()
        window.center()
        access.onChange = { [weak self] in self?.refresh() }
        sync.onChange { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func content() -> NSView {
        let title = NSTextField(labelWithString: "Agent access")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let words = NSTextField(wrappingLabelWithString: "Lets agents such as Claude Code and Codex on this Mac use the books that are open.")
        for label in [words, status] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 340).isActive = true
        }
        toggle.target = self
        toggle.action = #selector(changeAgents)
        toggle.setAccessibilityLabel("Allow agents to use open books")
        let texts = NSStackView(views: [title, words, status])
        (texts.orientation, texts.alignment, texts.spacing) = (.vertical, .leading, 4)
        let row = NSStackView(views: [texts, toggle])
        (row.alignment, row.spacing) = (.top, 24)
        let line = NSBox()
        line.boxType = .separator
        let all = NSStackView(views: [row, line, syncSection()])
        (all.orientation, all.alignment, all.spacing) = (.vertical, .leading, 16)
        line.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        all.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: content.topAnchor, constant: 20), content.bottomAnchor.constraint(equalTo: all.bottomAnchor, constant: 20),
            all.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20), content.trailingAnchor.constraint(equalTo: all.trailingAnchor, constant: 20),
        ])
        return content
    }

    /// Sync through: Off, iCloud or a folder (src/SyncSettings.tsx).
    private func syncSection() -> NSView {
        let title = NSTextField(labelWithString: "Sync")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let words = NSTextField(wrappingLabelWithString: "Keeps books the same on your Macs. A book syncs once you choose File → Sync → Start Syncing for it.")
        for label in [words, syncStatus] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 380).isActive = true
        }
        for button in choices { (button.target, button.action) = (self, #selector(chooseSync(_:))) }
        (change.target, change.action, change.controlSize) = (self, #selector(changeFolder), .small)
        place.lineBreakMode = .byTruncatingMiddle
        place.widthAnchor.constraint(lessThanOrEqualToConstant: 150).isActive = true
        let through = NSStackView(views: [NSTextField(labelWithString: "Sync through:")] + choices + [place, change])
        through.spacing = 10
        for button in [automatically, originals] { (button.target, button.action) = (self, #selector(changeOption(_:))) }
        automatically.toolTip = "Books take changes from your other Macs when they open or come to the front, and send their own after you stop editing and when they close. A book changed on two Macs waits for File → Sync → Sync Now."
        originals.toolTip = "Synced books download their originals in the background. Off: only previews, until File → Sync → Download Originals."
        let section = NSStackView(views: [title, words, through, syncStatus, automatically, originals, manage])
        section.setCustomSpacing(12, after: syncStatus)
        section.setCustomSpacing(12, after: originals)
        (section.orientation, section.alignment, section.spacing) = (.vertical, .leading, 6)
        return section
    }
    @objc private func changeOption(_ sender: NSButton) {
        let isOn = sender.state == .on
        do { if sender === automatically { try sync.set(automatically: isOn) } else { try sync.set(originals: isOn) } } catch { show(error) }
        refresh()
    }
    @objc private func chooseSync(_ sender: NSButton) {
        guard let index = choices.firstIndex(of: sender) else { return }
        switch SyncChoice.allCases[index] {
        case .off: set(sync: nil)
        case .iCloud: set(sync: .iCloud)
        case .folder: if SyncChoice(sync.setting) != .folder { changeFolder() }
        }
    }
    @objc private func changeFolder() {
        // Until a folder is chosen the setting is what it was.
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
        // Once the panel is gone.
        DispatchQueue.main.async { [weak self] in if let window = self?.window { NSAlert(error: error).beginSheetModal(for: window) } }
    }
    private func refreshSync() {
        let chosen = SyncChoice(sync.setting)
        for (choice, button) in zip(SyncChoice.allCases, choices) { button.state = choice == chosen ? .on : .off }
        // Never offered by a build that cannot use it.
        choices[SyncChoice.allCases.firstIndex(of: .iCloud)!].isEnabled = SyncConnection.hasICloud || chosen == .iCloud
        (place.isHidden, change.isHidden) = (chosen != .folder, chosen != .folder)
        if case .folder(let folder)? = sync.setting { (place.stringValue, place.toolTip) = (folder.lastPathComponent, folder.path) }
        (automatically.state, originals.state) = (sync.settings.syncAutomatically ? .on : .off, sync.settings.keepOriginals ? .on : .off)
        for button in [automatically, originals, manage] { button.isEnabled = sync.setting != nil }
        syncStatus.stringValue = syncWords
        syncStatus.textColor = sync.problem == nil ? .secondaryLabelColor : .systemRed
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

    @objc private func changeAgents() {
        do { try access.set(toggle.state == .on) } catch {
            refresh()
            if let window { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
    private func refresh() {
        refreshSync()
        toggle.state = access.isOn ? .on : .off
        status.stringValue = words
        status.textColor = access.problem == nil ? .secondaryLabelColor : .systemRed
    }
    private var words: String {
        if let problem = access.problem { return problem }
        guard access.isOn else { return "Off" }
        let names = Set(access.clients.map(\.name)).sorted()
        return names.isEmpty ? "On. No agent is connected." : "Connected: " + names.formatted(.list(type: .and))
    }
}
