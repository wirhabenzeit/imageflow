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
}
