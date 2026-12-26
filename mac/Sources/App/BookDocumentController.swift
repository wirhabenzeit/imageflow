import AppKit
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowSyncSetup
import ImageFlowUI
import UniformTypeIdentifiers

/// Opens books as documents. It has to be made before the app has finished launching: the first one made is the shared one, and a book that the app is
/// launched with (`open -a`) is asked for right after.
@objc(BookDocumentController)
final class BookDocumentController: NSDocumentController {
    typealias Completion = (NSDocument?, Bool, Error?) -> Void

    private var setup: DocumentSetup?
    private let opens = RunningOpens<BookDocument>()
    /// Requests from before the app was ready, or while it was quitting.
    private var waiting: [(URL, Bool, Completion)] = []
    private(set) var isQuitting = false

    var books: [BookDocument] { documents.compactMap { $0 as? BookDocument } }
    /// The book that the user worked in last, also while another app is in front.
    var frontBook: BookDocument? {
        currentDocument as? BookDocument ?? NSApp.orderedWindows.lazy.compactMap { window in self.books.first { $0.book?.window === window } }.first ?? books.last
    }

    /// The app is ready: opens what was asked for.
    func start(_ setup: DocumentSetup) {
        self.setup = setup
        openWaiting()
    }
    private func openWaiting() {
        let requests = waiting
        waiting = []
        for (url, display, completion) in requests { openDocument(withContentsOf: url, display: display, completionHandler: completion) }
    }

    /// A folder is opened once: a request that comes while it is being opened joins that one. Not `super`, which reads the folder coordinated, while the
    /// session waits to write it coordinated, and fails after half a minute.
    override func openDocument(withContentsOf url: URL, display: Bool, completionHandler: @escaping Completion) {
        guard let setup, !isQuitting else { return waiting.append((url, display, completionHandler)) }
        let folder = BookPlace.canonical(url)
        if let closing = (document(for: folder) as? BookDocument)?.closing {
            // It may be closed or kept. The request is made again when that is settled.
            Task {
                _ = await closing.value
                onRunLoop { self.openDocument(withContentsOf: url, display: display, completionHandler: completionHandler) }
            }
            return
        }
        if let open = document(for: folder) {
            if display { self.show(open) }
            return completionHandler(open, true, nil)
        }
        let isFirst = opens.join(folder) { result, joined in
            switch result {
            case .success(let document):
                if display { self.show(document) }
                completionHandler(document, joined, nil)
            case .failure(let error): completionHandler(nil, false, error)
            }
        }
        guard isFirst else { return }
        Task {
            let result: Result<BookDocument, Error>
            do { result = .success(try await openOrRepair(folder, setup)) } catch { result = .failure(error) }
            onRunLoop { self.opens.finish(folder, result) }
        }
    }

    private func show(_ document: NSDocument) {
        if document.windowControllers.isEmpty { document.makeWindowControllers() }
        document.showWindows()
    }

    /// A book that a sync has left partly updated does not open. The user says what is to be done about it, as often as it takes.
    private func openOrRepair(_ folder: URL, _ setup: DocumentSetup) async throws -> BookDocument {
        var next = SyncRepairChoice.tryAgain
        while true {
            do {
                guard next == .copy else { return try await open(folder, setup, finishingSyncHere: next == .finishHere) }
                guard let place = await SyncRepairAlert.place(for: folder) else { throw CocoaError(.userCancelled) }
                let asides = try await BookSession.copyUnfinished(folder, to: place, locations: setup.locations(folder))
                if let news = SyncQuestion.copied(place, asides: asides) { _ = await SyncRepairAlert.ask(news) }
                return try await open(place, setup)
            } catch {
                guard !isQuitting, let (question, choices) = SyncQuestion.repair(folder.deletingPathExtension().lastPathComponent, error) else { throw error }
                let answer = await SyncRepairAlert.ask(question)
                guard choices.indices.contains(answer) else { throw CocoaError(.userCancelled) }
                next = choices[answer]
            }
        }
    }

    private func open(_ folder: URL, _ setup: DocumentSetup, finishingSyncHere: Bool = false) async throws -> BookDocument {
        let ((session, parts), opening) = try await setup.sync.opening(folder) { try await session(folder, setup, finishingSyncHere) }
        // The same folder by another way (a second mount of its disk, say).
        if let open = books.first(where: { $0.session === session }) {
            await setup.sync.scheduler.failedToOpen(opening, CancellationError())
            return open
        }
        LaunchClock.note("book read")
        let document = await BookDocument.make(session, parts, setup, opening)
        LaunchClock.note("document")
        addDocument(document)
        return document
    }

    private func session(_ folder: URL, _ setup: DocumentSetup, _ finishingSyncHere: Bool) async throws -> (BookSession, BookParts) {
        opened.removeAll { $0.session == nil }
        // One whose document is gone, but that still has edits to save.
        if let open = await BookSession.session(at: folder), let parts = opened.first(where: { $0.session === open })?.parts { return (open, parts) }
        let parts = BookParts(setup.engine), session = try await BookSession.open(folder, locations: setup.locations(folder), rules: parts.rules, finishingSyncHere: finishingSyncHere)
        opened.append(Opened(session: session, parts: parts))
        return (session, parts)
    }
    private struct Opened { weak var session: BookSession?; let parts: BookParts }
    private var opened: [Opened] = []

