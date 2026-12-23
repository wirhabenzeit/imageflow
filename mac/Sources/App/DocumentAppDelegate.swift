import AppKit
import ImageFlowBook
import ImageFlowBookDocument

/// The app with `--swift-document`: each book is an `NSDocument` with a `BookSession`. `AppDelegate` is the app without it.
@MainActor
final class DocumentAppDelegate: NSObject, NSApplicationDelegate {
    private let engine: EditorEngine
    private let options: LaunchOptions
    private let launch: DocumentLaunch
    private var controller: BookDocumentController!
    private var testControl: DocumentTestControl?

    init(engine: EditorEngine, options: LaunchOptions, launch: DocumentLaunch) { (self.engine, self.options, self.launch) = (engine, options, launch) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        controller = BookDocumentController()
        assert(NSDocumentController.shared === controller)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = DocumentMenu.withoutBook()
        controller.start(DocumentSetup(engine: engine, options: options, locations: launch.locations, rules: { _ in TrialRules() }))
        for url in launch.books {
            controller.openDocument(withContentsOf: url, display: true) { [controller] _, _, error in
                guard let error else { return }
                controller!.presentError(error)
            }
        }
        testControl = DocumentTestControl(controller)
    }

    /// Volumes that report no changes, such as network shares.
    func applicationDidBecomeActive(_ notification: Notification) {
        for document in controller.books { Task { await document.session.checkOutside() } }
    }

    /// The Finder's Print. There is no printing yet, and AppKit would open the book to print it by itself.
    func application(_ application: NSApplication, printFiles files: [String], withSettings settings: [NSPrintInfo.AttributeKey: Any],
                     showPrintPanels: Bool) -> NSApplication.PrintReply {
        Self.printRequests += 1
        return .printingCancelled
    }
    /// For checks.
    private(set) static var printRequests = 0

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// The books are closed while AppKit waits in a run loop of its own. If `terminate` was called from the main queue (a `Task`), that loop cannot run the
    /// queue, and this would wait for ever: code quits by `requestQuit`. While a sheet is up AppKit refuses to quit without asking here, as in every app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if controller.isQuitting { return .terminateCancel }
        if controller.documents.isEmpty, BookSession.live.isEmpty { return .terminateNow }
        Task {
            let quits = await controller.quit()
            sender.reply(toApplicationShouldTerminate: quits)
        }
        return .terminateLater
    }

    static func requestQuit() { NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0) }

    func applicationWillTerminate(_ notification: Notification) {
        for document in controller.books { document.book?.close() }
        engine.stop()
    }
}

/// Stands for the document rules until the window has the template's declarations for them (`SwiftBookRules`): it takes one command, which adds a line to a
/// text, for checks. Nothing in the window can send it.
struct TrialRules: BookRules {
    struct Command: Codable { let path: String, append: String }
    func validate(_ book: BookSnapshot) async throws {}
    func apply(_ commands: Data, to book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        let command = try JSONDecoder().decode(Command.self, from: commands)
        guard let text = book.documents[command.path], command.path.hasPrefix("texts/") else { throw BookError.invalidChange("There is no text \(command.path).") }
        return BookChange(edits: [command.path: .write(text + Data(command.append.utf8))], label: "Add Line")
    }
    func replay(_ step: BookStep, _ direction: BookStep.Direction, on book: BookSnapshot, context: RulesContext) async throws -> BookChange {
        BookChange(edits: step.edits(direction), label: step.label)
    }
}
