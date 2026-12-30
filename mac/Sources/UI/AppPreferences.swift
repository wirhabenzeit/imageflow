import Foundation
import ImageFlowSyncSetup

/// How the app looks. Pages and PDFs keep the template's colours.
public enum AppAppearance: String, CaseIterable, Sendable {
    case light, dark, system
    public var title: String { rawValue.capitalized }
}

extension NativeSettings {
    public var appearance: AppAppearance { (read()["appearance"] as? String).flatMap(AppAppearance.init) ?? .system }
    public func set(appearance: AppAppearance) throws { try update { $0["appearance"] = appearance == .system ? nil : appearance.rawValue } }

    /// Whether the Mac app shows books with the WebKit of macOS in place of its own Chromium, as an iPad does. An experiment, from the next launch on; checks and PDFs stay with Chromium.
    public var showsBooksWithWebKit: Bool { read()["showsBooksWithWebKit"] as? Bool ?? false }
    public func set(showsBooksWithWebKit: Bool) throws { try update { $0["showsBooksWithWebKit"] = showsBooksWithWebKit ? true : nil } }

    /// Whether the app looks for updates by itself. On until the user turns it off.
    public var automaticUpdates: Bool { read()["automaticUpdates"] as? Bool ?? true }
    public func set(automaticUpdates: Bool) throws { try update { $0["automaticUpdates"] = automaticUpdates ? nil : false } }
    /// nil until it is chosen: then it is that of the running version.
    public var updateChannel: UpdateChannel? { (read()["updateChannel"] as? String).flatMap(UpdateChannel.init(rawValue:)) }
    public func set(updateChannel: UpdateChannel) throws { try update { $0["updateChannel"] = updateChannel.rawValue } }

    /// The settings of the Electron app beside these (`settings.json`), as long as this app has none of its own: so this happens once. A value that cannot be read
    /// keeps its default, as src/settings.ts has it. Returns what was taken over, by its keys.
    @discardableResult
    public func takeOverElectronSettings() throws -> [String] {
        guard !FileManager.default.fileExists(atPath: file.path), let data = try? Data(contentsOf: file.deletingLastPathComponent().appendingPathComponent("settings.json")),
              let old = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var mine: [String: Any] = [:]
        if let appearance = (old["appearance"] as? String).flatMap(AppAppearance.init), appearance != .system { mine["appearance"] = appearance.rawValue }
        if old["agentAccess"] as? Bool == true { mine["agentAccess"] = true }
        for key in ["keepOriginals", "syncAutomatically", "automaticUpdates"] where old[key] as? Bool == false { mine[key] = false }
        // Betas before 1.0.0 wrote their own channel without being asked. Beta counts as chosen only if a version did that knew better (`updateChannelGraduated` in desktop/settings.ts).
        if let channel = (old["updateChannel"] as? String).flatMap(UpdateChannel.init(rawValue:)), channel == .stable || old["updateChannelGraduated"] as? Bool == true { mine["updateChannel"] = channel.rawValue }
        if let sync = Self.electronSync(old) { mine["sync"] = sync }
        // Also when there was nothing to take: what is changed in the other app later is no longer looked at.
        try update { $0 = mine }
        return mine.keys.sorted()
    }

    /// The storage, if books sync with it there. None while the question of a version before #307, which books sync, was never answered: that app syncs none until then
    /// (`settleSyncSetup` in desktop/sync-start.ts), and here those that have a record of syncing would start. None either if that app cannot read it (`applyPatch` in desktop/settings.ts).
    private static func electronSync(_ old: [String: Any]) -> [String: String]? {
        guard let sync = old["sync"] as? [String: Any], old["syncBooksUnchosen"] as? Bool != true else { return nil }
        switch sync["kind"] as? String {
        case "icloud": return sync.count == 1 ? ["kind": "icloud"] : nil
        case "folder":
            guard sync.count == 2, let path = sync["path"] as? String, path.hasPrefix("/"), path.utf16.count <= 4096 else { return nil }
            return ["kind": "folder", "path": path]
        default: return nil
        }
    }
}