    override func removeDocument(_ document: NSDocument) {
        super.removeDocument(document)
        if NSApp.mainMenu === (document as? BookDocument)?.menuBar || documents.isEmpty {
            MainMenu.show(books.compactMap(\.menuBar).last ?? DocumentMenu.withoutBook())
        }
    }

    /// AppKit notes every document it is given. Trials work on copies in temporary folders, which are no use in Open Recent or the Dock's menu.
    override func noteNewRecentDocumentURL(_ url: URL) {}

    /// Nobody answers in a check.
    override func presentError(_ error: Error) -> Bool {
        Logs.app("told the user: " + LogFile.words(of: error))
        guard BookJobs.automated else { return super.presentError(error) }
        fputs(error.localizedDescription + "\n", stderr)
        return false
    }

    // MARK: - What AppKit would open by itself

    override func reopenDocument(for url: URL?, withContentsOf contents: URL, display: Bool, completionHandler: @escaping Completion) {
        AppKitRefusals.note()
        completionHandler(nil, false, CocoaError(.userCancelled))
    }
    override class func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder, completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        AppKitRefusals.note()
        completionHandler(nil, CocoaError(.userCancelled))
    }
    override func newDocument(_ sender: Any?) { AppKitRefusals.note() }
    override func openUntitledDocumentAndDisplay(_ display: Bool) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeUntitledDocument(ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeDocument(withContentsOf url: URL, ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func makeDocument(for url: URL?, withContentsOf contents: URL, ofType type: String) throws -> NSDocument { throw AppKitRefusals.note() }
    override func duplicateDocument(withContentsOf url: URL, copying: Bool, displayName: String?) throws -> NSDocument { throw AppKitRefusals.note() }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(newDocument(_:)) ? false : super.validateUserInterfaceItem(item)
    }

    // MARK: - Quitting

    /// AppKit's own reviews of unsaved documents, before it asks the app's delegate. That one closes the books (`quit`).
    override func reviewUnsavedDocuments(withAlertTitle title: String?, cancellable: Bool, delegate: Any?, didReviewAllSelector selector: Selector?,
                                         contextInfo: UnsafeMutableRawPointer?) {
        goOn(delegate, selector, contextInfo)
    }
    override func closeAllDocuments(withDelegate delegate: Any?, didCloseAllSelector selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        goOn(delegate, selector, contextInfo)
    }
    /// AppKit's, though not in its headers: it closes every document without asking.
    @objc func closeAllDocuments() { AppKitRefusals.note() }
    private func goOn(_ delegate: Any?, _ selector: Selector?, _ contextInfo: UnsafeMutableRawPointer?) {
        guard let selector, let delegate = delegate as AnyObject?, let method = delegate.method(for: selector) else { return }
        typealias Reply = @convention(c) (AnyObject, Selector, AnyObject, ObjCBool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(method, to: Reply.self)(delegate, selector, self, ObjCBool(true), contextInfo)
    }

    /// Closes every book, and asks about each that cannot be saved. False when the user cancels. Until then no book is opened; afterwards those are that
    /// were asked for meanwhile. The windows of books that were closed all the same go by themselves (`BookDocument.sessionEnded`).
    func quit() async -> Bool {
        isQuitting = true
        let limit = setup?.patience ?? 10
        // Those that are closing already see to themselves, unless that is cancelled. No other closing begins from here on.
        let open = books.filter { $0.closing == nil }, closings = books.compactMap(\.closing).map { closing in { await closing.value } }
        var hasWaited = false
        func goOn() async {
            for document in open { await document.closeWasCancelled() }
            isQuitting = false
            openWaiting()
        }
        // Before a session refuses edits: a page may have one to make.
        func settle(_ documents: [BookDocument]) async -> Bool {
            for document in documents {
                if hasWaited { document.takesInput = false }
                guard await document.settle() else { return false }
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
                return await group.reduce(false) { $0 || $1 }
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
            self.books.first { $0.session === session }?.questions ?? UnsavedSheet(folder: folders[ObjectIdentifier(session)]!)
        })
        if !quits { await goOn() }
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
    static func place(for folder: URL) async -> URL? {
        if BookJobs.automated { return UnsavedSheet.place }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = folder.deletingPathExtension().lastPathComponent + " copy"
        if let type = UTType(BookDocument.type) { panel.allowedContentTypes = [type] }
        let response = await withCheckedContinuation { answer in onRunLoop { answer.resume(returning: panel.runModal()) } }
        return response == .OK ? panel.url : nil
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
    @MainActor func ask(on window: NSWindow?) async -> Int {
        guard let window else { return buttons.count - 1 }
        let alert = alert
        let response = await withCheckedContinuation { answer in alert.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return buttons.indices.contains(index) ? index : buttons.count - 1
    }
}

extension BookDocument {
    var menuBar: NSMenu? { (book?.window as? BookDocumentWindow)?.menuBar }
}
