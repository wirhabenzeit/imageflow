import AppKit
import ImageFlowAgentLink
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowOpenBook
import ImageFlowSyncCloudKit
import ImageFlowSyncSetup
import ImageFlowUI

/// Where the app keeps what is only of this run. `mac/run.mjs` and the checks pass it: `--work DIR`.
struct LaunchOptions {
    /// A temporary folder for previews. One that the app made itself goes when it quits.
    let work: URL
    let isOwnWork: Bool

    init(_ arguments: [String]) {
        let given = CheckMode.isRelease ? nil : arguments.firstIndex(of: "--work").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        isOwnWork = given == nil
        work = given.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-native-" + UUID().uuidString, isDirectory: true)
        if isOwnWork { try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
    }
}

/// Ends this process if ImageFlow runs already: the Electron app, which has the same bundle ID, or this one.
@MainActor
private func yieldToOtherInstance() {
    guard let id = Bundle.main.bundleIdentifier else { return }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
    switch OtherInstance(bundle: Bundle.main.bundleURL, process: getpid(), running: running.map { (process: $0.processIdentifier, bundle: $0.bundleURL) }) {
    case .none: return
    case .same(let process):
        fputs("ImageFlow is already open.\n", stderr)
        running.first { $0.processIdentifier == process }?.activate()
        exit(0)
    case .other(let path):
        fputs("Another ImageFlow is open: \(path ?? "its place is not known")\n", stderr)
        let application = NSApplication.shared, alert = NSAlert()
        application.setActivationPolicy(.regular)
        alert.messageText = "Another copy of ImageFlow is open."
        alert.informativeText = "Two copies cannot work with your books at the same time. Quit the other one, then open this one again."
            + (path.map { "\n\nThe other copy is at \($0)." } ?? "")
        alert.addButton(withTitle: "Quit")
        application.activate()
        alert.runModal()
        exit(1)
    }
}

#if IMAGEFLOW_RELEASE
CheckMode.isRelease = true
#else
UpdateFixture.begin()
#endif

// Writing to a helper that has ended must fail, not kill the app: a broken pipe raises SIGPIPE by default, so ignore
// it and let the write throw instead.
signal(SIGPIPE, SIG_IGN)
LaunchClock.note("process")

// Before anything of AppKit or CEF: agents that were connected to the Electron app start this executable as its bridge.
HelperLaunch.becomeHelperIfAsked()

// Whoever takes this for the Node that the Electron app can be is told that it is not.
guard ProcessInfo.processInfo.environment["ELECTRON_RUN_AS_NODE"] == nil else {
    fputs(CheckMode.isRelease ? "Usage: ImageFlow [--user-data DIR] [--book PATH]…\n"
        : "Usage: ImageFlow [--work DIR] [--user-data DIR] [--settings DIR] [--state DIR] [--copies DIR] [--book PATH]… (see mac/run.mjs)\n", stderr)
    exit(2)
}
let launchArguments = TestFolder.arguments(CommandLine.arguments)
let documentLaunch: DocumentLaunch
do {
    documentLaunch = try DocumentLaunch(launchArguments, isRelease: CheckMode.isRelease)
    // A check that forgot to name folders of its own, or that started a release build, which is no check.
    if CheckMode.isAsked { try documentLaunch.refuseFoldersOfUser() }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(2)
}
// Before anything of the user is read or written.
do { try documentLaunch.refuseFoldersOfUser(inICloud: CloudKitEntitlements.ofThisProcess()?.environment) } catch {
    fputs(error.localizedDescription + "\n", stderr)
    // Whoever opened it in the Finder reads no output.
    MainActor.assumeIsolated {
        let application = NSApplication.shared, alert = NSAlert()
        application.setActivationPolicy(.regular)
        (alert.messageText, alert.informativeText) = ("This copy of ImageFlow is only for testing iCloud.", error.localizedDescription)
        alert.addButton(withTitle: "Quit")
        application.activate()
        alert.runModal()
    }
    exit(2)
}
// Before Chromium starts, whose folder the other app may have open.
if CheckMode.isRelease { MainActor.assumeIsolated { yieldToOtherInstance() } }
let options = LaunchOptions(launchArguments)
// Which one is chosen in Settings, and is read once.
let engine = MainActor.assumeIsolated { makeEditorEngine(webKit: NativeSettings(userData: documentLaunch.settings).showsBooksWithWebKit) }
var startFailure: String?
// CEF must hook NSApplication before it is first used.
do { try MainActor.assumeIsolated { try engine.start() } } catch { startFailure = error.localizedDescription }
LaunchClock.note("browser engine")
let application = NSApplication.shared
MainActor.assumeIsolated { QuietChecks.begin(application) }
if let startFailure {
    fputs("ImageFlow cannot start: \(startFailure)\n", stderr)
    // A check reads the line above; nobody is there to dismiss an alert.
    if !CheckMode.isOn {
        MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = "ImageFlow cannot start."
            alert.informativeText = startFailure
            application.activate()
            alert.runModal()
        }
    }
    exit(1)
}
let delegate = MainActor.assumeIsolated { DocumentAppDelegate(engine: engine, options: options, launch: documentLaunch) }
application.delegate = delegate
application.run()
