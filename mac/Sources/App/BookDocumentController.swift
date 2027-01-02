import AppKit
import ImageFlowBook
import ImageFlowAppSupport
import ImageFlowConcurrency
import ImageFlowLibrary
import ImageFlowOpenBook
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import UniformTypeIdentifiers

/// Opens books as documents. It has to be made before the app has finished launching: the first one made is the shared one, and a book that the app is
/// launched with (`open -a`) is asked for right after.
@objc(BookDocumentController)
final class BookDocumentController: NSDocumentController {
    typealias Completion = (NSDocument?, Bool, Error?) -> Void

    private(set) var setup: DocumentSetup?
    /// Set as soon as it is made: macOS may ask it for books before the app is ready.
    var ports: AppPorts!
    /// A window of a book came up.
    var onShow: () -> Void = {}
    /// Books whose title is being changed without a window.
    private var retitling: [URL: Task<Void, Never>] = [:]
    /// Whether something that was asked for is still to open.
    var isOpening: Bool { !waiting.isEmpty || !opens.folders.isEmpty || lookingFor > 0 }
    /// How many books that were open are being looked for (`reopen`).
    private var lookingFor = 0
    private let opens = RunningOpens<BookDocument>()
    /// Requests from before the app was ready, or while it was quitting.
    private var waiting: [(url: URL, display: Bool, present: Bool, asks: Bool, completion: Completion)] = []
    /// Of the books that are being opened, those that somebody asked for: only about these is the user asked what is to be done when one does not open.
    private var asked: Set<URL> = []
    /// Whether macOS may open the books again that were open when the app quit. Set before the app has finished launching, as macOS asks before that.
    var restoresBooks = false
    /// Only in a run of the user's own. A check, a separate --user-data profile, or a trial on copies or with settings/state of its own neither opens the user's books nor has its own opened by the next launch.
    /// `iCloud`: the environment in the entitlements of this process. A build for testing iCloud has the ID of the installed app, and so its windows.
    static func isOfUser(_ launch: DocumentLaunch, isCheck: Bool, iCloud: String?) -> Bool {
        !isCheck && !launch.hasOwnFolder && launch.copies == nil && launch.state == nil && launch.settings == launch.userData && iCloud != "Development"
    }
    /// Documents whose sessions closed while quitting: kept visible until AppKit saves restorable window state on terminate, or closed if quitting is cancelled.
    private var endedDuringQuit: [BookDocument] = []
    func noteEndedDuringQuit(_ document: BookDocument) {
        if !endedDuringQuit.contains(where: { $0 === document }) { endedDuringQuit.append(document) }
    }
    private(set) var isQuitting = false

    var books: [BookDocument] { documents.compactMap { $0 as? BookDocument } }
    /// The book that the user worked in last, also while another app is in front.
    var frontBook: BookDocument? {
        currentDocument as? BookDocument ?? NSApp.orderedWindows.lazy.compactMap { window in self.books.first { $0.books.contains { $0.bookWindow === window } } }.first ?? books.last
    }

    /// The app is ready: opens what was asked for.
    func start(_ setup: DocumentSetup) {
        self.setup = setup
        openWaiting()
    }
    private func openWaiting() {
        let requests = waiting
        waiting = []
        for one in requests { open(one.url, display: one.display, present: one.present, asks: one.asks, one.completion) }
    }

