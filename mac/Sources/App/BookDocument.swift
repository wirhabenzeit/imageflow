import AppKit
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowAppSupport
import ImageFlowConcurrency
import ImageFlowLibrary
import ImageFlowOpenBook
import ImageFlowPictures
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import ImageFlowUI
import Synchronization

/// What a document needs from the app. Where the state of books is kept, and by which rules they are edited, is the caller's choice.
@MainActor
struct DocumentSetup {
    let engine: any EditorEngine
    /// Where the windows have their files of this run.
    let work: URL
    let locations: @Sendable (URL) -> BookLocations
    /// The books are disposable copies.
    let areCopies: Bool
    /// Apple Photos, Lightroom Classic and the previews, one set for all books.
    let pictures: PictureLibraries?
    let sync: AppSync
    /// What its windows have in common with those of other books, and what can be made again.
    let windows: WindowServices, caches: AppCaches
    /// Changes what the pages of a book are answered (`AppServices`).
    let changesPages: PageAnswerFilter?
    let recents: RecentBooks
    /// The store of a book that is opened for the texts that are typed on its sheets and not in it yet.
    let drafts: @MainActor () -> BookDrafts
    /// How long a save may take when a book is closed.
    var patience: TimeInterval = 10
}

/// Runs `body` from the run loop and not from the main queue, where a `Task` of the main actor runs. AppKit may show an alert or quit in `body`, with
/// a run loop of its own inside; inside a block of the main queue nothing else on that queue would run until it ended.
func onRunLoop(_ body: @escaping @MainActor () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { MainActor.assumeIsolated { body() } }
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

/// What AppKit tried and was refused, by name: a check looks here.
enum AppKitRefusals {
    private static let names = Mutex<[String]>([])
    static var all: [String] { names.withLock { $0 } }
    @discardableResult
    static func note(_ name: String = #function) -> CocoaError {
        names.withLock { $0.append(name) }
        return CocoaError(.featureUnsupported)
    }
}

/// An open book for AppKit: a thin front for its `BookSession`, which alone reads and writes the folder.
///
/// AppKit's own document machinery replaces the whole folder when it saves, copies it when it duplicates, and closes what it believes has no
/// edits. So nothing here calls `super` where AppKit would open, save, copy, revert or decide about closing. What `super` still does is
/// renaming and moving the folder.
///
/// Whether there are unsaved edits is said in one way only: `setDocumentEdited` of the window controller, which shows the dot. For AppKit the document
/// is never edited, so it neither autosaves nor asks about it.
@objc(BookDocument)
final class BookDocument: NSDocument {
    static let type = "ch.wirhabenzeit.imageflow.book"

    nonisolated let session: BookSession
    private let setup: DocumentSetup
    var ports: AppPorts { setup.windows.ports }
    /// What agents call the book by, and its jobs in the Dock. A book that is opened again gets another one.
    let agentHandle = UUID().uuidString.lowercased()
    private static let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources", isDirectory: true)
    private static let agentReference = AgentReference(skills: resources.appendingPathComponent("skills"), agents: resources.appendingPathComponent("agents"))
    private(set) lazy var agent = AgentBook(agentHandle, session, editing.queue, WindowForAgents(self), Self.agentReference)
    let editing: BookEditing
    private(set) var sync: BookSyncModel?
    /// The same for agents; nil until the book has that.
    var agentSync: AgentSync? {
        if madeAgentSync == nil, let sync { madeAgentSync = AgentSync(agentHandle, session, sync.forAgents(setup.sync)) { [agent] in await agent.revision(of: $0) } }
        return madeAgentSync
    }
    private var madeAgentSync: AgentSync?
    /// The windows that show the book, in the order in which they were made. All edit it by the one `editing`, and each shows its own part of it (`BookWorkspace`). The book is open until the last
    /// one is closed.
    private(set) var books: [BookWindowController] = []
    /// The one that a command of the book is for: the one in front, else the first.
    var book: BookWindowController? { books.first { $0.bookWindow.isMainWindow } ?? books.first }
    /// Whether something is open in one of them that is not in the book yet, or the book is being exported, which reads its folder as it goes.
    var isUserAtWork: Bool { editing.exports.isRunning || books.contains(where: \.isUserAtWork) }
    private(set) var hasUnsavedEdits = false
    /// Why the book cannot be saved now.
    private(set) var problem: BookError?
    /// It is in a format of ImageFlow 1.1, and is converted before it is edited.
    private(set) var isLegacy = false
    /// The user has said that it is not to be edited.
    private var isDeclined = false
    /// The book's own, which may be empty.
    private(set) var title = ""
    private var titled: BookRevision?, noted: (folder: URL, title: String)?
    /// The question about another program's version, while it is asked.
    var versionQuestion: Task<Void, Never>?
    /// The sheet that asks it.
    var versionAlert: NSAlert?
    /// What it was last asked about.
    var askedAbout: OutsideChange.ID?
    var isDuplicating = false
    private var following: [Task<Void, Never>] = []
    /// Shows in the Dock how far the jobs of the book are: each once, however many windows show it in their status bars.
    private var dock: Follower?

    private init(_ session: BookSession, _ editing: BookEditing, _ setup: DocumentSetup) {
        (self.session, self.editing, self.setup) = (session, editing, setup)
        super.init()
        editing.settleWindows = { [weak self] in try await self?.settleForJob() }
        editing.exports.willBegin = { [weak self] in await self?.sync?.holdBack() }
        editing.drafts.onProblem = { [weak self] in
            self?.book?.show(notice: "What is typed on the sheets cannot be backed up now: " + $0.localizedDescription, isError: true)
        }
        editing.exports.onChange = { [weak self] in self?.sync?.lookAtWork() }
    }

    /// The document of an open session, which syncs from here on if the book does. `opening`: as `AppSync.opening` gave it.
    static func make(_ session: BookSession, _ parts: BookParts, _ setup: DocumentSetup, _ opening: SyncScheduler.Opening) async -> BookDocument {
        let facts = await DocumentPictures.facts(in: session.current.snapshot.folder)
        let document = BookDocument(session, BookEditing(session, parts, isCopy: setup.areCopies, pictures: setup.pictures, photos: setup.windows.photos, caches: setup.caches, facts: facts, drafts: setup.drafts()), setup)
        // Before AppKit registers the document as a file presenter: otherwise it is asked to save while the session saves.
        await session.setPresenter(BookPresenter(document))
        let current = await session.current
        document.fileType = type
        document.fileURL = current.snapshot.folder
        document.hasUndoManager = false
        await document.readTitle(current)
        await document.readFormat()
        document.show(current)
        document.follow()
        document.sync = await DocumentSyncWindow.begin(setup.sync, document, opening)
        document.dock = Follower { [weak document] in document?.showInDock() }
        return document
    }
    private func showInDock() {
        showInDock("export", editing.exports.progress.map { ($0.done, $0.total) })
        showInDock("import", editing.copyProgress.now.map { ($0.done, $0.total) })
        showInDock("originals", (sync?.status?.fetching).map { ($0.done, $0.total) })
    }
    private func showInDock(_ task: String, _ progress: (done: Int?, total: Int?)?) { DockProgress.show(agentHandle + " " + task, progress) }

    private func follow() {
        let session = session
        following = [
            Task { [weak self] in
                for await _ in session.durability {
                    let current = await session.current
                    self?.show(current)
                    await self?.readTitle(current)
                }
                self?.sessionEnded()
            },
            Task { [weak self] in
                for await event in session.events {
                    switch event {
                    case .moved(let url), .found(let url): self?.follow(to: url)
                    case .conflict(let change): self?.conflictBegan(change)
                    case .conflictEnded: self?.conflictEnded()
                    case .conversion, .reloaded: await self?.readFormat()
                    default: break
                    }
                }
            },
        ]
    }

    private func show(_ current: BookState) {
        editing.update(current.history)
        (hasUnsavedEdits, problem) = (current.hasUnsavedEdits, current.durability.problem)
        // Else AppKit takes the session's saves for changes by another program.
        if let date = current.folderModified, fileModificationDate != date { fileModificationDate = date }
        for controller in windowControllers { controller.setDocumentEdited(hasUnsavedEdits) }
        sync?.lookAtWork()
        for book in books { book.show(problem: problem, hasUnsavedEdits: hasUnsavedEdits) }
    }

    private func readFormat() async {
        (isLegacy, isDeclined) = await (session.isLegacy, session.isDeclined)
        for book in books { book.statusBar.chrome.isClosedToEditing = isDeclined }
    }
    private func readTitle(_ current: BookState) async {
        let revision = current.snapshot.revision
        if titled != revision {
            struct Project: Decodable { let title: String? }
            let title = await Task.detached { (try? JSONDecoder().decode(Project.self, from: current.snapshot.project))?.title ?? "" }.value
            (titled, self.title) = (revision, title)
        }
        nameChanged()
    }
    /// Its title or its file has another name, or its folder is elsewhere.
    private func nameChanged() {
        guard let folder = fileURL, noted?.title != title || noted?.folder != folder else { return }
        noted = (folder, title)
        for book in books { book.bookWindow.invalidateRestorableState() }
        for controller in windowControllers { controller.synchronizeWindowTitleWithDocumentName() }
        showNameInWindow()
        note(isOpening: false)
    }
    private func showNameInWindow() {
        for book in books {
            let header = book.sidebar.model.header
            (header.fileName, header.canRename, header.isReadOnly) = (fileStem, !session.isReadOnly, session.isReadOnly)
            book.assetStrip.isReadOnly = session.isReadOnly
            header.rename = { [weak self] in self?.retitle($0) }
        }
    }
    /// For Open Recent and Welcome.
    func note(isOpening: Bool) {
        guard let folder = fileURL else { return }
        let title = shownTitle
        Task { await setup.recents.note(folder, title: title, bookID: await session.bookID, isOpening: isOpening) }
    }
    /// The picture that Welcome shows of the book.
    func keepCover() async {
        guard let book, let folder = fileURL else { return }
        var cover = await book.syncCover()
        if cover == nil, !setup.recents.hasCover(folder) { cover = await book.latestCover() }
        if let cover { setup.recents.keep(cover: cover, of: folder) }
    }

    private func conflictEnded() {
        // Not whatever sheet is there, which may be a question of another kind that this one waits behind.
        guard let sheet = versionAlert?.window else { return }
        sheet.sheetParent?.endSheet(sheet)
    }

    /// Has the book take what is being typed in its windows. False when that did not go in one of them, as the user has been told; the others are not asked then.
    func settle() async -> Bool { await unsettled() == nil }
    /// The same, with why not.
    private func unsettled() async -> String? {
        for book in books { if let problem = await book.settle() { return problem } }
        return nil
    }
    /// What the windows do for a job (`BookEditing.prepareForJob`): has the texts saved that are open in windows of their own, and has the book take what is being typed in its windows. Throws which text is
    /// not saved, or what else did not go in. If the job is cancelled, nothing more is entered or saved, and no field loses the keys.
    private func settleForJob() async throws {
        for book in books {
            try Task.checkCancellation()
            try await book.textEditors.settle(nil, holds: false)
        }
        for book in books { if let problem = try await book.settle(before: Task.checkCancellation) { throw BookEditing.SourceFailure(errorDescription: problem) } }
    }
    /// Has the texts saved that are open in windows of their own. Throws if one of them is not.
    func settleTexts() async throws {
        for book in books { try await book.textEditors.settle(nil, holds: false) }
    }
    /// The same before the book closes, with the texts that are open in windows of their own.
    func settleToClose() async -> Bool {
        for book in books { guard await book.textEditors.settle() else { return false } }
        return await settle()
    }

    /// AppKit notices most moves itself (`presentedItemDidMove`).
    private func follow(to url: URL) {
        let place = BookPlace.canonical(url)
        if fileURL.map(BookPlace.canonical) != place { fileURL = place }
        nameChanged()
    }

    func present(_ error: Error) {
        guard let window = windowForSheet else { return onRunLoop { NSDocumentController.shared.presentError(error) } }
        onRunLoop { self.presentError(error, modalFor: window, delegate: nil, didPresent: nil, contextInfo: nil) }
    }

    // MARK: - What AppKit may believe

    override class var autosavesInPlace: Bool { true }
    override class var preservesVersions: Bool { false }
    override class var autosavesDrafts: Bool { false }
    override var isDocumentEdited: Bool { false }
    override var hasUnautosavedChanges: Bool { false }
    override func updateChangeCount(_ change: NSDocument.ChangeType) {}
    override func updateChangeCount(withToken token: Any, for operation: NSDocument.SaveOperationType) {}
    override func scheduleAutosaving() {}

    // MARK: - Opening and writing are the session's

    override func read(from url: URL, ofType type: String) throws { throw AppKitRefusals.note() }
    override func read(from wrapper: FileWrapper, ofType type: String) throws { throw AppKitRefusals.note() }
    override func read(from data: Data, ofType type: String) throws { throw AppKitRefusals.note() }
    override func write(to url: URL, ofType type: String) throws { throw AppKitRefusals.note() }
    override func write(to url: URL, ofType type: String, for operation: NSDocument.SaveOperationType, originalContentsURL: URL?) throws {
        throw AppKitRefusals.note()
    }
    override func writeSafely(to url: URL, ofType type: String, for operation: NSDocument.SaveOperationType) throws { throw AppKitRefusals.note() }
    override func fileWrapper(ofType type: String) throws -> FileWrapper { throw AppKitRefusals.note() }
    override func data(ofType type: String) throws -> Data { throw AppKitRefusals.note() }

    // MARK: - Saving

    /// ⌘S. Not `super`, which looks for reasons to ask or to save elsewhere first.
    override func save(_ sender: Any?) {
        guard let url = fileURL else { return }
        save(to: url, ofType: Self.type, for: .saveOperation) { [weak self] error in
            guard let error, SavingBook.isNews(error) else { return }
            if case BookError.unresolvedConflict = error { self?.askForVersion() } else { self?.present(error) }
        }
    }

    /// Answers nil once the disk has every edit made before (docs/development/document-save-contract.md). With `super` AppKit writes a new folder in the place of the book, and the session loses it.
    override func save(to url: URL, ofType type: String, for operation: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
        guard operation == .saveOperation || operation == .autosaveInPlaceOperation, url == fileURL else { return completionHandler(AppKitRefusals.note()) }
        let session = session, limit = setup.patience
        performAsynchronousFileAccess { done in
            Task { @MainActor in
                // What was typed last is to be saved too.
                let text = await self.saveTexts()
                let problem = await SavingBook.save(settle: { await self.settle() }) {
                    let saved = try await session.save(within: limit)
                    if let date = saved.folderModified { self.fileModificationDate = date }
                }
                onRunLoop { done(); completionHandler(problem ?? text) }
            }
        }
    }
    /// Saves what is typed in the windows of texts. The first that is not saved is told: its window says why, but may be behind this one. The book is saved all the same.
    private func saveTexts() async -> Error? {
        for book in books { await book.textEditors.save() }
        // Not `isEdited`: what is typed meanwhile is saved next.
        guard let left = books.flatMap(\.textEditors.windows.values).map(\.model).first(where: { $0.status == .conflict || $0.status == .failed }) else { return nil }
        return BookEditing.SourceFailure(errorDescription: "“\(left.name)” is not saved. Its window says why.")
    }
    override func autosave(withImplicitCancellability implicit: Bool, completionHandler: @escaping (Error?) -> Void) {
        // The session saves by itself.
        completionHandler(nil)
    }

    // MARK: - Another program

    override func presentedItemDidChange() { look() }
    /// `NSDocument` does not implement it: `super` raises. Nor does it say that this one too is called on another thread: without `nonisolated` it would belong to the main actor, and stop the app there.
    nonisolated override func presentedSubitemDidChange(at url: URL) { look() }
    private nonisolated func look() {
        Task { await session.checkOutside() }
    }
    /// A program is about to read or write the folder and gets what is shown. AppKit would find no edits to save. An error refuses that program: only where the disk lacks an edit.
    override func savePresentedItemChanges(completionHandler: @escaping @Sendable (Error?) -> Void) {
        Task {
            do { _ = try await session.save(within: 5); completionHandler(nil) } catch BookError.closed, BookError.readOnly {
                // There is nothing to save. The system asks a document until it is gone, which is after its session, and while quitting long after.
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
    /// The session takes its own turns with other programs. AppKit would read the book again when they are done.
    override func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) { reader(nil) }
    override func relinquishPresentedItem(toWriter writer: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) { writer { self.look() } }
    /// AppKit would close the document. The session keeps the book in memory and waits for its folder.
    override func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable (Error?) -> Void) {
        completionHandler(nil)
        look()
    }

    // MARK: - Rename and Move To

    override func move(to url: URL, completionHandler: ((Error?) -> Void)? = nil) {
        let session = session
        super.move(to: url) { error in
            if let error { completionHandler?(error); return }
            Task {
                do {
                    // The app itself has moved it, so a folder on a disk that cannot say where the old one went is no copy.
                    try await session.moved(to: url, confirmed: true)
                    onRunLoop { completionHandler?(nil) }
                } catch { onRunLoop { completionHandler?(error) } }
            }
        }
    }
    override func presentedItemDidMove(to url: URL) {
        super.presentedItemDidMove(to: url)
        // Where it cannot follow, the book is `missing`, and says so.
        Task { try? await session.moved(to: url) }
    }

    // MARK: - Commands

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(rebuildTemplateDependencies(_:)) { return book != nil && !session.isReadOnly && !isRebuildingPackages }
        if let offered = offersSync(item.action) ?? offersBookCommand(item.action) { return offered }
        guard let action = item.action, let offer = DocumentCommands.offer(NSStringFromSelector(action), editing.history) else { return super.validateUserInterfaceItem(item) }
        if let title = offer.title { (item as? NSMenuItem)?.title = title }
        return offer.isEnabled
    }
    /// The packages of the template are being installed and bundled (BookDocument+Packages.swift).
    var isRebuildingPackages = false

    func undo() { if editing.canUndo { editing.undo() } else { ports.beep() } }
    func redo() { if editing.canRedo { editing.redo() } else { ports.beep() } }

    // MARK: File → Sync

    @objc func syncNow(_ sender: Any?) { sync?.syncNow() }
    @objc func downloadOriginals(_ sender: Any?) { sync?.downloadOriginals() }
    @objc func startSyncing(_ sender: Any?) { sync?.start() }
    @objc func stopSyncing(_ sender: Any?) { sync?.stop() }
    /// nil for a command that is not of this menu.
    private func offersSync(_ action: Selector?) -> Bool? {
        let offers = book == nil ? nil : sync?.offers
        switch action {
        case #selector(syncNow(_:)): return offers?.syncNow ?? false
        case #selector(downloadOriginals(_:)): return offers?.downloadOriginals ?? false
        case #selector(startSyncing(_:)): return offers?.start ?? false
        case #selector(stopSyncing(_:)): return offers?.stop ?? false
        default: return nil
        }
    }

    override func duplicate(_ sender: Any?) { AppKitRefusals.note() }
    override func duplicate() throws -> NSDocument { throw AppKitRefusals.note() }
    override func revertToSaved(_ sender: Any?) { AppKitRefusals.note() }
    override func revert(toContentsOf url: URL, ofType type: String) throws { throw AppKitRefusals.note() }
    override func browseVersions(_ sender: Any?) { AppKitRefusals.note() }
    override func saveAs(_ sender: Any?) { AppKitRefusals.note() }
    override func saveTo(_ sender: Any?) { AppKitRefusals.note() }
    override func moveToUbiquityContainer(_ sender: Any?) { AppKitRefusals.note() }
    // A proof is printed by the window (`BookJobs.printProof`), which has the questions, and can be cancelled. What comes here has passed it by, as a script does.
    // AppKit raises an exception for a document without a print operation, which ends the CEF app.
    override func printDocument(_ sender: Any?) { AppKitRefusals.note() }
    override func print(withSettings settings: [NSPrintInfo.AttributeKey: Any], showPrintPanel: Bool, delegate: Any?, didPrint selector: Selector?,
                        contextInfo: UnsafeMutableRawPointer?) {
        AppKitRefusals.note()
        answerAppKit(delegate, selector, from: self, false, contextInfo)
    }
    override func printOperation(withSettings settings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation { throw AppKitRefusals.note() }
    override func runPageLayout(_ sender: Any?) { AppKitRefusals.note() }
    override func saveToPDF(_ sender: Any?) { AppKitRefusals.note() }
    override func lock(_ sender: Any?) { AppKitRefusals.note() }
    override func lock(completionHandler: ((Error?) -> Void)? = nil) { completionHandler?(AppKitRefusals.note()) }
    override func unlock(_ sender: Any?) { AppKitRefusals.note() }
    override func unlock(completionHandler: ((Error?) -> Void)? = nil) { completionHandler?(AppKitRefusals.note()) }

    // MARK: - The window

    /// The window shows the book as the session has it, and the session alone writes it.
    override func makeWindowControllers() { makeWindow() }
    /// Opens a window of the book, beside those that it may have. nil if that could not be, which the user has been told.
    /// `present`: false while macOS restores a window, so AppKit restores its saved frame and order before showing it.
    @discardableResult
    func makeWindow(present: Bool = true) -> BookWindowController? {
        let work = setup.work.appendingPathComponent("windows", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch {
            self.present(error)
            return nil
        }
        let book = BookWindowController(engine: setup.engine, directory: work, editing: editing, services: setup.windows), isFirst = books.isEmpty
        books.append(book)
        book.sync = sync
        book.show(problem: problem, hasUnsavedEdits: hasUnsavedEdits)
        book.statusBar.chrome.isClosedToEditing = isDeclined
        // macOS opens it again with the app, by `BookDocumentController.restoreWindow`, which knows one window of a book. `keepsWindows`: those of a check are never kept, whoever may open books again there.
        book.bookWindow.identifier = BookWindowState.window
        book.bookWindow.restorationClass = BookDocumentController.self
        book.bookWindow.isRestorable = isFirst && setup.windows.keepsWindows && (NSDocumentController.shared as? BookDocumentController)?.restoresBooks == true
        book.show(present: present)
        // The title has the document's menu, with Rename and Move To.
        book.bookWindow.titleVisibility = .visible
        addWindowController(book)
        // Undo and Redo are the document's.
        book.historyChanged()
        // AppKit does not ask for it here, and nothing may change for a minute in a session that had edits before it had this window.
        book.setDocumentEdited(hasUnsavedEdits)
        showNameInWindow()
        if session.isReadOnly {
            book.bookWindow.subtitle = "Read-Only"
            book.report("This book is open for reading only. " + (BookError.readOnly.recoverySuggestion ?? ""))
        }
        LaunchClock.note("window")
        return book
    }

    /// One of several windows goes, and the book stays open in the others. What was entered in it is taken first, as when the book closes: AppKit asks that only of the last window.
    override func shouldCloseWindowController(_ windowController: NSWindowController, delegate: Any?, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        guard books.count > 1, closing == nil, let book = windowController as? BookWindowController else {
            return super.shouldCloseWindowController(windowController, delegate: delegate, shouldClose: selector, contextInfo: contextInfo)
        }
        let delegate = delegate as AnyObject
        Task {
            book.bookPresentation?.end()
            var may = await book.textEditors.settle()
            if may { may = await book.settle() == nil }
            if may, book.jobs.exporting { may = await SyncQuestion.exporting(shownTitle, quits: false).ask(on: book.bookWindow) == 0 || !book.jobs.exporting }
            if !may { book.textEditors.unlock() }
            onRunLoop { [may] in
                // The others were closed meanwhile: now it is the book that closes.
                if may, self.books.count == 1 { return self.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo) }
                answerAppKit(delegate, selector, from: self, may, contextInfo)
            }
        }
    }
    /// AppKit takes a window that was closed from the document. While the document itself closes, `close` sees to all of them.
    override func removeWindowController(_ windowController: NSWindowController) {
        super.removeWindowController(windowController)
        guard !isClosingAll, books.count > 1, let at = books.firstIndex(where: { $0 === windowController }) else { return }
        books.remove(at: at).closeWithDocument()
        // Whatever was under way in it is no more.
        sync?.lookAtWork()
    }
    private var isClosingAll = false

    /// What macOS keeps is the window's (`BookWindowState`). `super` would keep a bookmark of the folder and what it believes of unsaved edits.
    override func encodeRestorableState(with coder: NSCoder) {}
    override func encodeRestorableState(with coder: NSCoder, backgroundQueue queue: OperationQueue) {}
    override func restoreState(with coder: NSCoder) {}

    // MARK: - Closing

    /// The answer to a request to close, while the session saves and the user is asked. Quitting waits for it.
    private(set) var closing: Task<Bool, Never>?
    lazy var questions = UnsavedSheet(self)
    /// False while what the user does would come too late: from when its text is entered for the last time until its session has closed, or did not. Its window then takes no keys and
    /// no clicks. Sheets on it do. Always true for a book whose closing waited for nothing.
    var takesInput = true
    func closeWasCancelled() async {
        takesInput = true
        for book in books { book.textEditors.unlock() }
        await sync?.closeWasCancelled()
    }

    /// AppKit asks before it closes the document, and does so when it is told true. Not `super`, which knows no edits and closes at once.
    override func canClose(withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        let delegate = delegate as AnyObject
        let answer = { [unowned self] (may: Bool) in
            answerAppKit(delegate, selector, from: self, may, contextInfo)
        }
        guard closing == nil, (NSDocumentController.shared as? BookDocumentController)?.isQuitting != true else { return answer(false) }
        // It would cover what the user may be asked.
        for book in books { book.bookPresentation?.end() }
        let (session, limit) = (session, setup.patience)
        let task = Task {
            if let book = books.first(where: { $0.jobs.exporting }), await SyncQuestion.exporting(shownTitle, quits: false).ask(on: book.bookWindow) != 0, book.jobs.exporting { return false }
            // Before the session refuses edits: the page may have one to make.
            var may = await ClosingBooks.prepare(settle: { isLast in
                if isLast { self.takesInput = false }
                return await self.settleToClose()
            }) {
                // What was edited last is sent, if that does not take long.
                await self.sync?.willClose() ?? false
            }
            if may { await self.keepCover() }
            if may { may = await ClosingBooks.close(session, within: limit, asking: self.questions) }
            if !may { await self.closeWasCancelled() }
            return may
        }
        closing = task
        Task {
            let may = await task.value
            onRunLoop {
                self.closing = nil
                answer(may)
                if may { self.sessionEnded() }
            }
        }
    }

    /// The session has closed the book. While quitting, keep the window open until AppKit encodes restorable state on termination (closing it only if the quit is cancelled).
    private func sessionEnded() {
        guard closing == nil else { return }
        onRunLoop {
            if let controller = NSDocumentController.shared as? BookDocumentController, controller.isQuitting {
                return controller.noteEndedDuringQuit(self)
            }
            if NSDocumentController.shared.documents.contains(self) { self.close() }
        }
    }

    override func close() {
        for task in following { task.cancel() }
        isClosingAll = true
        for window in books.map(\.bookWindow) { for sheet in window.sheets { window.endSheet(sheet) } }
        super.close()
        for book in books { book.closeWithDocument() }
        books = []
        dock?.end()
        for task in ["export", "import", "originals"] { showInDock(task, nil) }
        // The last of what shows the book is gone.
        editing.end()
        // It is closed already, unless AppKit closed the document unasked. What is unsaved then keeps the session going: it is found again when the book is
        // opened or the app quits.
        let (session, sync, drafts) = (session, sync, editing.drafts)
        Task {
            await drafts.flush()
            await session.close(within: 1)
            await sync?.closed()
        }
    }
}
