import AppKit
import ImageFlowAgentLink
import ImageFlowBookDocument

/// What the app needs to start. `mac/run.mjs` passes them; a packaged app will find them in its bundle.
///   ImageFlow --work DIR --node PATH --service PATH
struct LaunchOptions {
    /// A temporary folder for previews and the document service's edits.
    let work: URL
    let node: URL
    /// mac/service/worker.mjs
    let service: URL
    /// The book the service copies and shows; nil: what the environment says (`IMAGEFLOW_BOOK`), or the starter.
    var copyOf: URL?

    init(work: URL, node: URL, service: URL) { (self.work, self.node, self.service) = (work, node, service) }

    init?(_ arguments: [String]) {
        var values: [String: String] = [:]
        var index = 1
        while index + 1 < arguments.count {
            if arguments[index].hasPrefix("--") { values[String(arguments[index].dropFirst(2))] = arguments[index + 1]; index += 2 }
            else { index += 1 }
        }
        guard let work = values["work"], let node = values["node"], let service = values["service"] else { return nil }
        self.work = URL(fileURLWithPath: work, isDirectory: true)
        self.node = URL(fileURLWithPath: node)
        self.service = URL(fileURLWithPath: service)
    }
}

/// The app menu and Edit. A book's window adds its own.
@MainActor
func makeMainMenu() -> NSMenu {
    let menu = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Quit ImageFlow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
    edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)),
                 keyEquivalent: "v").keyEquivalentModifierMask = [.command, .option, .shift]
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    menu.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
    return menu
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine: EditorEngine
    let options: LaunchOptions
    private var book: BookWindowController?
    private var testControl: TestControl?

    init(engine: EditorEngine, options: LaunchOptions) {
        self.engine = engine
        self.options = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = makeMainMenu()
        NSApp.mainMenu = menu
        let book = BookWindowController(engine: engine, options: options)
        self.book = book
        book.show(menu: menu)
        testControl = TestControl(book)
    }

    /// The app declares a document type (build.sh), for `--swift-document`. Without that flag it has no documents, and AppKit is not to make one.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    /// Nor is it to open one for printing. Before the app had a document type nothing happened.
    func application(_ application: NSApplication, printFiles files: [String], withSettings settings: [NSPrintInfo.AttributeKey: Any],
                     showPrintPanels: Bool) -> NSApplication.PrintReply { .printingCancelled }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        book?.shouldTerminate() ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        book?.close()
        engine.stop()
    }
}

// Writing to a dead document service must fail the pending command, not kill the app: a broken pipe raises
// SIGPIPE by default, so ignore it and let the write throw instead.
signal(SIGPIPE, SIG_IGN)

// Before anything of AppKit or CEF: agents that were connected to the Electron app start this executable as its bridge.
HelperLaunch.becomeHelperIfAsked()

let documentLaunch: DocumentLaunch?
do { documentLaunch = try DocumentLaunch(CommandLine.arguments) } catch {
    fputs(error.localizedDescription + "\n", stderr)
    exit(2)
}
// The flag has no value; the options are read in pairs.
guard let options = LaunchOptions(CommandLine.arguments.filter { $0 != DocumentLaunch.flag }) else {
    fputs("Usage: ImageFlow --work DIR --node PATH --service PATH [--swift-document [--user-data DIR] [--state DIR] [--copies DIR] [--book PATH]…] (see mac/run.mjs)\n", stderr)
    exit(2)
}
let engine = MainActor.assumeIsolated { makeEditorEngine() }
let documentEngine = engine as? any EditorEngine & HiddenPageProviding
var startFailure: String?
if documentLaunch != nil, documentEngine == nil {
    startFailure = "\(DocumentLaunch.flag) needs the build with the CEF editor (mac/build.sh without --webkit). The WebKit editor has no hidden pages to read a book’s template in."
} else {
    // CEF must hook NSApplication before it is first used.
    do { try MainActor.assumeIsolated { try engine.start() } } catch { startFailure = error.localizedDescription }
}
let application = NSApplication.shared
application.setActivationPolicy(.regular)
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
let delegate: NSApplicationDelegate = MainActor.assumeIsolated {
    if let documentLaunch, let documentEngine { return DocumentAppDelegate(engine: documentEngine, options: options, launch: documentLaunch) }
    return AppDelegate(engine: engine, options: options)
}
application.delegate = delegate
application.run()