    /// A folder is opened once: a request that comes while it is being opened joins that one. Not `super`, which reads the folder coordinated, while the
    /// session waits to write it coordinated, and fails after half a minute.
    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping Completion) {
        open(url, display: display, present: display, asks: true, completionHandler)
    }
    /// `present`: false while macOS restores a window so AppKit restores its frame and order before showing it. `asks`: the user may be asked about a book that does not open.
    private func open(_ url: URL, display: Bool, present: Bool, asks: Bool, _ completionHandler: @escaping Completion) {
        guard let setup, !isQuitting else { return waiting.append((url, display, present, asks, completionHandler)) }
        if TemplateArchive.isArchive(url) {
            completionHandler(nil, false, CocoaError(.userCancelled))
            return (NSApp.delegate as? DocumentAppDelegate)?.importTemplates([url]) ?? ()
        }
        let folder = BookPlace.canonical(url)
        if let busy = retitling[folder] {
            Task {
                await busy.value
                onRunLoop { self.open(url, display: display, present: present, asks: asks, completionHandler) }
            }
            return
        }
        if let closing = (document(for: folder) as? BookDocument)?.closing {
            // It may be closed or kept. The request is made again when that is settled.
            Task {
                _ = await closing.value
                onRunLoop { self.open(url, display: display, present: present, asks: asks, completionHandler) }
            }
            return
        }
        if let open = document(for: folder) {
            if display { self.show(open, present: present) }
            return completionHandler(open, true, nil)
        }
        if asks { asked.insert(folder) }
        let isFirst = opens.join(folder) { result, joined in
            switch result {
            case .success(let document):
                if display { self.show(document, present: present) }
                completionHandler(document, joined, nil)
            case .failure(let error): completionHandler(nil, false, error)
            }
        }
        guard isFirst else { return }
        Task {
            let result: Result<BookDocument, Error>
            do { result = .success(try await openOrRepair(folder, setup)) } catch { result = .failure(error) }
            onRunLoop {
                self.asked.remove(folder)
                self.opens.finish(folder, result)
            }
        }
    }

    private func show(_ document: NSDocument, present: Bool = true) {
        if document.windowControllers.isEmpty {
            if let book = document as? BookDocument { book.makeWindow(present: present) }
            else { document.makeWindowControllers() }
        }
        if present { document.showWindows() }
        onShow()
    }

    /// Gives a book another title. One that is not open is opened for it without a window, and saved.
    func retitle(_ folder: URL, _ title: String) async throws {
        guard let setup, !isQuitting else { return }
        let folder = BookPlace.canonical(folder)
        if let open = document(for: folder) as? BookDocument { return open.retitle(title) }
        guard retitling[folder] == nil, !opens.folders.contains(folder) else { throw BookError.busy }
        let work = Task {
            let (session, parts, opening) = try await read(folder, setup, false)
            let editing = BookEditing(session, parts, isCopy: setup.areCopies, pictures: nil, photos: nil, caches: setup.caches, facts: nil)
            var problem: (any Error)?
            if await editing.retitle(title) { do { _ = try await session.save(within: setup.patience) } catch { problem = error } } else { problem = EditorError(editing.refusals.words) }
            editing.end()
            _ = await session.close(within: setup.patience)
            await setup.sync.scheduler.failedToOpen(opening, CancellationError())
            if let problem { throw problem }
            await setup.recents.note(folder, title: title, bookID: await session.bookID, isOpening: false)
        }
        retitling[folder] = Task { _ = await work.result }
        defer { retitling[folder] = nil }
        try await work.value
    }

    /// The pictures that Welcome shows of the open books.
    func keepCovers() async { for document in books { await document.keepCover() } }

    /// A book that a sync has left partly updated does not open. The user says what is to be done about it, as often as it takes.
    private func openOrRepair(_ folder: URL, _ setup: DocumentSetup) async throws -> BookDocument {
        var next = SyncRepairChoice.tryAgain
        while true {
            do {
                guard next == .copy else { return try await open(folder, setup, finishingSyncHere: next == .finishHere) }
                guard let place = await SyncRepairAlert.place(for: folder, ports) else { throw CocoaError(.userCancelled) }
                let asides = try await BookSession.copyUnfinished(folder, to: place, locations: setup.locations(folder))
                if let news = SyncQuestion.copied(place, asides: asides) { _ = await SyncRepairAlert.ask(news) }
                return try await open(place, setup)
            } catch {
                guard !isQuitting, asked.contains(folder), let (question, choices) = SyncQuestion.repair(folder.deletingPathExtension().lastPathComponent, error) else { throw error }
                let answer = await SyncRepairAlert.ask(question)
                guard choices.indices.contains(answer) else { throw CocoaError(.userCancelled) }
                next = choices[answer]
            }
        }
    }

    private func open(_ folder: URL, _ setup: DocumentSetup, finishingSyncHere: Bool = false) async throws -> BookDocument {
        let (session, parts, opening) = try await read(folder, setup, finishingSyncHere)
        // The same folder by another way (a second mount of its disk, say).
        if let open = books.first(where: { $0.session === session }) {
            await setup.sync.scheduler.failedToOpen(opening, CancellationError())
            return open
        }
        LaunchClock.note("book read")
        let document = await BookDocument.make(session, parts, setup, opening)
        LaunchClock.note("document")
        addDocument(document)
        MainMenu.setBookMenusVisible(true)
        document.note(isOpening: true)
        return document
    }

    /// The session of a book, while nothing else here has it open. In a function without a local `session`: Swift 6.3, which builds the releases, takes that for the method in the closure.
    private func read(_ folder: URL, _ setup: DocumentSetup, _ finishingSyncHere: Bool) async throws -> (session: BookSession, parts: BookParts, opening: SyncScheduler.Opening) {
        let (book, opening): ((BookSession, BookParts), SyncScheduler.Opening) = try await setup.sync.opening(folder) { try await self.session(folder, setup, finishingSyncHere) }
        return (book.0, book.1, opening)
    }

    private func session(_ folder: URL, _ setup: DocumentSetup, _ finishingSyncHere: Bool) async throws -> (BookSession, BookParts) {
        opened.removeAll { $0.session == nil }
        // One whose document is gone, but that still has edits to save.
        if let open = await BookSession.session(at: folder), let parts = opened.first(where: { $0.session === open })?.parts { return (open, parts) }
        let parts = BookParts(setup.engine, changing: setup.changesPages), locations = setup.locations(folder), session: BookSession
        do { session = try await BookSession.open(folder, locations: locations, rules: parts.rules, outsideChanges: .watched, finishingSyncHere: finishingSyncHere) } catch BookError.notWritable {
            // On a disk or in a folder that takes no changes: it can still be read and exported.
            session = try await BookSession.open(folder, locations: locations, rules: parts.rules, outsideChanges: .watched, access: .readOnly)
        }
        opened.append(Opened(session: session, parts: parts))
        return (session, parts)
    }
    private struct Opened { weak var session: BookSession?; let parts: BookParts }
    private var opened: [Opened] = []

    override func removeDocument(_ document: NSDocument) {
        super.removeDocument(document)
        MainMenu.setBookMenusVisible(!books.isEmpty)
    }

    /// The list of books is `RecentBooks`, and the system's, for the Dock's menu, follows it (`SystemRecents`). Not in a trial: that works on copies in temporary folders, which are no use there.
    func listInSystem(_ recents: RecentBooks) {
        recents.onChange { [weak self, weak recents] in if let recents { self?.mirror(recents) } }
        mirror(recents)
    }
    private var mirrored: [URL]?, mirroring: Task<Void, Never>?
    private func mirror(_ recents: RecentBooks) {
        mirroring?.cancel()
        mirroring = Task {
            let places = await RecentBooks.places(of: recents.books), most = maximumRecentDocumentCount
            guard !Task.isCancelled else { return }
            switch SystemRecents.step(from: mirrored, to: recents.books, at: places, most: most) {
            case .nothing: return
            case .top(let book): noteInSystem(book)
            case .anew(let books):
                clearRecentDocuments(nil)
                for book in books.reversed() { noteInSystem(book) }
            }
            mirrored = SystemRecents.list(recents.books, at: places, most: most)
        }
    }
    private func noteInSystem(_ book: URL) { super.noteNewRecentDocumentURL(book) }
    /// AppKit notes what it opens and saves by itself.
    override func noteNewRecentDocumentURL(_ url: URL) {}

    /// Nobody answers where nobody is (`AppPorts.isAttended`).
    override func presentError(_ error: Error) -> Bool {
        Logs.app("told the user: " + LogFile.words(of: error))
        if ports.isAttended, case BookError.newerFormat = error {
            let alert = NSAlert(error: error)
            alert.addButton(withTitle: "Check for Updates…")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { NSApp.sendAction(#selector(DocumentAppDelegate.checkForUpdates(_:)), to: nil, from: nil) }
            return false
        }
        guard !ports.isAttended else { return super.presentError(error) }
        fputs(error.localizedDescription + "\n", stderr)
        return false
    }

    // MARK: - What macOS opens again

    /// macOS asks this of a book window that was open when the app quit. Not `super`, which reads the folder. The window is handed to AppKit unpresented so AppKit restores its saved frame, screen and order before showing it.
    override class func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        guard identifier == BookWindowState.window, let state = BookWindowState(state), let controller = shared as? BookDocumentController else {
            return completionHandler(nil, CocoaError(.userCancelled))
        }
        guard controller.restoresBooks else { return completionHandler(nil, CocoaError(.userCancelled)) }
        controller.reopen(present: false, { state.resolvedBook() }) { document, _, error in
            guard let book = (document as? BookDocument)?.book else { return completionHandler(nil, error ?? CocoaError(.userCancelled)) }
            book.restore(state)
            completionHandler(book.bookWindow, nil)
        }
    }
    override func reopenDocument(for url: URL?, withContentsOf contents: URL, display: Bool, completionHandler: @escaping Completion) {
        let folder = url ?? contents
        reopen(display: display, present: display, { BookWindowState.existingFolder(folder) }, completionHandler)
    }
    /// Nobody has asked for this book just now: one that is gone, in the Trash or does not open is left out, without a word but in the log.
    /// `find` says where it is, and is not called on the main thread: a folder can be on a disk that does not answer.
    private func reopen(display: Bool = true, present: Bool, _ find: @escaping @Sendable () -> URL?, _ completionHandler: @escaping Completion) {
        guard restoresBooks else { return completionHandler(nil, false, CocoaError(.userCancelled)) }
        lookingFor += 1
        Task {
            let found = await offMain(find)
            onRunLoop {
                self.lookingFor -= 1
                guard let found else {
                    Logs.app("A book that was open is not there any more, and is not opened again")
                    return completionHandler(nil, false, CocoaError(.fileNoSuchFile))
                }
                self.open(found, display: display, present: present, asks: false) { document, wasOpen, error in
                    if let error { Logs.failed("A book that was open could not be opened again", error) }
                    completionHandler(document, wasOpen, error)
                }
            }
        }
    }

    // MARK: - What AppKit would open by itself

    override func newDocument(_ sender: Any?) { AppKitRefusals.note() }
    override func openUntitledDocumentAndDisplay(_ display: Bool) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeUntitledDocument(ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeDocument(withContentsOf url: URL, ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeDocument(for url: URL?, withContentsOf contents: URL, ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func duplicateDocument(withContentsOf url: URL, copying: Bool, displayName: String?) throws -> NSDocument { throw AppKitRefusals.note() }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(newDocument(_:)) { return false }
        return item.action == #selector(openDocument(_:)) && hasNoDocuments || super.validateUserInterfaceItem(item)
    }
    /// A build signed for testing iCloud names no documents, so that the Finder opens none in it (mac/sign.mjs). AppKit then has nothing to choose in File › Open.
    private var hasNoDocuments: Bool { documentClassNames.isEmpty }
    override func beginOpenPanel(_ panel: NSOpenPanel, forTypes types: [String]?, completionHandler: @escaping (Int) -> Void) {
        super.beginOpenPanel(panel, forTypes: hasNoDocuments ? [BookDocument.type, "ch.wirhabenzeit.imageflow.template"] : types, completionHandler: completionHandler)
    }

    // MARK: - Quitting

    /// AppKit's own reviews of unsaved documents, before it asks the app's delegate. That one closes the books (`quit`).
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?, didReviewAllSelector selector: Selector?,
                                         contextInfo: UnsafeMutableRawPointer?) {
        answerAppKit(delegate, selector, from: self, true, contextInfo)
    }
    override func closeAllDocuments(withDelegate delegate: Any?, didCloseAllSelector selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        answerAppKit(delegate, selector, from: self, true, contextInfo)
    }

    /// Closes every book, and asks about each that cannot be saved. False when the user cancels. Until then no book is opened; afterwards those are that
    /// were asked for meanwhile. The windows of books that were closed all the same go by themselves (`BookDocument.sessionEnded`).
    func quit() async -> Bool {
        for document in books {
            guard document.closing == nil, let book = document.books.first(where: { $0.jobs.exporting }) else { continue }
            if await SyncQuestion.exporting(document.shownTitle, quits: true).ask(on: book.bookWindow) != 0, book.jobs.exporting { return false }
        }
        await keepCovers()
        isQuitting = true
        let limit = setup?.patience ?? 10
        // Those that are closing already see to themselves, unless that is cancelled. No other closing begins from here on.
        let open = books.filter { $0.closing == nil }, closings = books.compactMap(\.closing).map { closing in { await closing.value } }
        var hasWaited = false
        func closeEnded() {
            let ended = endedDuringQuit
            endedDuringQuit = []
            for document in ended where documents.contains(document) { document.close() }
        }
        func goOn() async {
            closeEnded()
            for document in open where documents.contains(document) { await document.closeWasCancelled() }
            // Those that ended meanwhile. Nobody closes them later.
            closeEnded()
            isQuitting = false
            openWaiting()
        }
        // Before a session refuses edits: a page may have one to make.
        func settle(_ documents: [BookDocument]) async -> Bool {
            for document in documents {
                if hasWaited { document.takesInput = false }
                guard await document.settleToClose() else { return false }
            }
            return true
        }
        let isReady = await ClosingBooks.prepare(after: closings, settle: { isLast in
            hasWaited = isLast
            return await settle(open)
        }) {
            // All at once, within the time that sync may take.
            await withTaskGroup(of: Bool.self) { group in
                for sync in open.compactMap(\.sync) { group.addTask { await sync.willClose() } }
                var any = false
                for await one in group where one { any = true }
                return any
            }
        }
        guard isReady else {
            await goOn()
            return false
        }
        var folders: [ObjectIdentifier: URL] = [:]
        let quits = await ClosingBooks.closeAll(within: limit, closeAll: { () async -> [ClosingBooks.Unsaved<BookSession>] in
            let unsaved = await BookSession.closeAll(within: limit)
            // The user is asked now, and may go on in the other windows until then.
            if !unsaved.isEmpty { for document in open { document.takesInput = true } }
            for one in unsaved { folders[ObjectIdentifier(one.session)] = await one.session.current.snapshot.folder }
            return unsaved.map { ClosingBooks.Unsaved($0.session, $0.reason) }
        }, settle: { givenUp in
            await settle(self.books.filter { document in !givenUp.contains { $0 === document.session } })
        }, asking: { session in
            self.books.first { $0.session === session }?.questions ?? UnsavedSheet(folder: folders[ObjectIdentifier(session)]!, ports)
        })
        if quits {
            // What was typed and given up, which the next launch offers. Nothing of the app runs after this.
            for document in open { await document.editing.drafts.flush() }
        } else { await goOn() }
        return quits
    }
}

/// Asks about a book that has no window, as it did not open.
@MainActor
enum SyncRepairAlert {
    /// The number of the button.
    static func ask(_ question: SyncQuestion) async -> Int {
        let alert = question.alert
        let response = await withCheckedContinuation { answer in onRunLoop { answer.resume(returning: alert.runModal()) } }
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
    /// Where the copy goes, which is a book of its own.
    static func place(for folder: URL, _ ports: AppPorts) async -> URL? {
        await ports.place(.init(purpose: .unsavedCopy, name: folder.deletingPathExtension().lastPathComponent + " copy", types: [UTType(BookDocument.type)].compactMap(\.self)), on: nil)
    }
}
extension SyncQuestion {
    @MainActor var alert: NSAlert {
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (message, detail)
        for title in buttons { alert.addButton(withTitle: title) }
        if buttons.count > 1 { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        if let destructive {
            alert.buttons[destructive].hasDestructiveAction = true
            alert.buttons[destructive].keyEquivalent = ""
        }
        return alert
    }
    /// The number of the button. The last one for a sheet that was taken down, and where the window is gone.
    @MainActor func ask(on window: NSWindow?, with own: NSAlert? = nil) async -> Int {
        guard let window else { return buttons.count - 1 }
        let alert = own ?? alert
        let response = await withCheckedContinuation { answer in alert.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return buttons.indices.contains(index) ? index : buttons.count - 1
    }
}
