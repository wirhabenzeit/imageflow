import AppKit
import ImageFlowAgentTools
import ImageFlowBookCore
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowSyncConnection
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Settings… of the app menu: the panes of `ImageFlowUI` as tabs in the toolbar of a window that is as tall as its pane, as a `Settings` scene has them. The app has no scenes, so the window is AppKit's.
@MainActor
final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let access: AgentAccess
    private let sync: AppSync
    private let userData: URL, pictures: PictureLibraries?
    let state: AppSettingsState
    private let tabs = SettingsTabs()
    /// Observes app launches/quits via NSWorkspace while the Sources pane is visible so Lightroom status updates without polling.
    private var workspaceObservers: [NSObjectProtocol] = []
    private var plugin: PictureWatch?, photos: PhotosSubscription?
    private static let lastPane = "SettingsPane"
    /// Checks choose the folder without the panel.
    static var folder: URL? { get { AppPorts.presetPlaces[.syncFolder] } set { AppPorts.presetPlaces[.syncFolder] = newValue } }

    init(_ access: AgentAccess, _ sync: AppSync, _ updates: UpdatesState, userData: URL, pictures: PictureLibraries?) {
        state = AppSettingsState(updates: updates)
        (self.access, self.sync, self.userData, self.pictures) = (access, sync, userData, pictures)
        super.init(window: NSWindow([.titled, .closable]))
        wire()
        state.version = Self.version
        state.isShowingBooksWithWebKit = engine is WebKitEngine
        access.onChange { [weak self] in self?.refresh() }
        sync.onChange { [weak self] in self?.refresh() }
        refresh()
        for pane in SettingsPane.allCases { tabs.add(pane, state) }
        tabs.onShow = { [weak self] pane in self?.shown(pane) }
        guard let window else { return }
        setUpWindow()
        window.contentViewController = tabs
        window.toolbarStyle = .preference
        select(BookJobs.automated ? .general : UserDefaults.standard.string(forKey: Self.lastPane).flatMap(SettingsPane.init) ?? .general)
        window.center()
        plugin = pictures?.watchPlugin { [weak self] in Task { @MainActor in self?.lookAtLightroom() } }
        photos = PhotosLibraries.shared.subscribe { [weak self] event in if case .status = event { Task { @MainActor in self?.lookAtPhotos() } } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var pane: SettingsPane { tabs.pane }
    func select(_ pane: SettingsPane) { tabs.show(pane) }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        shown(pane)
    }
    /// Other apps may have changed what they have, and System Settings what is allowed.
    func windowDidBecomeKey(_ notification: Notification) { look() }
    func windowWillClose(_ notification: Notification) {
        stopWorkspaceObservers()
    }

    private func stopWorkspaceObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { center.removeObserver(observer) }
        workspaceObservers = []
    }

    private func shown(_ pane: SettingsPane) {
        if !BookJobs.automated { UserDefaults.standard.set(pane.rawValue, forKey: Self.lastPane) }
        stopWorkspaceObservers()
        if pane == .sources, window?.isVisible == true {
            let center = NSWorkspace.shared.notificationCenter
            let names: [Notification.Name] = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification]
            workspaceObservers = names.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.look() }
                }
            }
        }
        look()
    }
    private func look() {
        guard window?.isVisible == true else { return }
        switch pane {
        case .general: break
        case .sources:
            lookAtLightroom()
            lookAtPhotos()
        case .sync: refresh()
        case .agents: lookAtAgentApps()
        }
    }

    private func wire() {
        state.onSetAppearance = { [weak self] in self?.set(appearance: $0) }
        state.onSetShowsBooksWithWebKit = { [weak self] in self?.set(webKit: $0) }
        state.onSource = { [weak self] in self?.act($0) }
        state.onAddAgent = { [weak self] id in if let app = AgentApp(rawValue: id) { self?.add(to: app) } }
        state.onCopyConfiguration = { [weak self] in self?.copyConfiguration() }
        state.onSyncWayOut = { _ in Outside.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings:icloud")!) }
        state.onSyncTemplatesHere = { [weak self] in self?.sync.templates.answer(.syncHere, to: nil, self?.sync.connection?.storage.id) }
        state.onSetAgents = { [weak self] enabled in self?.setAgents(enabled) }
        state.onChooseSync = { [weak self] choice in self?.chooseSync(choice) }
        state.onChangeFolder = { [weak self] in self?.changeFolder() }
        state.onSetAutomatically = { [weak self] isOn in self?.setAutomatically(isOn) }
        state.onSetKeepOriginals = { [weak self] isOn in self?.setKeepOriginals(isOn) }
        state.onManageSyncedBooks = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil) }
    }

    private func show(_ error: Error) {
        DispatchQueue.main.async { [weak self] in if let window = self?.window { AppPorts.tell(error, on: window) } }
    }

    // MARK: General

    private func set(appearance: AppAppearance) {
        do { try sync.settings.set(appearance: appearance) } catch { show(error) }
        refresh()
        appearance.apply()
    }

    private func set(webKit: Bool) {
        do { try sync.settings.set(showsBooksWithWebKit: webKit) } catch { show(error) }
        refresh()
    }

    // MARK: Sources

    private func lookAtLightroom() {
        guard window?.isVisible == true, pane == .sources, let app = OtherApps.lightroom else { return }
        let place = LightroomApp.application(in: OtherApps.agents.applications), connected = pictures?.plugin
        Task {
            let isRunning = await app.isRunning()
            let plugin = await Task.detached { app.pluginStatus() }.value
            let facts = LightroomFacts(isInstalled: place != nil, isRunning: isRunning || connected != nil, plugin: .init(plugin.state), installed: plugin.installed, available: plugin.available,
                                       connected: connected.map { ($0.version, $0.catalogName) })
            if state.lightroom != facts { state.lightroom = facts }
            state.lightroomIcon = place
        }
    }
    private func lookAtPhotos() {
        let access = PhotosLibraries.shared.status
        if state.photosAccess != access { state.photosAccess = access }
        let photos = URL(fileURLWithPath: "/System/Applications/Photos.app")
        state.photosIcon = FileManager.default.fileExists(atPath: photos.path) ? photos : nil
    }
    private func act(_ action: SourceStatus.Action) {
        switch action {
        case .openSystemSettings: Outside.open(BookWindowController.photosPrivacySettings)
        case .allowPhotos:
            Task {
                state.photosAccess = await PhotosLibraries.shared.requestAccess()
                pictures?.checkAccess()
            }
        case .openLightroom: withLightroom { try await $0.launch(); return nil }
        case .installPlugin, .updatePlugin: withLightroom { try await $0.installPlugin() }
        }
    }
    private func withLightroom(_ work: @escaping @Sendable (LightroomApp) async throws -> String?) {
        guard let app = OtherApps.lightroom, !state.isLightroomBusy else { return }
        (state.isLightroomBusy, state.lightroomError, state.lightroomNotice) = (true, nil, nil)
        Task {
            do { state.lightroomNotice = try await work(app) } catch { state.lightroomError = error.localizedDescription }
            state.isLightroomBusy = false
            lookAtLightroom()
        }
    }

    // MARK: Agents

    func setAgents(_ enabled: Bool) {
        do { try access.set(enabled) } catch {
            refresh()
            if let window { AppPorts.tell(error, on: window) }
        }
    }

    private func lookAtAgentApps() {
        let apps = OtherApps.agents, launch = OtherApps.agentLaunch(userData)
        Task {
            let states = await Task.detached { apps.installed(launch) }.value
            show(states, found: Set(state.agentApps.compactMap { AgentApp(rawValue: $0.id) }))
            // Slower: it asks the login shell. Their rows appear when it has answered.
            show(states, found: await apps.found())
        }
    }
    private func show(_ states: [AgentApp: AgentAppState], found: Set<AgentApp>) {
        let rows = AgentApp.allCases.filter { $0.isShownAlways || found.contains($0) }.map {
            AgentAppRow(id: $0.rawValue, name: $0.name, state: states[$0].flatMap { AgentAppRow.State(rawValue: $0.rawValue) }, application: OtherApps.agents.application(of: $0))
        }
        if rows != state.agentApps { state.agentApps = rows }
    }
    private func add(to app: AgentApp) {
        guard state.addingTo == nil else { return }
        (state.addingTo, state.agentNotice, state.agentError, state.hasCopiedConfiguration) = (app.rawValue, nil, nil, false)
        let launch = OtherApps.agentLaunch(userData)
        Task {
            do {
                state.agentNotice = app == .claude ? try await OtherApps.offerExtension(launch, in: userData, version: Self.version) : try await OtherApps.agents.add(launch, to: app)
            } catch { state.agentError = error.localizedDescription }
            state.addingTo = nil
            lookAtAgentApps()
        }
    }
    private func copyConfiguration() {
        let text = OtherApps.agentLaunch(userData).configuration
        (state.agentNotice, state.agentError) = (nil, nil)
        // The user may have something there while a check runs.
        if BookJobs.automated { Outside.note(text) } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        state.hasCopiedConfiguration = true
    }

    // MARK: Sync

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
        guard let window else { return }
        let asked = AppPorts.Opening(purpose: .syncFolder, message: "Choose the folder that books sync through, such as one on a drive that you use with several Macs.", prompt: "Choose",
                                     files: false, folders: true, makesFolders: true)
        AppPorts.current.chooseFolder(asked, window) { [weak self] in self?.use($0?.first) }
    }

    private func use(_ folder: URL?) {
        guard let folder else { return }
        do { set(sync: try SyncSetting.choosing(folder)) } catch { show(error) }
    }

    private func set(sync next: SyncSetting?) {
        do { try sync.choose(next) } catch { show(error) }
        refresh()
    }

    private func refresh() {
        state.appearance = sync.settings.appearance
        state.showsBooksWithWebKit = sync.settings.showsBooksWithWebKit
        state.syncChoice = AppSettingsState.SyncChoice(sync.setting)
        state.canChooseICloud = SyncConnection.hasICloud
        state.canChooseFolder = !CheckMode.isRelease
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
        let books = Array(sync.overview.open.values) + Array(sync.overview.closed.values)
        let standing = SyncStanding(sync.setting, hasICloud: SyncConnection.hasICloud, problem: sync.problem, isConnected: sync.connection.map { _ in sync.problem == nil }, summary: sync.overview.summary,
                                    needsSignIn: books.contains { if case .signInNeeded = $0.state { true } else { false } },
                                    hasNoRoom: books.contains { if case .storageFull = $0.state { true } else { $0.originalsHaveNoRoom } })
        (state.syncStatus, state.syncHasProblem, state.syncAccount, state.syncWayOut) = (standing.text, standing.isProblem, standing.account, standing.wayOut)

        let templates = sync.templates.line
        (state.templatesStatus, state.templatesHaveProblem, state.canSyncTemplatesHere) = (templates?.text, templates?.isProblem ?? false, sync.templates.status.pause == .otherRemote)

        state.agentsEnabled = access.isOn
        state.agentsStatus = access.words
        state.agentsHasProblem = access.problem != nil
    }
}

