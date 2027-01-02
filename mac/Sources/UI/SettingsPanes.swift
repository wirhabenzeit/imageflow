import ImageFlowLibrary
import ImageFlowSettings
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The words of the Sync pane that are others on another system.
extension PlatformCapabilities {
    var syncNote: String {
        "Keeps books and your imported templates the same on your \(devicesName). Choosing a storage merges the templates there with those of \(deviceName). A book syncs once you choose File → Sync → Start Syncing for it."
    }
    var syncAutomaticallyHelp: String {
        "Books take changes from your other \(devicesName) when they open or come to the front, and send their own after you stop editing and when they close. A book changed on two \(devicesName) waits for File → Sync → Sync Now."
    }
    var keepOriginals: String { "Keep originals on " + deviceName }
}

/// One pane of Settings (`PlatformCapabilities.settingsPanes`): a form as tall as what it has. `onHeight` is told of that height, also when something comes or goes, for the window around it.
public struct SettingsPaneView: View {
    public static let width: CGFloat = 520
    let pane: SettingsPane, state: AppSettingsState
    let onHeight: (CGFloat) -> Void
    @Environment(\.platformCapabilities) private var platform
    public init(_ pane: SettingsPane, state: AppSettingsState, onHeight: @escaping (CGFloat) -> Void = { _ in }) { (self.pane, self.state, self.onHeight) = (pane, state, onHeight) }

