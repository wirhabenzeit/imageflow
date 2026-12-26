import AppKit
import ImageFlowAgentLink
import ImageFlowBookDocument

// Usage: ImageFlow [--work DIR] and what `DocumentLaunch` takes. `mac/run.mjs` passes it.

// Writing to a dead process (the type checker, an agent) must fail there, not kill the app: a broken pipe raises
// SIGPIPE by default, so ignore it and let the write throw instead.
signal(SIGPIPE, SIG_IGN)
LaunchClock.note("process")

// Before anything of AppKit or CEF: agents that were connected to the Electron app start this executable as its bridge.
HelperLaunch.becomeHelperIfAsked()

// Whoever takes this for the Node that the Electron app can be is told that it is not.
guard ProcessInfo.processInfo.environment["ELECTRON_RUN_AS_NODE"] == nil else {
    fputs("ImageFlow is not Node.\n", stderr)
    exit(2)
}
let launch: DocumentLaunch
do { launch = try DocumentLaunch(CommandLine.arguments) } catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(2)
}
let engine = MainActor.assumeIsolated { CEFEngine() }
var startFailure: String?
// CEF must hook NSApplication before it is first used.
do { try MainActor.assumeIsolated { try engine.start() } } catch { startFailure = error.localizedDescription }
LaunchClock.note("browser engine")
let application = NSApplication.shared
MainActor.assumeIsolated { QuietChecks.begin(application) }
if let startFailure {
    fputs("ImageFlow cannot start: \(startFailure)\n", stderr)
    // A check reads the line above; nobody is there to dismiss an alert.
    if ProcessInfo.processInfo.environment["IMAGEFLOW_TEST_CONTROL"] != "1" {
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
let delegate = MainActor.assumeIsolated { DocumentAppDelegate(engine: engine, options: LaunchOptions(CommandLine.arguments), launch: launch) }
application.delegate = delegate
application.run()
