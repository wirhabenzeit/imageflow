import Foundation

/// Whether a check drives the app, and what checks may change of it. All that is only for them asks here: a release build takes none of it, whatever the environment says.
/// DocumentTestControl.swift, which obeys the commands of the external black-box checks, is not even compiled into one.
public enum CheckMode {
    /// Set by the first line of main.swift, before anything asks. The app decides it (`IMAGEFLOW_RELEASE`, of Xcode's Release configuration, which `mac/build.sh --release`
    /// builds), not this package: it reaches no module here, and Xcode builds packages for its Profile configuration as it does for Release.
    public nonisolated(unsafe) static var isRelease = false

    /// Whether the process was started as a check, also a release build, which then refuses the user's folders (main.swift) and is no check otherwise.
    public static let isAsked = ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] == "1"
    public static var isOn: Bool { !isRelease && isAsked }
    /// Where checks and development set the variables beginning with IMAGEFLOW_. Empty in a release build.
    public static var environment: [String: String] { isRelease ? [:] : ProcessInfo.processInfo.environment }
}
