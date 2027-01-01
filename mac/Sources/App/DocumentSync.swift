import AppKit
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowSync
import ImageFlowSyncCloudKit
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// The window of a book for `BookSyncModel`, which decides what is asked and when: here are only the sheets, the texts and the Finder of the Mac.
@MainActor
final class DocumentSyncWindow: BookSyncWindow {
    private weak var document: BookDocument?
    private var typing: NSObjectProtocol?

    /// `opening`: what `AppSync.opening` gave.
    static func begin(_ app: AppSync, _ document: BookDocument, _ opening: SyncScheduler.Opening) async -> BookSyncModel {
        let session = document.session, pictures = document.editing.pictures.map { pictures in
            pictures.forSync { [weak document] in await document?.book?.syncCover() }
        }
        let id = await app.scheduler.opened(opening, SyncableBook(session: session, pictures: pictures, templates: AppSync.compiledTemplates()))
        app.logger.names[id] = SyncLogger.bookID(in: await session.current.snapshot.folder)
        let window = DocumentSyncWindow(document), model = await BookSyncModel.following(id, session, in: app, window: window)
        window.listen(for: model)
        return model
    }
    private init(_ document: BookDocument) { self.document = document }
    func ended() {
        if let typing { NotificationCenter.default.removeObserver(typing) }
        typing = nil
    }

    private func listen(for model: BookSyncModel) {
        typing = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self, weak model] note in
            let editor = note.object as? NSTextView
            MainActor.assumeIsolated { if let editor, self?.hasFocus(editor) == true { model?.typed(editor.string) } }
        }
    }
    private func hasFocus(_ editor: NSTextView) -> Bool {
        guard let window = editor.window, document?.books.contains(where: { $0.bookWindow === window }) == true else { return false }
        return window.firstResponder === editor
    }

    var name: String { document?.displayName ?? "" }
    var isOpen: Bool { document?.book != nil }
    var isUserAtWork: Bool { document?.isUserAtWork == true }
    var focusedText: String? { (document?.book?.bookWindow.firstResponder as? NSTextView).flatMap { $0.isEditable ? $0.string : nil } }
    func report(_ words: String) { document?.book?.report(words) }
    func present(_ error: any Error) { document?.present(error) }
    func ask(_ question: SyncQuestion) async -> Int { await question.ask(on: document?.book?.bookWindow) }
    func conflictQuestion(_ choices: ConflictChoices, isNew: Bool) -> (any ConflictQuestion)? {
        guard let window = document?.book?.bookWindow, window.attachedSheet == nil else { return nil }
        return ConflictSheet(choices, isNew: isNew, on: window)
    }
    /// The template names its fields. What only the other version has goes by that one.
    func names(for divergence: SyncDivergence) async -> ConflictNames? {
        guard let window = document?.book, let mine = try? await window.editing.queue.book().book else { return nil }
        let sheets = window.workspace.sheets.map { Dictionary($0.rows.map { ($0.id.text, $0.name) }, uniquingKeysWith: { first, _ in first }) }
        let sources = Dictionary((window.assets?.items ?? []).map { ($0.id.text, $0.name) }, uniquingKeysWith: { first, _ in first })
        return ConflictNames(mine, others: divergence.versions.reversed().map { ($0.project, $0.photos) }, titles: sheets ?? [:], sources: sources,
                             facts: [divergence.facts] + divergence.versions.reversed().map(\.facts))
    }
    func reveal(_ folder: URL) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
    func showSyncSettings() { (NSApp.delegate as? DocumentAppDelegate)?.showSyncSettings(nil) }
    func convertForSync() async throws -> Bool {
        guard let document, let book = document.book else { return false }
        return try await BookEditing.$origin.withValue(book.observation) { try await document.editing.convertForSync() }
    }
}

extension AppSync: SyncApp {
    func formerStorage(_ remoteID: String) async -> SyncRemote? { await SyncConnection.remote(remoteID, among: settings.formerSync) }
    func syncTemplates() { templates.syncNow() }
}

extension BookSyncModel {
    /// For the tools of agents. They decide with the same `resolver`, so never at the same time as the user.
    func forAgents(_ app: AppSync) -> BookSyncAccess {
        BookSyncAccess(app.scheduler, id, resolver) { @MainActor [weak self, weak app] in
            BookSyncAccess.Facts(place: app?.place, syncs: self?.syncs ?? false, isAutomatic: app?.settings.syncAutomatically ?? false)
        } tookIn: { @MainActor [weak self] in self?.tell(ofAgent: $0) }
    }
}

extension BookWindowController {
    /// The user has begun something that is not in the book yet: a text that is open, an editor or a drag in the page, a drag in a list, or an export, which reads the
    /// folder as it goes.
    var isUserAtWork: Bool {
        editorBridge.pageTyping || editorBridge.pageEditing != nil || editorBridge.pageHasEdits || isDraggingInList || jobs.exporting
    }

    /// The cover for the next version that is sent; nil while its preview is not of the book as it is. It is never waited for.
    func syncCover() async -> Data? {
        guard let file = coverPreview, let picture = await cover(file) else { return nil }
        // Edited meanwhile.
        return coverPreview == file ? picture : nil
    }
    /// The one that was drawn last, which may be of the book before its last edits: for a list, where that is better than none.
    func latestCover() async -> Data? {
        guard canvas.document.sheets.first?.isReadable == true else { return nil }
        return await cover(previews.previewFile(0))
    }
    private func cover(_ file: URL) async -> Data? {
        let isSpread = workspace.sheets?.ids.first == ".cover" || (workspace.sheets?.rows.first?.pages).map { !$0.contains("–") } ?? false
        return await offMain(priority: .utility) { CoverPicture.jpeg(of: file, rightHalf: isSpread) }
    }
    private var coverPreview: URL? {
        guard !previews.hasChangesToDraw, let first = workspace.sheets?.ids.first, !workspace.preview(of: first).isDirty, canvas.document.sheets.first?.isReadable == true else { return nil }
        if let pass = previews.previewPass, !pass.completed.contains(0) || pass.incomplete.contains(0) { return nil }
        return previews.previewFile(0)
    }
}
