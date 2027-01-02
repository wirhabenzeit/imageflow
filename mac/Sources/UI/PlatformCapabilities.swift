import SwiftUI

/// What the app can do on the system it runs on, and what things are called there. The views that the Mac and an iPad share ask here, not for the system.
public struct PlatformCapabilities: Equatable, Sendable {
    /// Within a sentence, and in a title.
    public var deviceName: String, capitalizedDeviceName: String
    /// The devices that one's books sync between.
    public var devicesName: String
    /// The program that shows files, on a button and in a sentence.
    public var fileBrowserName: String, fileBrowserInSentence: String

    /// Lightroom Classic is on the same device, and its plugin reaches the app.
    public var supportsLightroom: Bool
    /// Other programs on the device may use the open books (MCP).
    public var supportsAgents: Bool
    /// The app updates itself. One of the App Store does not.
    public var supportsSparkleUpdates: Bool
    /// Books and templates can be written to files elsewhere.
    public var supportsExport: Bool
    /// Templates of one's own can be compiled, which takes a program of its own, and so imported.
    public var supportsTemplateAuthoring: Bool
    /// There is an engine of the app's own beside the system's to show books with.
    public var choosesEngine: Bool
    /// Long work goes on while another app is in front, and the user can be told when it ends.
    public var notifiesOfLongWork: Bool

    public static let macOS = PlatformCapabilities(
        deviceName: "this Mac", capitalizedDeviceName: "This Mac", devicesName: "Macs", fileBrowserName: "Finder", fileBrowserInSentence: "the Finder",
        supportsLightroom: true, supportsAgents: true, supportsSparkleUpdates: true, supportsExport: true, supportsTemplateAuthoring: true, choosesEngine: true, notifiesOfLongWork: true)
    public static let iPadOS = PlatformCapabilities(
        deviceName: "this iPad", capitalizedDeviceName: "This iPad", devicesName: "devices", fileBrowserName: "Files", fileBrowserInSentence: "Files",
        supportsLightroom: false, supportsAgents: false, supportsSparkleUpdates: false, supportsExport: false, supportsTemplateAuthoring: false, choosesEngine: false, notifiesOfLongWork: false)
    #if os(macOS)
    public static let current = macOS
    #else
    public static let current = iPadOS
    #endif

    /// The panes that Settings has here.
    public var settingsPanes: [SettingsPane] { SettingsPane.allCases.filter { $0 != .agents || supportsAgents } }
    var showInFileBrowser: String { "Show in " + fileBrowserName }
}

private struct PlatformCapabilitiesKey: EnvironmentKey { static let defaultValue = PlatformCapabilities.current }
extension EnvironmentValues {
    public var platformCapabilities: PlatformCapabilities {
        get { self[PlatformCapabilitiesKey.self] }
        set { self[PlatformCapabilitiesKey.self] = newValue }
    }
}
