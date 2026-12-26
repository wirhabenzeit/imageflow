import Foundation
import ImageFlowSyncSetup

/// How the app looks. Pages and PDFs keep the template's colours.
public enum AppAppearance: String, CaseIterable, Sendable {
    case light, dark, system
    public var title: String { rawValue.capitalized }
}

extension NativeSettings {
    private func values(of file: URL) -> [String: Any]? { (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    private func write(_ values: [String: Any]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: file, options: .atomic)
    }

    public var appearance: AppAppearance { (values(of: file)?["appearance"] as? String).flatMap(AppAppearance.init) ?? .system }
    public func set(appearance: AppAppearance) throws {
        var all = values(of: file) ?? [:]
        all["appearance"] = appearance == .system ? nil : appearance.rawValue
        try write(all)
    }

    /// The settings of the Electron app beside these (`settings.json`), as long as this app has none of its own: so this happens once. A value that cannot be read
    /// keeps its default, as src/settings.ts has it. Returns what was taken over, by its keys.
    @discardableResult
    public func takeOverElectronSettings() throws -> [String] {
        guard !FileManager.default.fileExists(atPath: file.path), let old = values(of: file.deletingLastPathComponent().appendingPathComponent("settings.json")) else { return [] }
        var mine: [String: Any] = [:]
        if let appearance = (old["appearance"] as? String).flatMap(AppAppearance.init), appearance != .system { mine["appearance"] = appearance.rawValue }
        if old["agentAccess"] as? Bool == true { mine["agentAccess"] = true }
        for key in ["keepOriginals", "syncAutomatically"] where old[key] as? Bool == false { mine[key] = false }
        if let sync = old["sync"] as? [String: Any] {
            switch sync["kind"] as? String {
            case "icloud": mine["sync"] = ["kind": "icloud"]
            case "folder": if let path = sync["path"] as? String, path.hasPrefix("/") { mine["sync"] = ["kind": "folder", "path": path] }
            default: break
            }
        }
        // Also when there was nothing to take: what is changed in the other app later is no longer looked at.
        try write(mine)
        return mine.keys.sorted()
    }
}
