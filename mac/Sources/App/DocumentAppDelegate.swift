import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowLibrary
import ImageFlowMacViews
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowSyncCloudKit
import ImageFlowSyncSetup
import ImageFlowUI

/// The app: each book is an `NSDocument` with a `BookSession`.
@MainActor
final class DocumentAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    /// Only an engine with hidden pages: the templates of the books say in one what they declare.
    private let engine: any EditorEngine
    private let options: LaunchOptions
    private let launch: DocumentLaunch
    private var controller: BookDocumentController!
    #if !IMAGEFLOW_RELEASE
    private var testControl: DocumentTestControl?
    #endif
    private(set) var pictures: PictureLibraries?
    private var sentPhotos: PictureWatch?
    private(set) var agents: AgentAccess!
    private(set) var sync: AppSync!
    private(set) lazy var updates = AppUpdates(NativeSettings.ofApp(launch.settings))
    private(set) lazy var settings = SettingsWindow(agents, sync, updates.state, userData: launch.settings, pictures: pictures)
    private lazy var synced = SyncedBooks(sync, controller)
    private(set) lazy var syncedBooks = SyncedBooksWindow(synced)
    /// Beside the settings, so that a run with settings of its own has a library and a list of its own, too.
    private(set) lazy var templates = AppTemplates(launch.settings, engine: engine)
    private(set) lazy var recents = RecentBooks(folder: launch.settings)
    private(set) lazy var newBooks = NewBookWindow(templates, controller)
    private(set) lazy var library = TemplatesWindow(templates, sync)
    private(set) lazy var welcome = WelcomeWindow(recents, synced, controller, updates.state)

    init(engine: any EditorEngine, options: LaunchOptions, launch: DocumentLaunch) { (self.engine, self.options, self.launch) = (engine, options, launch) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        controller = BookDocumentController()
        assert(NSDocumentController.shared === controller)
        // Also a release build that a check started leaves the windows of the user's app alone.
        controller.restoresBooks = BookDocumentController.isOfUser(launch, isCheck: CheckMode.isAsked, iCloud: CloudKitEntitlements.ofThisProcess()?.environment)
        // The books that were open come back with the app, unless the user chose in System Settings that windows are closed with their app.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": controller.restoresBooks])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchClock.note("app")
        Logs.launch("ImageFlow " + SettingsWindow.version + " starts, macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
        let settings = NativeSettings.ofApp(launch.settings)
        // Without them the app starts with its own.
        do {
            let taken = try settings.takeOverElectronSettings()
            if !taken.isEmpty { Logs.app("Taken over from the settings of the other app: " + taken.joined(separator: ", ")) }
        } catch { Logs.failed("ImageFlow could not take over the settings of the other app", error) }
        if PanelPreferences.electron?.takeOver(from: launch.settings) == true { Logs.app("Taken over how the windows of the other app were") }
        settings.appearance.apply()
        MainMenu.install()
        do { pictures = try PictureLibraries.ofApp(launch, work: options.work) } catch { _ = controller.presentError(error) }
        if let pictures {
            sentPhotos = pictures.watchSent { [weak self] sent in Task { @MainActor in self?.take(sent) } }
            Task {
                // Without it Lightroom's photos stay offline, and say so.
                do { try await pictures.start() } catch { Logs.failed("ImageFlow cannot listen for Lightroom Classic", error) }
            }
        }
        sync = AppSync(launch.settings, engine: engine, locations: launch.locations, pictures: pictures) { [unowned self] in templates }
        sync.start()
        controller.start(DocumentSetup(engine: engine, options: options, locations: launch.locations, areCopies: launch.copies != nil, pictures: pictures, sync: sync, recents: recents))
        controller.listsInSystem = BookDocumentController.isOfUser(launch, isCheck: BookJobs.automated, iCloud: CloudKitEntitlements.ofThisProcess()?.environment)
        controller.onShow = { [weak self] in self?.welcome.close() }
        RecentsMenu.shared.recents = recents
        // macOS has asked before this for the books that were open, and `isOpening` counts them. If none of them opens, Welcome comes when macOS has the last answer.
        if launch.books.isEmpty, !controller.isOpening { showWelcome(nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(windowsRestored), name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        for url in launch.books {
            controller.openDocument(withContentsOf: url, display: true) { [controller, unowned self] _, _, error in
                guard let error else { return }
                controller!.presentError(error)
                self.welcomeIfEmpty()
            }
        }
        agents = AgentAccess(launch.settings, controller) { [unowned self] in templates }
        agents.onChange { [weak self] in for document in self?.controller.books ?? [] { document.book?.chromeChanged() } }
        agents.start()
        updates.start()
        #if !IMAGEFLOW_RELEASE
        testControl = DocumentTestControl(controller)
        #endif
    }

    /// Photos that the user sent from Lightroom Classic go into the book in front; without one the user chooses it.
    func take(_ sent: LightroomSent) {
        guard !controller.isQuitting else { return }
        if !BookJobs.automated { NSApp.activate() }
        if let book = controller.frontBook?.book {
            book.bookWindow.makeKeyAndOrderFront(nil)
            return book.take(sent: sent)
        }
        let alert = NSAlert()
        alert.messageText = "Open a book for \(sent.photos.count == 1 ? "one photo" : "\(sent.photos.count) photos") from Lightroom Classic"
        alert.informativeText = "No book is open. Choose the book to add them to."
        alert.addButton(withTitle: "Open Book…")
        alert.addButton(withTitle: "Cancel")
        guard !BookJobs.automated, alert.runModal() == .alertFirstButtonReturn else { return }
        controller.beginOpenPanel { [weak self] urls in
            guard let self, let url = urls?.first else { return }
            controller.openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
                if let error { self?.controller.presentError(error) } else if let book = (document as? BookDocument)?.book { book.take(sent: sent) }
            }
        }
    }

    @objc func showSettings(_ sender: Any?) {
        settings.showWindow(sender)
    }
    private func showSettings(_ pane: SettingsPane) {
        settings.select(pane)
        settings.showWindow(nil)
    }

    @objc func showSyncSettings(_ sender: Any?) { showSettings(.sync) }
    @objc func connectAgent(_ sender: Any?) { showSettings(.agents) }
    /// Settings says how it goes, also in a copy that cannot be updated.
    @objc func checkForUpdates(_ sender: Any?) {
        if updates.state.isReady { return updates.state.onCommand?(.restart) ?? () }
        showSettings(.general)
        updates.check()
    }
    @objc func showSyncLog(_ sender: Any?) { Logs.showSync() }

    @objc func newBook(_ sender: Any?) { newBooks.open() }
    @objc func showWelcome(_ sender: Any?) { welcome.showWindow(sender) }
    @objc func showTemplates(_ sender: Any?) { library.showWindow(sender) }
    func importTemplates(_ files: [URL]) {
        library.showWindow(nil)
        library.importTemplates(files)
    }
    private func welcomeIfEmpty() { if !controller.isOpening, controller.documents.isEmpty { showWelcome(nil) } }

    @objc private func windowsRestored(_ notification: Notification) { if welcome.window?.isVisible != true { welcomeIfEmpty() } }

    @objc func showSyncedBooks(_ sender: Any?) { syncedBooks.showWindow(sender) }

    /// Fallback Undo/Redo for non-document windows (Settings, Welcome, Templates, sheets) when no book window is key/main.
    @objc func undoBook(_ sender: Any?) {
        guard let key = NSApp.keyWindow else { return QuietChecks.beep() }
        if let text = key.firstResponder as? NSTextView {
            text.breakUndoCoalescing()
            if let manager = text.undoManager, manager.canUndo { manager.undo() } else { QuietChecks.beep() }
        } else if let manager = key.undoManager, manager.canUndo {
            manager.undo()
        } else if !key.tryToPerform(Selector(("undo:")), with: sender) {
            QuietChecks.beep()
        }
    }

    @objc func redoBook(_ sender: Any?) {
        guard let key = NSApp.keyWindow else { return QuietChecks.beep() }
        if let text = key.firstResponder as? NSTextView {
            if let manager = text.undoManager, manager.canRedo { manager.redo() } else { QuietChecks.beep() }
        } else if let manager = key.undoManager, manager.canRedo {
            manager.redo()
        } else if !key.tryToPerform(Selector(("redo:")), with: sender) {
            QuietChecks.beep()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates(_:)) { item.title = updates.state.isReady ? UpdatesState.Command.restart.rawValue : "Check for Updates…" }
        guard item.action == #selector(undoBook(_:)) || item.action == #selector(redoBook(_:)) else { return true }
        guard let key = NSApp.keyWindow else { return false }
        return BookDocumentWindow.validateWindowUndo(key, item: item, isUndo: item.action == #selector(undoBook(_:)))
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) { sync.remoteNotification(userInfo) }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { sync.registeredForPush(nil) }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { sync.registeredForPush(error) }

    /// Volumes that report no changes, such as network shares. Nor does Photos tell of access given in System Settings.
    func applicationDidBecomeActive(_ notification: Notification) {
        pictures?.checkAccess()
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
    /// A click on the Dock's icon, or the app is opened once more.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, !sender.windows.contains(where: \.isMiniaturized) else { return true }
        showWelcome(nil)
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// AppKit waits for the answer whether the app may quit.
    private var isTerminating = false
    private var onRefusedQuit: @MainActor () -> Void = {}

    /// The books are closed while AppKit waits in a run loop of its own. If `terminate` was called from the main queue (a `Task`), that loop cannot run the
    /// queue, and this would wait for ever: code quits by `requestQuit`. While a sheet is up AppKit refuses to quit without asking here, as in every app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if controller.isQuitting || isTerminating { return .terminateCancel }
        if controller.documents.isEmpty, BookSession.live.isEmpty, !sync.isWorking, synced.downloading.isEmpty, !updates.holdsQuit { return .terminateNow }
        isTerminating = true
        Task {
            guard await mayStopSync() else {
                isTerminating = false
                updates.quitWasCancelled()
                return sender.reply(toApplicationShouldTerminate: false)
            }
            let quits = await Logs.step("quit: closing \(controller.books.count) books") { await controller.quit() }
            // What is left goes on with the next launch.
            if quits { await Logs.step("quit: stopping sync") { await sync.stop() } } else { Logs.launch("quit: cancelled") }
            if !quits { updates.quitWasCancelled() } else if updates.holdsQuit { await Logs.step("quit: the update") { await updates.finishQuit() } }
            isTerminating = quits
            sender.reply(toApplicationShouldTerminate: quits)
        }
        return .terminateLater
    }

    /// What is on its way to other Macs, or from the storage to this one, stops with the app.
    private func mayStopSync() async -> Bool {
        let overview = sync.overview
        var left: [(name: String, count: Int)] = controller.books.compactMap { document in
            document.sync.flatMap { overview.open[$0.id]?.sending }.map { (document.shownTitle, max(1, $0.total - $0.done)) }
        }
        left += overview.closed.compactMap { folder, status in status.sending.map { (folder.deletingPathExtension().lastPathComponent, max(1, $0.total - $0.done)) } }
        if !left.isEmpty, await SyncRepairAlert.ask(.uploading(left)) != 0 { return false }
        let downloads = synced.downloading.count
        guard downloads > 0 else { return true }
        return await SyncRepairAlert.ask(.downloading(downloads)) == 0
    }

    static func requestQuit() { requestQuit {} }
    /// `refused`: the app goes on, as somebody cancelled or AppKit refused.
    static func requestQuit(refused: @escaping @MainActor () -> Void) {
        // One that is under way has its answer still to come.
        guard let app = NSApp.delegate as? DocumentAppDelegate, !app.isTerminating else { return }
        app.onRefusedQuit = refused
        NSObject.cancelPreviousPerformRequests(withTarget: app, selector: #selector(quitNow), object: nil)
        app.perform(#selector(quitNow), with: nil, afterDelay: 0)
    }
    @objc private func quitNow() {
        // This returns only if the app goes on, and not before that is decided.
        NSApp.terminate(nil)
        guard !isTerminating else { return }
        onRefusedQuit()
        onRefusedQuit = {}
    }

    func applicationWillTerminate(_ notification: Notification) {
        agents?.stop()
        for document in controller.books { document.book?.tearDown() }
        pictures?.stop()
        engine.stop()
        Logs.launch("quit")
        Logs.finish()
        if options.isOwnWork { try? FileManager.default.removeItem(at: options.work) }
    }
}
