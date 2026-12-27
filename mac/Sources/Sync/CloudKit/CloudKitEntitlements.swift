import Foundation
import Security

/// The entitlements that CloudKit needs. It traps the process (`EXC_BREAKPOINT`, no error) when a `CKContainer` is made without them, so they are read first, and
/// a build without them (ad hoc, tests, `swift run`) reports iCloud as unavailable.
public struct CloudKitEntitlements: Equatable, Sendable {
    public let container: String
    /// `Production` or `Development`.
    public let environment: String

    init(container: String, environment: String) { (self.container, self.environment) = (container, environment) }
    /// Those of this process, or nil when it must not touch CloudKit.
    public static func ofThisProcess() -> CloudKitEntitlements? { CloudKitEntitlements(value) }

    /// From the values of the entitlements by name.
    init?(_ value: (String) -> Any?) {
        guard let services = value("com.apple.developer.icloud-services") as? [String], services.contains("CloudKit"),
              let container = (value("com.apple.developer.icloud-container-identifiers") as? [String])?.first, !container.isEmpty else { return nil }
        self.container = container
        environment = value("com.apple.developer.icloud-container-environment") as? String ?? "Production"
    }

    private static func value(_ name: String) -> Any? {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, name as CFString, nil)
        #else
        // iOS has no public way to ask. An iPad app has to decide this when it is built.
        return nil
        #endif
    }
}
