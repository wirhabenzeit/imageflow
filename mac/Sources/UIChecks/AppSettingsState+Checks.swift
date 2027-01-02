// What tests and window checks read of the panes and sheets, and how they press their controls. It is no module of the app: the tests of the package have it as ImageFlowUIChecks, and the app
// compiles these files into itself, but not into a release (mac/Config/Release.xcconfig).
#if !IMAGEFLOW_RELEASE
import ImageFlowLibrary
import ImageFlowSettings
import ImageFlowSyncSetup
import ImageFlowUI

public extension AppSettingsState {
    /// What the pane says.
    func texts(of pane: SettingsPane) -> [String] {
        let list: [String?]
        switch pane {
        case .general: list = ["Appearance", choices.appearance.title, "Version", version, "Update channel", updates.channel.title, updates.text, choices.notifiesOfLongWork && areNoticesAllowed == false ? Self.noticesRefused : nil]
        case .sources:
            let photos = photosAccess.map(SourceStatus.init(photos:))
            list = ["Lightroom Classic", lightroom?.status.text ?? "Checking…", lightroom?.pluginLabel, lightroomError, lightroomNotice, "Apple Photos", photos?.text ?? "Checking…"]
        case .sync:
            list = ["Sync", "Keeps books and your imported templates the same on your Macs. Choosing a storage merges the templates there with those of this Mac. A book syncs once you choose File → Sync → Start Syncing for it.", "Sync through:", syncing.folder?.lastPathComponent, syncing.standing.text, syncing.standing.account, syncing.templatesStatus.map { "Templates: " + $0 }]
        case .agents:
            list = ["Agent access", "Lets agents such as Claude Code and Codex on this Mac use the books that are open.", agents.status] + agentApps.flatMap { [$0.name, $0.stateText] } + [agentNotice, agentError]
        }
        return list.compactMap { $0 }.filter { !$0.isEmpty }
    }
    var texts: [String] { SettingsPane.allCases.flatMap(texts(of:)) }

    /// The buttons that go somewhere else or change another app.
    func buttonTitles(of pane: SettingsPane) -> [String] {
        switch pane {
        case .general: updates.commands.map(\.rawValue)
        case .sources: [lightroom?.status.action?.title, lightroom?.canReinstall == true ? "Reinstall" : nil, photosAccess.map(SourceStatus.init(photos:))?.action?.title].compactMap { $0 }
        case .sync: [syncing.standing.wayOut?.title].compactMap { $0 } + enabledButtonTitles
        case .agents: agentApps.compactMap { app in app.buttonTitle.map { $0 + ": " + app.name } } + [hasCopiedConfiguration ? "Copied" : "Copy MCP Configuration"]
        }
    }
    /// Presses one of `buttonTitles(of:)`, or chooses an appearance.
    @discardableResult
    func press(_ title: String, in pane: SettingsPane) -> Bool {
        if pane == .general, title == Self.webKitTitle { onSetShowsBooksWithWebKit?(!choices.showsBooksWithWebKit); return true }
        if pane == .general, title == Self.noticesTitle { onSetNotifies?(!choices.notifiesOfLongWork); return true }
        if pane == .general, title == Self.allowNoticesTitle { onAllowNotices?(); return true }
        if pane == .general, let next = AppAppearance.allCases.first(where: { $0.title == title }) { onSetAppearance?(next); return true }
        guard buttonTitles(of: pane).contains(title) else { return false }
        switch pane {
        case .general: return updates.press(title)
        case .sources:
            let action = title == "Reinstall" ? .installPlugin : [lightroom?.status.action, photosAccess.map(SourceStatus.init(photos:))?.action].compactMap { $0 }.first { $0.title == title }
            guard let action else { return false }
            onSource?(action)
        case .sync:
            guard let way = syncing.standing.wayOut, way.title == title else { return choose(buttonTitle: title) }
            onSyncWayOut?(way)
        case .agents:
            if let app = agentApps.first(where: { title == ($0.buttonTitle ?? "") + ": " + $0.name }) { onAddAgent?(app.id) } else { onCopyConfiguration?() }
        }
        return true
    }

    var chosenButtonTitles: [String] {
        var titles: [String] = [syncing.choice.title]
        if choices.syncAutomatically { titles.append("Sync automatically") }
        if choices.keepOriginals { titles.append("Keep originals on this Mac") }
        return titles
    }

    var enabledButtonTitles: [String] {
        var titles: [String] = ["Off"]
        if syncing.canChooseICloud || syncing.choice == .iCloud { titles.append("iCloud") }
        if offersFolder { titles.append("Folder") }
        if syncing.canSyncTemplatesHere { titles.append(LibrarySyncNotice.Answer.syncHere.rawValue) }
        if syncing.choice == .folder { titles.append("Change…") }
        if syncing.isConfigured {
            titles += ["Sync automatically", "Keep originals on this Mac", "Manage Synced Books…"]
        }
        return titles
    }

    @discardableResult
    func choose(buttonTitle title: String) -> Bool {
        switch title {
        case "Off": onChooseSync?(.off); return true
        case "iCloud" where syncing.canChooseICloud || syncing.choice == .iCloud: onChooseSync?(.iCloud); return true
        case "Folder" where offersFolder: onChooseSync?(.folder); return true
        case "Change…" where syncing.choice == .folder: onChangeFolder?(); return true
        case LibrarySyncNotice.Answer.syncHere.rawValue where syncing.canSyncTemplatesHere: onSyncTemplatesHere?(); return true
        case "Sync automatically" where syncing.isConfigured: onSetAutomatically?(!choices.syncAutomatically); return true
        case "Keep originals on this Mac" where syncing.isConfigured: onSetKeepOriginals?(!choices.keepOriginals); return true
        case "Manage Synced Books…" where syncing.isConfigured: onManageSyncedBooks?(); return true
        default: return false
        }
    }
}
#endif
