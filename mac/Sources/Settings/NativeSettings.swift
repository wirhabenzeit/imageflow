import Foundation

/// What the user has chosen in this app, and the only way to it. Where each choice is kept is decided in docs/decisions/0021:
///
/// - **The preferences** (`Preference`: how the app looks, updates, and how it syncs) are single values, in the user's defaults, where macOS keeps those of every app.
/// - **Agent access and the storage that books sync through** are in `preferences.json` in ImageFlow's folder. The one lets other programs in, so that it was turned off must be on the disk or
///   be reported, which the defaults do not do; the other changes together with the storages before it, and names a folder.
///
/// An app that was given a folder of its own (`--user-data`, `--settings`), a check and a test have no `defaults`: then `preferences.json` in that folder has all of it, and nothing of it
/// is the user's.
///
/// Builds up to 1.2.0 had everything in `preferences.json`. What of it belongs in the defaults is copied there once (`migrate`), and stays in the file as it was then, for such a build.
/// Builds before 1.2.0-beta.1 called that file `native-settings.json`: one of those is taken over under the new name.
public struct NativeSettings: Sendable {
    public var file: URL { stored.file }
    private let stored: SettingsFile, defaults: PreferenceDefaults?
    private let onProblem: @Sendable (String) -> Void

    /// `onProblem`: is told, for the log, when the file was put aside or not written, or the preferences could not be copied from it.
    public init(userData: URL, defaults: UserDefaults? = nil, onProblem: @escaping @Sendable (String) -> Void = { fputs($0 + "\n", stderr) }) {
        let file = userData.appendingPathComponent("preferences.json")
        Self.adopt(userData.appendingPathComponent("native-settings.json"), as: file)
        (stored, self.defaults, self.onProblem) = (SettingsFile.at(file), defaults.map(PreferenceDefaults.init), onProblem)
        migrate()
    }

    /// Gives a file of an earlier name its present one, unless there is one of that name already.
    private static func adopt(_ old: URL, as file: URL) {
        let files = FileManager.default
        if (try? files.attributesOfItem(atPath: file.path)) == nil, (try? files.attributesOfItem(atPath: old.path)) != nil { try? files.moveItem(at: old, to: file) }
    }

    public struct Unreadable: LocalizedError { public let errorDescription: String? = "ImageFlow cannot read its settings, so it did not change them." }
    /// The defaults did not take the value: the choice is what it was.
    public struct NotSaved: LocalizedError, Equatable {
        /// An administrator set it for this Mac (a configuration profile).
        public let isManaged: Bool
        public var errorDescription: String? { isManaged ? "This setting is managed on this Mac, so ImageFlow did not change it." : "ImageFlow could not save this setting, so it did not change it." }
    }

    // MARK: Preferences

    /// The choices that are single values, by their names in the defaults, which are those they had in `preferences.json`. One that was not made has no value.
    enum Preference: String, CaseIterable { case appearance, showsBooksWithWebKit, automaticUpdates, updateChannel, syncAutomatically, keepOriginals, notifiesOfLongWork }

    /// How the app looks.
    public var appearance: AppAppearance { (value(.appearance) as? String).flatMap(AppAppearance.init) ?? .system }
    public func set(appearance: AppAppearance) throws { try set(appearance == .system ? nil : appearance.rawValue, .appearance) }

    /// Whether the Mac app shows books with the WebKit of macOS in place of its own Chromium, as an iPad does. An experiment, from the next launch on; checks and PDFs stay with Chromium.
    public var showsBooksWithWebKit: Bool { value(.showsBooksWithWebKit) as? Bool ?? false }
    public func set(showsBooksWithWebKit: Bool) throws { try set(showsBooksWithWebKit ? true : nil, .showsBooksWithWebKit) }

    /// Whether macOS notifies the user when something that took long ends while they are in another app. Off until the user wants it.
    public var notifiesOfLongWork: Bool { value(.notifiesOfLongWork) as? Bool ?? false }
    public func set(notifiesOfLongWork: Bool) throws { try set(notifiesOfLongWork ? true : nil, .notifiesOfLongWork) }

    /// Whether the app looks for updates by itself. On until the user turns it off.
    public var automaticUpdates: Bool { value(.automaticUpdates) as? Bool ?? true }
    public func set(automaticUpdates: Bool) throws { try set(automaticUpdates ? nil : false, .automaticUpdates) }
    /// nil until it is chosen: then it is that of the running version.
    public var updateChannel: UpdateChannel? { (value(.updateChannel) as? String).flatMap(UpdateChannel.init(rawValue:)) }
    public func set(updateChannel: UpdateChannel) throws { try set(updateChannel.rawValue, .updateChannel) }

