import AppKit
import ImageFlowAgentTools
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowSettings
import ImageFlowSyncCloudKit
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Settings… of the app menu: the panes of `ImageFlowUI` as tabs in the toolbar of a window that is as tall as its pane, as a `Settings` scene has them. The app has no scenes, so the window is AppKit's.
@MainActor
final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private let access: AgentAccess
    private let sync: AppSync
    private let userData: URL, pictures: PictureLibraries?, photosLibrary: any PhotosLibraryPort, apps: OtherApps, ports: AppPorts, preferences: PanelPreferences
    let state: AppSettingsState
    private let tabs: SettingsTabs
    /// Observes app launches/quits via NSWorkspace while the Sources pane is visible so Lightroom status updates without polling.
    private var workspaceObservers: [NSObjectProtocol] = []
    private var plugin: PictureWatch?, photos: PhotosSubscription?
    private static let lastPane = "SettingsPane"
    /// `isShowingBooksWithWebKit`: in this run; a change counts from the next launch on.
    init(_ access: AgentAccess, _ sync: AppSync, _ updates: UpdatesState, userData: URL, pictures: PictureLibraries?, isShowingBooksWithWebKit: Bool, services: AppServices) {
        state = AppSettingsState(updates: updates)
        (photosLibrary, apps, ports, preferences) = (services.windows.photos, services.otherApps, services.ports, services.windows.preferences)
        tabs = SettingsTabs(grows: services.ports.isAttended)
        (self.access, self.sync, self.userData, self.pictures) = (access, sync, userData, pictures)
        super.init(window: NSWindow([.titled, .closable]))
        wire()
        state.version = Self.version
        state.isShowingBooksWithWebKit = isShowingBooksWithWebKit
        state.canChooseFolder = services.canSyncThroughFolder
        state.readSyncing = { [sync] in Self.syncing(sync) }
        state.readAgents = { [access] in .init(isOn: access.isOn, status: access.words, hasProblem: access.problem != nil) }
        refresh()
        for pane in SettingsPane.allCases { tabs.add(pane, state) }
        tabs.onShow = { [weak self] pane in self?.shown(pane) }
        guard let window else { return }
        setUpWindow()
        window.contentViewController = tabs
        window.toolbarStyle = .preference
        select((preferences.object(Self.lastPane) as? String).flatMap(SettingsPane.init) ?? .general)
        window.center()
        plugin = pictures?.watchPlugin { [weak self] in Task { @MainActor in self?.lookAtLightroom() } }
        photos = photosLibrary.subscribe { [weak self] event in if case .status = event { Task { @MainActor in self?.lookAtPhotos() } } }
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
        preferences.set(pane.rawValue, Self.lastPane)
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
        case .general: lookAtNotices()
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
        state.onSetNotifies = { [weak self] in self?.set(notifies: $0) }
        state.onAllowNotices = { [weak self] in
            self?.lookAtNotices(asks: true) { [weak self] isAllowed in
                let id = Bundle.main.bundleIdentifier ?? ""
                // macOS asks once. After that only System Settings has it.
                if !isAllowed { self?.ports.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=" + id)!) }
            }
        }
        state.onSource = { [weak self] in self?.act($0) }
        state.onAddAgent = { [weak self] id in if let app = AgentApp(rawValue: id) { self?.add(to: app) } }
        state.onCopyConfiguration = { [weak self] in self?.copyConfiguration() }
        state.onSyncWayOut = { [ports] _ in ports.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings:icloud")!) }
        state.onSyncTemplatesHere = { [weak self] in self?.sync.templates.answer(.syncHere, to: nil, self?.sync.connection?.storage.id) }
        state.onSetAgents = { [weak self] enabled in self?.setAgents(enabled) }
        state.onChooseSync = { [weak self] choice in self?.chooseSync(choice) }
        state.onChangeFolder = { [weak self] in self?.changeFolder() }
        state.onSetAutomatically = { [weak self] isOn in self?.setAutomatically(isOn) }
        state.onSetKeepOriginals = { [weak self] isOn in self?.setKeepOriginals(isOn) }
        state.onManageSyncedBooks = { NSApp.sendAction(#selector(DocumentAppDelegate.showSyncedBooks(_:)), to: nil, from: nil) }
    }

    private func show(_ error: Error) {
        DispatchQueue.main.async { [weak self] in if let window = self?.window { self?.ports.tell(error, on: window) } }
    }

    // MARK: General

    private func set(appearance: AppAppearance) {
        do { try sync.settings.set(appearance: appearance) } catch { show(error) }
        refresh()
        // What was kept, which the next launch will have too, and not what was asked for.
        state.choices.appearance.apply()
    }

    private func set(webKit: Bool) {
        do { try sync.settings.set(showsBooksWithWebKit: webKit) } catch { show(error) }
        refresh()
    }

    /// macOS is asked for permission when the user wants notifications, and not before.
    private func set(notifies: Bool) {
        do { try sync.settings.set(notifiesOfLongWork: notifies) } catch { show(error) }
        refresh()
        lookAtNotices(asks: true)
    }
    private func lookAtNotices(asks: Bool = false, then: @escaping (Bool) -> Void = { _ in }) {
        guard state.choices.notifiesOfLongWork else { return }
        ports.mayNotify(asks: asks) { [weak self] isAllowed in
            self?.state.areNoticesAllowed = isAllowed
            then(isAllowed)
        }
    }

    // MARK: Sources

    private func lookAtLightroom() {
        guard window?.isVisible == true, pane == .sources, let app = apps.lightroom else { return }
        let place = LightroomApp.application(in: apps.agents.applications), connected = pictures?.plugin
        Task {
            let isRunning = await app.isRunning()
            let plugin = await offMain { app.pluginStatus() }
            let facts = LightroomFacts(isInstalled: place != nil, isRunning: isRunning || connected != nil, plugin: .init(plugin.state), installed: plugin.installed, available: plugin.available,
                                       connected: connected.map { ($0.version, $0.catalogName) })
            if state.lightroom != facts { state.lightroom = facts }
            state.lightroomIcon = place
        }
    }
    private func lookAtPhotos() {
        let access = photosLibrary.status
        if state.photosAccess != access { state.photosAccess = access }
        let photos = URL(fileURLWithPath: "/System/Applications/Photos.app")
        state.photosIcon = FileManager.default.fileExists(atPath: photos.path) ? photos : nil
    }
    private func act(_ action: SourceStatus.Action) {
        switch action {
        case .openSystemSettings: ports.open(AssetOperationsController.photosPrivacySettings)
        case .allowPhotos:
            Task {
                state.photosAccess = await photosLibrary.requestAccess()
                pictures?.checkAccess()
            }
        case .openLightroom: withLightroom { try await $0.launch(); return nil }
        case .installPlugin, .updatePlugin: withLightroom { try await $0.installPlugin() }
        }
    }
    private func withLightroom(_ work: @escaping @Sendable (LightroomApp) async throws -> String?) {
        guard let app = apps.lightroom, !state.isLightroomBusy else { return }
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
            state.showWhatIs()
            if let window { ports.tell(error, on: window) }
        }
    }

    private func lookAtAgentApps() {
        let apps = apps.agents, launch = OtherApps.agentLaunch(userData)
        Task {
            let states = await offMain { apps.installed(launch) }
            show(states, found: Set(state.agentApps.compactMap { AgentApp(rawValue: $0.id) }))
            // Slower: it asks the login shell. Their rows appear when it has answered.
            show(states, found: await apps.found())
        }
    }
    private func show(_ states: [AgentApp: AgentAppState], found: Set<AgentApp>) {
        let rows = AgentApp.allCases.filter { $0.isShownAlways || found.contains($0) }.map {
            AgentAppRow(id: $0.rawValue, name: $0.name, state: states[$0].flatMap { AgentAppRow.State(rawValue: $0.rawValue) }, application: apps.agents.application(of: $0))
        }
        if rows != state.agentApps { state.agentApps = rows }
    }
    private func add(to app: AgentApp) {
        guard state.addingTo == nil else { return }
        (state.addingTo, state.agentNotice, state.agentError, state.hasCopiedConfiguration) = (app.rawValue, nil, nil, false)
        let launch = OtherApps.agentLaunch(userData)
        Task {
            do {
                state.agentNotice = app == .claude ? try await apps.offerExtension(launch, in: userData, version: Self.version, ports) : try await apps.agents.add(launch, to: app)
            } catch { state.agentError = error.localizedDescription }
            state.addingTo = nil
            lookAtAgentApps()
        }
    }
    private func copyConfiguration() {
        let text = OtherApps.agentLaunch(userData).configuration
        (state.agentNotice, state.agentError) = (nil, nil)
        ports.copy(text)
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
        // The storage stays what it is until there is a folder.
        state.showWhatIs()
        guard let window else { return }
        let asked = AppPorts.Opening(purpose: .syncFolder, message: "Choose the folder that books sync through, such as one on a drive that you use with several Macs.", prompt: "Choose",
                                     files: false, folders: true, makesFolders: true)
        ports.chooseFolder(asked, on: window) { [weak self] in self?.use($0?.first) }
    }

    private func use(_ folder: URL?) {
        guard let folder else { return }
        do { set(sync: try SyncSetting.choosing(folder)) } catch { show(error) }
    }

    private func set(sync next: SyncSetting?) {
        do { try sync.choose(next) } catch {
            state.showWhatIs()
            show(error)
        }
    }

    private func refresh() {
        state.choices = .init(sync.settings)
        // Also what could not be kept.
        state.showWhatIs()
    }
    private static func syncing(_ sync: AppSync) -> AppSettingsState.Syncing {
        let books = Array(sync.overview.open.values) + Array(sync.overview.closed.values), hasICloud = SyncConnection.hasICloud, templates = sync.templates.line
        var syncing = AppSettingsState.Syncing()
        (syncing.setting, syncing.canChooseICloud) = (sync.setting, hasICloud)
        syncing.standing = SyncStanding(sync.setting, hasICloud: hasICloud, problem: sync.problem, isConnected: sync.connection.map { _ in sync.problem == nil }, summary: sync.overview.summary,
                                        needsSignIn: books.contains { if case .signInNeeded = $0.state { true } else { false } },
                                        hasNoRoom: books.contains { if case .storageFull = $0.state { true } else { $0.originalsHaveNoRoom } })
        (syncing.templatesStatus, syncing.templatesHaveProblem, syncing.canSyncTemplatesHere) = (templates?.text, templates?.isProblem ?? false, sync.templates.status.pause == .otherRemote)
        return syncing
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

    /// Whether the window is seen to take the height of another pane.
    private let grows: Bool

    init(grows: Bool) {
        self.grows = grows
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
        window.setFrame(frame, display: true, animate: window.isVisible && grows && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
}
