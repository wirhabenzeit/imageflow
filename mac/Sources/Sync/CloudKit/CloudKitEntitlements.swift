import Foundation
import Security

/// The entitlements that CloudKit needs. It traps the process (`EXC_BREAKPOINT`, no error) when a `CKContainer` is made without them, so they are read first, and
/// a build without them (ad hoc, tests, `swift run`) reports iCloud as unavailable.
///
/// Only macOS lets a process read its own. On an iPad the app says in its Info.plist what it is signed with: `ImageFlowCloudKitContainer`, and `ImageFlowCloudKitEnvironment`
/// where that is not Production. Only a build that is signed with the entitlements may have these keys: nothing can check them.
public struct CloudKitEntitlements: Equatable, Sendable {
    public let container: String
    /// `Production` or `Development`.
    public let environment: String

    public init(container: String, environment: String = "Production") { (self.container, self.environment) = (container, environment) }
    /// Those of this process, or nil when it must not touch CloudKit.
    public static func ofThisProcess() -> CloudKitEntitlements? {
        #if os(macOS)
        CloudKitEntitlements(value)
        #else
        CloudKitEntitlements(info: Bundle.main.infoDictionary ?? [:])
        #endif
    }

    /// Whether this process may make a `CKContainer` with these. A Mac app is asked for its entitlements, whoever made these.
    var mayBeUsed: Bool {
        #if os(macOS)
        Self.containers(Self.value)?.contains(container) == true
        #else
        !container.isEmpty
        #endif
    }

    /// From the values of the entitlements by name.
    init?(_ value: (String) -> Any?) {
        guard let container = Self.containers(value)?.first, !container.isEmpty else { return nil }
        self.container = container
        environment = value("com.apple.developer.icloud-container-environment") as? String ?? "Production"
    }

    /// The containers that the entitlements name, or nil without CloudKit.
    private static func containers(_ value: (String) -> Any?) -> [String]? {
        guard let services = value("com.apple.developer.icloud-services") as? [String], services.contains("CloudKit") else { return nil }
        return value("com.apple.developer.icloud-container-identifiers") as? [String]
    }

    /// From an Info.plist. A build setting that was not filled in (`$(…)`, or nothing) names no container.
    init?(info: [String: Any]) {
        guard let container = info["ImageFlowCloudKitContainer"] as? String, container.hasPrefix("iCloud."), !container.contains("$(") else { return nil }
        switch info["ImageFlowCloudKitEnvironment"] as? String ?? "" {
        case "", "Production": self.init(container: container)
        case "Development": self.init(container: container, environment: "Development")
        default: return nil
        }
    }

    #if os(macOS)
    private static func value(_ name: String) -> Any? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, name as CFString, nil)
    }
    #endif
}