    public var body: some View {
        Form {
            switch pane {
            case .general: GeneralPane(state: state)
            case .sources: SourcesPane(state: state)
            case .sync: SyncPane(state: state)
            case .agents: if platform.supportsAgents { AgentsPane(state: state) }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct GeneralPane: View {
    let state: AppSettingsState
    @Environment(\.platformCapabilities) private var platform
    var body: some View {
        Section {
            Picker("Appearance", selection: Binding { state.choices.appearance } set: { state.onSetAppearance?($0) }) {
                ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } footer: { Footnote("Pages and PDFs keep the template’s colors.") }
        if platform.notifiesOfLongWork {
            Section("Notifications") {
                Toggle(isOn: Binding { state.choices.notifiesOfLongWork } set: { state.onSetNotifies?($0) }) {
                    Text(AppSettingsState.noticesTitle)
                    Text(AppSettingsState.noticesNote)
                }
                if state.lacksPermissionForNotices {
                    LabeledContent { Button(AppSettingsState.allowNoticesTitle) { state.onAllowNotices?() } } label: {
                        Text(AppSettingsState.noticesRefused).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section { LabeledContent("Version", value: state.version) }
        if platform.supportsSparkleUpdates { UpdatesSection(state: state.updates) }
        if platform.choosesEngine {
            Section("Experimental") {
                Toggle(isOn: Binding { state.choices.showsBooksWithWebKit } set: { state.onSetShowsBooksWithWebKit?($0) }) {
                    Text(AppSettingsState.webKitTitle)
                    Text("The engine of the coming iPad app draws the pages in the window. The Book check and PDFs stay as they are, so a line can break elsewhere in a PDF than in the window.")
                }
                if state.choices.showsBooksWithWebKit != state.isShowingBooksWithWebKit { Text(AppSettingsState.engineNote).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }
}

private struct UpdatesSection: View {
    let state: UpdatesState
    private var isBusy: Bool { switch state.phase { case .checking, .downloading: true; default: false } }
    var body: some View {
        Section("Updates") {
            Toggle("Check automatically", isOn: Binding { state.isAutomatic } set: { state.onSetAutomatic?($0) })
                .disabled(!state.canUpdate)
            Picker(selection: Binding { state.channel } set: { state.onSetChannel?($0) }) {
                ForEach(UpdateChannel.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                Text("Channel")
                Text("Beta includes early versions. Switching to Stable does not downgrade the app.")
            }
            .disabled(!state.canCheck)
            HStack {
                if isBusy {
                    if case .downloading(let done?) = state.phase { ProgressView(value: done).frame(width: 80).accessibilityLabel("Downloaded") } else { ProgressView().controlSize(.small) }
                }
                if state.isReady { Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint).accessibilityHidden(true) }
                if let text = state.text { Text(text).font(.callout).foregroundStyle(state.isProblem ? Color.red : Color.secondary).fixedSize(horizontal: false, vertical: true) }
                Spacer()
                if state.isReady { Button(UpdatesState.Command.restart.rawValue) { state.onCommand?(.restart) }.buttonStyle(.borderedProminent) } else {
                    Button(UpdatesState.Command.check.rawValue) { state.onCommand?(.check) }.disabled(!state.canCheck)
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

private struct SourcesPane: View {
    let state: AppSettingsState
    @Environment(\.platformCapabilities) private var platform
    var body: some View {
        if platform.supportsLightroom { lightroom }
        Section {
            SourceRow(name: "Apple Photos", icon: state.photosIcon, symbol: "photo", status: state.photosAccess.map(SourceStatus.init(photos:)), isBusy: false) { state.onSource?($0) }
        } footer: { Footnote("Drag photos from Photos into a book: they are linked, and follow edits made in Photos.") }
    }
    private var lightroom: some View {
        Section {
            let facts = state.lightroom
            SourceRow(name: "Lightroom Classic", icon: state.lightroomIcon, symbol: "photo.stack", status: facts?.status, isBusy: state.isLightroomBusy) { state.onSource?($0) }
            if let facts, facts.plugin != .missing {
                HStack {
                    Text(facts.pluginLabel).foregroundStyle(.secondary)
                    Spacer()
                    if facts.canReinstall { Button("Reinstall") { state.onSource?(.installPlugin) }.disabled(state.isLightroomBusy) }
                }
            }
            if let error = state.lightroomError { Problem(error) }
            if let notice = state.lightroomNotice { Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true) }
        } footer: { Footnote("Select photos in Lightroom Classic, then choose Assets → Import Selected from Lightroom Classic here, or File → Plug-in Extras → Send to ImageFlow there.") }
    }
}

private struct SyncPane: View {
    let state: AppSettingsState
    @Environment(\.platformCapabilities) private var platform
    var body: some View {
        Section {
            Picker("Sync through", selection: Binding { state.syncing.choice } set: { state.onChooseSync?($0) }) {
                Text("Off").tag(AppSettingsState.SyncChoice.off)
                Text("iCloud").tag(AppSettingsState.SyncChoice.iCloud).selectionDisabled(!state.syncing.canChooseICloud && state.syncing.choice != .iCloud)
                if state.offersFolder { Text("Folder").tag(AppSettingsState.SyncChoice.folder) }
            }
            .pickerStyle(.segmented)
            if state.syncing.choice == .folder {
                LabeledContent("Folder") {
                    HStack {
                        Text(state.syncing.folder?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle).help(state.syncing.folder?.path ?? "")
                        Button("Change…") { state.onChangeFolder?() }
                    }
                }
            }
            if let account = state.syncing.standing.account { LabeledContent("iCloud account", value: account) }
            LabeledContent("Status") {
                HStack {
                    Text(state.syncing.standing.text).foregroundStyle(state.syncing.standing.isProblem ? Color.red : Color.secondary).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    if let way = state.syncing.standing.wayOut { Button(way.title) { state.onSyncWayOut?(way) } }
                }
            }
            if let status = state.syncing.templatesStatus {
                LabeledContent("Templates") {
                    HStack {
                        Text(status).foregroundStyle(state.syncing.templatesHaveProblem ? Color.red : Color.secondary).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                        if state.syncing.canSyncTemplatesHere { Button(LibrarySyncNotice.Answer.syncHere.rawValue) { state.onSyncTemplatesHere?() }.help(LibrarySyncNotice.Answer.syncHere.help) }
                    }
                }
            }
        } footer: { Footnote(platform.syncNote) }
        Section {
            Toggle(isOn: Binding { state.choices.syncAutomatically } set: { state.onSetAutomatically?($0) }) {
                Text("Sync automatically")
                Text("Books take changes when they open or come to the front, and send their own after you stop editing.")
            }
            .help(platform.syncAutomaticallyHelp)
            Toggle(isOn: Binding { state.choices.keepOriginals } set: { state.onSetKeepOriginals?($0) }) {
                Text(platform.keepOriginals)
                Text("Off: only previews, until you choose File → Sync → Download Originals.")
            }
            .help("Synced books download their originals in the background. Off: only previews, until File → Sync → Download Originals.")
        }
        .disabled(!state.syncing.isConfigured)
        Section {
            HStack {
                Spacer()
                Button("Manage Synced Books…") { state.onManageSyncedBooks?() }.disabled(!state.syncing.isConfigured)
            }
        }
    }
}

private struct AgentsPane: View {
    let state: AppSettingsState
    var body: some View {
        Section {
            Toggle(isOn: Binding { state.agents.isOn } set: { state.onSetAgents?($0) }) {
                Text("Allow agents to use open books")
                Text(state.agents.status).foregroundStyle(state.agents.hasProblem ? Color.red : Color.secondary)
            }
            .toggleStyle(.switch)
        } footer: { Footnote("Lets agents such as Claude Code and Codex on this Mac use the books that are open.") }
        Section("Add ImageFlow to") {
            ForEach(state.agentApps) { app in AgentRow(app: app, isBusy: state.addingTo != nil, isAdding: state.addingTo == app.id) { state.onAddAgent?(app.id) } }
            HStack(spacing: 10) {
                AppIcon(url: nil, symbol: "powerplug", size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Other apps")
                    Text("Any app that supports MCP").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.hasCopiedConfiguration ? "Copied" : "Copy MCP Configuration") { state.onCopyConfiguration?() }
                    .help("Copy the MCP configuration, to paste into the app’s settings")
            }
            if let error = state.agentError { Problem(error) }
            if let notice = state.agentNotice { Label(notice, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct AgentRow: View {
    let app: AgentAppRow, isBusy: Bool, isAdding: Bool, add: () -> Void
    var body: some View {
        HStack(spacing: 10) {
            AppIcon(url: app.application, symbol: app.id == "claude" || app.id == "codex" ? "sparkles" : "terminal", size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                HStack(spacing: 4) {
                    if app.state == .added || app.state == .plugin { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true) }
                    if app.problem != nil { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                    Text(app.stateText).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
            Spacer()
            if isAdding { ProgressView().controlSize(.small) }
            if let title = app.buttonTitle { Button(title, action: add).disabled(isBusy).accessibilityLabel(title + ", " + app.name) }
        }
    }
}

private struct SourceRow: View {
    let name: String, icon: URL?, symbol: String, status: SourceStatus?, isBusy: Bool
    let act: (SourceStatus.Action) -> Void
    private var color: Color {
        switch status?.tone { case .ok: .green; case .attention: .orange; case .off, nil: .secondary }
    }
    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: icon, symbol: symbol, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(status?.text ?? "Checking…").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if isBusy { ProgressView().controlSize(.small) }
            if let action = status?.action { Button(action.title) { act(action) }.disabled(isBusy) }
        }
    }
}

/// The icon of an app on this Mac, or a symbol.
private struct AppIcon: View {
    let url: URL?, symbol: String, size: CGFloat
    var body: some View {
        Group {
            #if os(macOS)
            if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable() } else { fallback }
            #else
            fallback
            #endif
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
    private var fallback: some View { Image(systemName: symbol).font(.system(size: size * 0.55)).foregroundStyle(.secondary) }
}

private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true) }
}

private struct Problem: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
}
