import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowLegacyImport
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
    let services: AppServices
    private var launch: DocumentLaunch { services.launch }
    var ports: AppPorts { services.ports }
    private var controller: BookDocumentController!
    #if !IMAGEFLOW_RELEASE
    private var testControl: DocumentTestControl?
    #endif
    private(set) var pictures: PictureLibraries?
    private var sentPhotos: PictureWatch?
    private(set) var agents: AgentAccess!
    private(set) var sync: AppSync!
    private(set) lazy var updates = AppUpdates(services.settings, services.updates)
    private(set) lazy var settings = SettingsWindow(agents, sync, updates.state, userData: launch.settings, pictures: pictures, isShowingBooksWithWebKit: engine is WebKitEngine, services: services)
    private lazy var synced = SyncedBooks(sync, controller)
    private(set) lazy var syncedBooks = SyncedBooksWindow(synced, services.windows)
    /// Beside the settings, so that a run with settings of its own has a library and a list of its own, too.
    private(set) lazy var templates = AppTemplates(launch.settings, engine: engine, caches: services.caches, trash: services.trashTemplate)
    private(set) lazy var recents = RecentBooks(folder: launch.settings)
    private(set) lazy var newBooks = NewBookWindow(templates, controller, services.windows)
    private(set) lazy var library = TemplatesWindow(templates, sync, services.windows)
    private(set) lazy var welcome = WelcomeWindow(recents, synced, controller, updates.state, services.windows)

    init(engine: any EditorEngine, services: AppServices) { (self.engine, self.services) = (engine, services) }

    func applicationWillFinishLaunching(_ notification: Notification) {
        controller = BookDocumentController()
        assert(NSDocumentController.shared === controller)
        controller.ports = ports
        services.windows.notices.start()
        // Also a release build that a check started leaves the windows of the user's app alone.
        controller.restoresBooks = services.isOfUser
        // The books that were open come back with the app, unless the user chose in System Settings that windows are closed with their app.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": controller.restoresBooks])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchClock.note("app")
        Logs.launch("ImageFlow " + SettingsWindow.version + " starts, macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
        let settings = services.settings
        // What the app before this one left on this Mac (#803): the settings and the recent books now, before anything shows them, and the books in the background. This is
        // the only call; a book that has to be seen for its part is settled by its store when it is opened. Disposable copies have nothing of that app.
        let left = LegacyImport(userData: launch.userData, settings: launch.settings, books: launch.locations(for: launch.userData).books), withBooks = launch.copies == nil
        // `updates` is made after this, as it takes the channel and the choice about automatic checks from the settings.
        left.atLaunch(settings, recents, books: withBooks, log: { line in Task { @MainActor in Logs.app(line) } }, whenDone: { [weak self] _ in
            let failed = left.leftOver(), retried = left.leftOver(retried: true)
            Task { @MainActor in self?.updates.importEnded(failed, retried: retried) }
        })
        if withBooks { updates.awaitImport() } else { updates.importEnded(left.leftOver(books: false), retried: left.leftOver(books: false, retried: true)) }
        settings.appearance.apply()
        MainMenu.install()
        do { pictures = try PictureLibraries.ofApp(services.pictures, photos: services.windows.photos, work: services.options.work) } catch { _ = controller.presentError(error) }
        if let pictures {
            sentPhotos = pictures.watchSent { [weak self] sent in Task { @MainActor in self?.take(sent) } }
            Task {
                // Without it Lightroom's photos stay offline, and say so.
                do { try await pictures.start() } catch { Logs.failed("ImageFlow cannot listen for Lightroom Classic", error) }
            }
        }
        sync = AppSync(launch.settings, settings, engine: engine, locations: launch.locations, pictures: pictures, timing: services.syncTiming, compiled: services.caches.compiledTemplates) { [unowned self] in templates }
        sync.onChange { [notices = services.windows.notices, weak sync] in if let sync { notices.look(at: sync) } }
        sync.start()
        // The status bars of the windows read it.
        agents = AgentAccess(launch.settings, settings, controller) { [unowned self] in templates }
        let work = services.options.work, kept = services.drafts
        // The backups of a copy that goes with the app would never be offered again: they go with it.
        let drafts = { @MainActor in BookDrafts(folder: kept ?? work.appendingPathComponent("documents/" + UUID().uuidString + "/inline-drafts", isDirectory: true)) }
        controller.start(DocumentSetup(engine: engine, work: work, locations: launch.locations, areCopies: launch.copies != nil, pictures: pictures, sync: sync, windows: services.windows, caches: services.caches,
                                       changesPages: services.changesPages, recents: recents, drafts: drafts))
        if services.isOfUser { controller.listInSystem(recents) }
        controller.onShow = { [weak self] in self?.welcome.close() }
        (RecentsMenu.shared.recents, RecentsMenu.shared.ports) = (recents, ports)
        // macOS has asked before this for the books that were open, and `isOpening` counts them. If none of them opens, Welcome comes when macOS has the last answer.
        if launch.books.isEmpty, !controller.isOpening { showWelcome(nil) }
        NotificationCenter.default.addObserver(self, selector: #selector(windowsRestored), name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        for url in launch.books {
            controller.openDocument(withContentsOf: url, display: true) { [controller, unowned self] _, _, error in
                guard let error else { return }
                _ = controller!.presentError(error)
                self.welcomeIfEmpty()
            }
        }
        agents.start()
        updates.start()
        #if !IMAGEFLOW_RELEASE
        if services.record != nil { testControl = DocumentTestControl(controller) }
        #endif
    }

    /// Photos that the user sent from Lightroom Classic go into the book in front; without one the user chooses it.
    func take(_ sent: LightroomSent) {
        guard !controller.isQuitting else { return }
        ports.activate()
        if let book = controller.frontBook?.book {
            book.bookWindow.makeKeyAndOrderFront(nil)
            return book.assetOperations.take(sent: sent)
        }
        let alert = NSAlert()
        alert.messageText = "Open a book for \(sent.photos.count == 1 ? "one photo" : "\(sent.photos.count) photos") from Lightroom Classic"
        alert.informativeText = "No book is open. Choose the book to add them to."
        alert.addButton(withTitle: "Open Book…")
        alert.addButton(withTitle: "Cancel")
        guard ports.isAttended, alert.runModal() == .alertFirstButtonReturn else { return }
        controller.beginOpenPanel { [weak self] urls in
            guard let self, let url = urls?.first else { return }
            controller.openDocument(withContentsOf: url, display: true) { [weak self] document, _, error in
                if let error { _ = self?.controller.presentError(error) } else if let book = (document as? BookDocument)?.book { book.assetOperations.take(sent: sent) }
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
    @objc func showSyncLog(_ sender: Any?) { Logs.showSync(ports) }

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
    @objc func undoBook(_ sender: Any?) { UndoRouting.resolve(beside: NSApp.keyWindow).perform(.undo, sender, ports) }
    @objc func redoBook(_ sender: Any?) { UndoRouting.resolve(beside: NSApp.keyWindow).perform(.redo, sender, ports) }

    /// Find… in the windows that are not a book's.
    @objc func findInWindow(_ sender: Any?) { if !FindRouting.perform(in: NSApp.keyWindow) { ports.beep() } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(checkForUpdates(_:)) { item.title = updates.state.isReady ? UpdatesState.Command.restart.rawValue : "Check for Updates…" }
        return FindRouting.validate(item, in: NSApp.keyWindow) ?? UndoRouting.validate(item, UndoRouting.resolve(beside: NSApp.keyWindow)) ?? true
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) { sync.remoteNotification(userInfo) }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) { sync.registeredForPush(nil) }
    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) { sync.registeredForPush(error) }

    /// Volumes that report no changes, such as network shares. Nor does Photos tell of access given in System Settings.
    func applicationDidBecomeActive(_ notification: Notification) {
        services.windows.notices.cameToFront()
        pictures?.checkAccess()
        for document in controller.books { Task { await document.session.checkOutside() } }
    }

    /// The Finder's Print. A proof is asked for in the window of the book; AppKit would open the book without one, and print by itself.
    func application(_ application: NSApplication, printFiles files: [String], withSettings settings: [NSPrintInfo.AttributeKey: Any],
                     showPrintPanels: Bool) -> NSApplication.PrintReply {
        return .printingCancelled
    }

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
        for document in controller.books { for book in document.books { book.tearDown() } }
        pictures?.stop()
        engine.stop()
        Logs.launch("quit")
        Logs.finish()
        if services.options.isOwnWork { try? FileManager.default.removeItem(at: services.options.work) }
    }
}