    /// Whether books sync by themselves, and whether their originals are downloaded without being asked for. On until the user turns it off.
    public var syncAutomatically: Bool { value(.syncAutomatically) as? Bool ?? true }
    public func set(syncAutomatically: Bool) throws { try set(syncAutomatically ? nil : false, .syncAutomatically) }
    public var keepOriginals: Bool { value(.keepOriginals) as? Bool ?? true }
    public func set(keepOriginals: Bool) throws { try set(keepOriginals ? nil : false, .keepOriginals) }

    /// What the file has counts until all of it was copied, so a copy that was cut off or failed changes nothing of what the user sees.
    private func value(_ key: Preference) -> Any? {
        guard let defaults else { return read()[key.rawValue] }
        return defaults.isMigrated ? defaults.value(key) : read()[key.rawValue] ?? defaults.value(key)
    }
    /// Throws when the value was not kept: then the one before is still there, and is what counts.
    private func set(_ value: Any?, _ key: Preference) throws {
        guard let defaults else { return try update { $0[key.rawValue] = value } }
        try defaults.changing {
            if try copy(to: defaults) == .nothing {
                // The first choice here: the file is there from now on, and says that this app has settings of its own (`ElectronSettings.takeOver`). A damaged one is put aside by this.
                try update { _ in }
                try defaults.noteMigrated()
            }
            try defaults.set(value, key)
        }
    }

    // MARK: What was in the file

    private enum Copied { case all, nothing }
    /// Copies the preferences that `preferences.json` has into the defaults, unless that was done. Every launch may repeat it: the file keeps them, and the mark that it was done is set last.
    /// After a failure, which is told to the log, the file still counts, and the next launch or the next choice tries again.
    public func migrate() {
        guard let defaults, !defaults.isMigrated else { return }
        do { _ = try defaults.changing { try copy(to: defaults) } } catch { onProblem("The preferences were not copied from preferences.json: " + error.localizedDescription) }
    }
    private func copy(to defaults: PreferenceDefaults) throws -> Copied {
        if defaults.isMigrated { return .all }
        guard case .values(let values) = try stored.content() else { return .nothing }
        // Also those without a value: an earlier copy may have been cut off, and the user have changed them since in a build that only knows the file.
        for key in Preference.allCases where !defaults.isManaged(key) { try defaults.set(key.taken(from: values), key) }
        try defaults.noteMigrated()
        return .all
    }

    // MARK: The file

    /// What `preferences.json` says; nothing if it says nothing that can be read.
    public func read() -> [String: Any] { stored.read() }
    /// The only way in which the file is written. `change` gets what the file says now, and no other change comes between; it must not itself call `update`.
    public func update(_ change: (inout [String: Any]) -> Void) throws { try stored.update(onProblem, change) }

    /// Whether programs for agents may use the books.
    public var agentAccess: Bool { read()["agentAccess"] as? Bool == true }
    public func set(agentAccess: Bool) throws { try update { $0["agentAccess"] = agentAccess } }

    /// Where books sync to; nil while sync is off, as it is until the user turns it on.
    public var sync: SyncSetting? { SyncSetting(json: read()["sync"]) }
    public func set(sync: SyncSetting?) throws {
        try update { values in
            if let before = SyncSetting(json: values["sync"]), before != sync {
                values["formerSync"] = ([before] + Self.formerSync(values).filter { $0 != before }).prefix(Self.mostFormer).map(\.json)
            }
            values["sync"] = sync?.json
        }
    }
    /// Those before, the last one first: books may have originals there that this Mac does not have.
    public var formerSync: [SyncSetting] { Self.formerSync(read()) }
    private static func formerSync(_ values: [String: Any]) -> [SyncSetting] { (values["formerSync"] as? [Any] ?? []).compactMap(SyncSetting.init(json:)) }
    static let mostFormer = 5
}

extension NativeSettings.Preference {
    /// What the file has of it, if that is of its kind.
    fileprivate func taken(from values: [String: Any]) -> Any? {
        switch self {
        case .appearance, .updateChannel: values[rawValue] as? String
        case .showsBooksWithWebKit, .automaticUpdates, .syncAutomatically, .keepOriginals, .notifiesOfLongWork: values[rawValue] as? Bool
        }
    }
}
