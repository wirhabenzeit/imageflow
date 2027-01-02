import AppKit
import ImageFlowAppSupport
import ImageFlowSyncSetup
import PDFKit
import UniformTypeIdentifiers

/// What the app asks of the user by a panel or an alert, what it hands to other programs, and what it lets the user hear. The app has one, which its windows and documents are given: with the panels, alerts
/// and programs of the Mac (`Actions.live`), or in a check with answers of its own.
@MainActor
final class AppPorts {
    /// What a place is asked for.
    enum Purpose { case locateBook, newBook, exportTemplate, importTemplates, syncFolder, downloadBook, exportPDF, unsavedCopy, duplicateBook, pageFile }

    /// Something that is there already: folders, books or files.
    struct Opening {
        let purpose: Purpose
        var title: String? = nil, message = "", prompt: String
        var types: [UTType] = []
        var files = true, folders = false, several = false, makesFolders = false
    }
    /// The name and the place of something that is to be written.
    struct Saving {
        let purpose: Purpose
        var title: String? = nil, message = "", prompt: String? = nil
        let name: String
        var types: [UTType] = []
        /// Nothing that is there is written over.
        var needsFreePlace = false
        /// Where the panel begins; nil: where the last one was.
        var folder: URL? = nil
        /// What else is to be chosen.
        var accessory: NSView? = nil
    }
    enum Handing: Equatable {
        /// A page, or a file in the program it belongs to.
        case open(URL)
        /// In the Finder.
        case show([URL])
        static func show(_ file: URL) -> Self { .show([file]) }
        var words: String { switch self { case .open(let url): url.isFileURL ? url.path : url.absoluteString; case .show(let files): files.map(\.path).joined(separator: "\n") } }
    }

    struct Printing { let document: PDFDocument, title: String }
    enum Printed { case printed, cancelled, failed }

    // The answers come by a call and not from an `async` function: one that is there already is taken at once, as the checks of the settings expect.
    struct Actions {
        /// Answers nil where the user cancels.
        var chooseFolder: @MainActor (Opening, NSWindow, @escaping @MainActor ([URL]?) -> Void) -> Void
        /// `window`: nil where there is none that it is about.
        var chooseSavePlace: @MainActor (Saving, _ window: NSWindow?, @escaping @MainActor (URL?) -> Void) -> Void
        /// False where no program took it.
        var openOutside: @MainActor (Handing) -> Bool
        var presentAlert: @MainActor (NSAlert, NSWindow, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void
        /// An alert that only says something, and that nothing waits for.
        var showNews: @MainActor (NSAlert, NSWindow) -> Void
        /// Asks for the printer and the copies, and prints.
        var print: @MainActor (Printing, NSWindow, @escaping @MainActor (Printed) -> Void) -> Void
        /// Whether macOS shows notifications of the app. `asks`: the user is asked, if they never were.
        var mayNotify: @MainActor (_ asks: Bool, @escaping @MainActor (Bool) -> Void) -> Void
        /// The ID: of what it is about, for which there is one notification at most.
        var notify: @MainActor (String, WorkNotice) -> Void
        var takeDownNotices: @MainActor () -> Void
        /// Calls with the ID of a notification that was clicked.
        var watchNotices: @MainActor (@escaping @MainActor (String) -> Void) -> Void
        /// Shows a menu at a point of the screen, and says when it is gone.
        var popUp: @MainActor (NSMenu, NSPoint, @escaping @MainActor () -> Void) -> Void
        /// Onto the pasteboard.
        var copy: @MainActor (String) -> Void
        var beep: @MainActor () -> Void
        /// Brings the app to the front.
        var activate: @MainActor () -> Void
    }

    private var actions: Actions
    /// Somebody sees the windows and answers what they ask: they move, and questions may hold things up.
    let isAttended: Bool

    init(_ actions: Actions, isAttended: Bool) { (self.actions, self.isAttended) = (actions, isAttended) }

