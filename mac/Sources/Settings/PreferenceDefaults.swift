import Foundation
import Synchronization

/// The user's defaults as `NativeSettings` uses them: a value counts as kept only if the defaults then have it.
///
/// **What they do not tell:** the daemon that writes them says nothing of a disk that it cannot write to (`synchronize` returns true). Such a value counts until the app quits. What can be
/// told, and is, is a value that an administrator has set, and one that the defaults do not take.
final class PreferenceDefaults: Sendable {
    /// Foundation documents `UserDefaults` as safe to use from any thread, and does not declare it `Sendable`.
    private nonisolated(unsafe) let store: UserDefaults
    init(_ store: UserDefaults) { self.store = store }

    /// Held by one change of this process at a time, whichever `NativeSettings` makes it, until it is checked.
    private static let changes = Mutex(())
    func changing<T>(_ work: () throws -> sending T) rethrows -> T { try Self.changes.withLock { _ in try work() } }

    /// That the preferences are here and no longer those of `preferences.json`: the number of this way of keeping them.
    private static let mark = "preferencesVersion", version = 1
    var isMigrated: Bool { store.integer(forKey: Self.mark) >= Self.version }
    func noteMigrated() throws { try set(Self.version, Self.mark) }

    func value(_ key: NativeSettings.Preference) -> Any? { store.object(forKey: key.rawValue) }
    func isManaged(_ key: NativeSettings.Preference) -> Bool { store.objectIsForced(forKey: key.rawValue) }
    func set(_ value: Any?, _ key: NativeSettings.Preference) throws { try set(value, key.rawValue) }

    private func set(_ value: Any?, _ key: String) throws {
        guard !store.objectIsForced(forKey: key) else { throw NativeSettings.NotSaved(isManaged: true) }
        let before = store.object(forKey: key)
        put(value, key)
        guard !Self.isSame(store.object(forKey: key), value) else { return }
        put(before, key)
        throw NativeSettings.NotSaved(isManaged: false)
    }
    private func put(_ value: Any?, _ key: String) { if let value { store.set(value, forKey: key) } else { store.removeObject(forKey: key) } }
    private static func isSame(_ one: Any?, _ other: Any?) -> Bool {
        switch (one, other) {
        case (nil, nil): true
        case (let one?, let other?): (one as AnyObject).isEqual(other)
        default: false
        }
    }
}
