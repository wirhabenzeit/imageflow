import AppKit
import ImageFlowAgentLink
import ImageFlowBookCore
import ImageFlowBookDocument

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

#if IMAGEFLOW_RELEASE
CheckMode.isRelease = true
#endif

// Writing to a helper that has ended must fail, not kill the app: a broken pipe raises SIGPIPE by default, so ignore
// it and let the write throw instead.
signal(SIGPIPE, SIG_IGN)
LaunchClock.note("process")

// Before anything of AppKit or CEF: agents that were connected to the Electron app start this executable as its bridge.
HelperLaunch.becomeHelperIfAsked()

// Whoever takes this for the Node that the Electron app can be is told that it is not.
guard ProcessInfo.processInfo.environment["ELECTRON_RUN_AS_NODE"] == nil else {
    fputs("Usage: ImageFlow [--work DIR] [--user-data DIR] [--settings DIR] [--state DIR] [--copies DIR] [--book PATH]… (see mac/run.mjs)\n", stderr)
    exit(2)
}
let documentLaunch: DocumentLaunch
do {
    documentLaunch = try DocumentLaunch(CommandLine.arguments, isRelease: CheckMode.isRelease)
    // A check that forgot to name folders of its own, or that started a release build, which is no check.
    if CheckMode.isAsked { try documentLaunch.refuseFoldersOfUser() }
} catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(2)
}
let options = LaunchOptions(CommandLine.arguments)
let engine = MainActor.assumeIsolated { makeEditorEngine() }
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
            application.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
    exit(1)
}
let delegate = MainActor.assumeIsolated { DocumentAppDelegate(engine: engine, options: options, launch: documentLaunch) }
application.delegate = delegate
application.run()