    #if !IMAGEFLOW_RELEASE
    /// Other actions for as long as `body` runs, for all that has these ports: what a button of a window starts goes by them too. So `body` waits for what it has started.
    func withOverrides<Result>(_ change: (inout Actions) -> Void, _ body: @MainActor () async throws -> Result) async rethrows -> Result {
        let before = actions
        change(&actions)
        defer { actions = before }
        return try await body()
    }
    #endif
}

// MARK: - The app's own

extension AppPorts.Actions {
    /// The panels, alerts and programs of the Mac.
    static let live = Self(chooseFolder: { asked, window, answer in
        let panel = NSOpenPanel()
        if let title = asked.title { panel.title = title }
        (panel.message, panel.prompt) = (asked.message, asked.prompt)
        (panel.canChooseFiles, panel.canChooseDirectories, panel.allowsMultipleSelection, panel.canCreateDirectories) = (asked.files, asked.folders, asked.several, asked.makesFolders)
        if !asked.types.isEmpty { panel.allowedContentTypes = asked.types }
        panel.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response == .OK ? panel.urls : nil) } }
    }, chooseSavePlace: { asked, window, answer in
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asked.name
        if let title = asked.title { panel.title = title }
        if let prompt = asked.prompt { panel.prompt = prompt }
        if !asked.message.isEmpty { panel.message = asked.message }
        if !asked.types.isEmpty { panel.allowedContentTypes = asked.types }
        if asked.needsFreePlace { panel.delegate = FreePlace.shared }
        if let folder = asked.folder { panel.directoryURL = folder }
        panel.accessoryView = asked.accessory
        let ended = { @MainActor (response: NSApplication.ModalResponse) in answer(response == .OK ? panel.url : nil) }
        guard let window else { return onRunLoop { ended(panel.runModal()) } }
        panel.beginSheetModal(for: window) { response in MainActor.assumeIsolated { ended(response) } }
    }, openOutside: { handing in
        switch handing {
        case .open(let url): return NSWorkspace.shared.open(url)
        case .show(let files):
            NSWorkspace.shared.activateFileViewerSelecting(files)
            return true
        }
    }, presentAlert: { alert, window, answer in
        alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response) } }
    }, showNews: { alert, window in
        alert.beginSheetModal(for: window)
    }, print: { asked, window, ended in
        guard let operation = PrintRun.operation(for: asked) else { return ended(.failed) }
        // From the run loop, as `popUp`: the system prints in a loop of its own.
        onRunLoop { PrintRun(ended).start(operation, on: window) }
    }, mayNotify: { asks, answer in
        Task { answer(await NoticeCentre.isAllowed(asks: asks)) }
    }, notify: { id, notice in
        Task { await NoticeCentre.post(id, notice) }
    }, takeDownNotices: { NoticeCentre.takeDown() }, watchNotices: { NoticeCentre.shared.watch($0) }, popUp: { menu, point, closed in
        // From the run loop and not in a task: while a menu is open, the main queue then goes on, and with it the book and the page.
        onRunLoop {
            menu.popUp(positioning: nil, at: point, in: nil)
            closed()
        }
    }, copy: { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }, beep: { NSSound.beep() }, activate: { NSApp.activate() })
}

// MARK: - Asking

extension AppPorts {
    func chooseFolder(_ asked: Opening, on window: NSWindow, _ answer: @escaping @MainActor ([URL]?) -> Void) { actions.chooseFolder(asked, window, answer) }
    func choosePlace(_ asked: Saving, on window: NSWindow?, _ answer: @escaping @MainActor (URL?) -> Void) { actions.chooseSavePlace(asked, window, answer) }

    func open(_ asked: Opening, on window: NSWindow) async -> [URL]? {
        await withCheckedContinuation { continuation in chooseFolder(asked, on: window) { continuation.resume(returning: $0) } }
    }
    func place(_ asked: Saving, on window: NSWindow?) async -> URL? {
        await withCheckedContinuation { continuation in choosePlace(asked, on: window) { continuation.resume(returning: $0) } }
    }
    func answer(to alert: NSAlert, on window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in actions.presentAlert(alert, window) { continuation.resume(returning: $0) } }
    }
    /// The number of the button. The last one for a sheet that was taken down.
    func answer(to question: SyncQuestion, on window: NSWindow) async -> Int {
        let index = await answer(to: question.alert, on: window).rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return question.buttons.indices.contains(index) ? index : question.buttons.count - 1
    }
    /// Says what went wrong, and waits for nobody.
    func tell(_ error: any Error, on window: NSWindow) { actions.presentAlert(NSAlert(error: error), window) { _ in } }
    /// Says what is in the status bar already, for whoever does not look there.
    func showNews(_ alert: NSAlert, on window: NSWindow) { actions.showNews(alert, window) }

    /// False where no program took it.
    @discardableResult func open(_ url: URL) -> Bool { actions.openOutside(.open(url)) }
    func show(_ files: [URL]) { _ = actions.openOutside(.show(files)) }
    func show(_ file: URL) { show([file]) }
    func print(_ asked: Printing, on window: NSWindow, _ ended: @escaping @MainActor (Printed) -> Void) { actions.print(asked, window, ended) }
    func mayNotify(asks: Bool, _ answer: @escaping @MainActor (Bool) -> Void) { actions.mayNotify(asks, answer) }
    func notify(_ id: String, _ notice: WorkNotice) { actions.notify(id, notice) }
    func takeDownNotices() { actions.takeDownNotices() }
    func watchNotices(_ opened: @escaping @MainActor (String) -> Void) { actions.watchNotices(opened) }
    func popUp(_ menu: NSMenu, at point: NSPoint, closed: @escaping @MainActor () -> Void) { actions.popUp(menu, point, closed) }
    func copy(_ text: String) { actions.copy(text) }
    /// What was asked for cannot be done now.
    func beep() { actions.beep() }
    func activate() { actions.activate() }
}