extension AgentAccess {
    /// How it stands, for Settings and the status bar.
    var words: String {
        if let problem { return problem }
        guard isOn else { return "Off" }
        let names = Set(clients.map(\.name)).sorted()
        return names.isEmpty ? "On. No agent is connected." : "Connected: " + names.formatted(.list(type: .and))
    }
}

extension AppAppearance {
    @MainActor func apply() {
        switch self {
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .system: NSApp.appearance = nil
        }
    }
}

private extension LightroomFacts.Plugin {
    init(_ state: LightroomApp.PluginStatus.State) {
        switch state {
        case .missing: self = .missing
        case .linked: self = .linked
        case .unknown: self = .unknown
        case .outdated: self = .outdated
        case .newer: self = .newer
        case .current: self = .current
        }
    }
}

/// The tabs, and the size of the window, which follows the pane that is shown with its top edge where it was.
@MainActor
private final class SettingsTabs: NSTabViewController {
    var onShow: (SettingsPane) -> Void = { _ in }
    private var heights: [SettingsPane: CGFloat] = [:]
    var pane: SettingsPane { SettingsPane.allCases[max(0, selectedTabViewItemIndex)] }

    init() {
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        transitionOptions = []
        canPropagateSelectedChildViewControllerTitle = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func add(_ pane: SettingsPane, _ state: AppSettingsState) {
        let host = NSHostingController(rootView: SettingsPaneView(pane, state: state) { [weak self] height in
            guard let self, heights[pane] != height else { return }
            heights[pane] = height
            // Not while SwiftUI lays the pane out.
            if pane == self.pane { DispatchQueue.main.async { self.fit() } }
        })
        // The window has the size of the pane, and not the pane that of the window: with constraints from SwiftUI both would push each other.
        host.sizingOptions = []
        host.title = pane.title
        heights[pane] = host.sizeThatFits(in: NSSize(width: SettingsPaneView.width, height: 10_000)).height
        let item = NSTabViewItem(viewController: host)
        (item.label, item.identifier, item.image) = (pane.title, pane.rawValue, NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil))
        addTabViewItem(item)
    }
    func show(_ pane: SettingsPane) {
        selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: pane)!
        fit()
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        fit()
        onShow(pane)
    }

    private func fit() {
        guard let window = view.window, let height = heights[pane], tabViewItems.count == SettingsPane.allCases.count else { return }
        window.title = pane.title
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: SettingsPaneView.width, height: height))).size
        var frame = window.frame
        guard frame.size != size else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(frame, display: true, animate: window.isVisible && !BookJobs.automated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}
