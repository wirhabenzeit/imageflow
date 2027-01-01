import AppKit
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowLibrary
import ImageFlowPictures
import ImageFlowSync
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI
import UniformTypeIdentifiers

/// The commands of a book as a whole. AppKit's own for some of them stay refused (`DocumentCommands.refused`): they would copy or replace the folder behind the session's back.
extension BookDocument {
    /// nil for a command that is not one of these.
    func offersBookCommand(_ action: Selector?) -> Bool? {
        switch action {
        case #selector(duplicateBook(_:)): return book != nil && !isDuplicating
        case #selector(revertToOpened(_:)): return book != nil && !session.isReadOnly
        case #selector(revertToDisk(_:)): return book != nil && !session.isReadOnly && (hasUnsavedEdits || isInConflict)
        case #selector(showBookInFinder(_:)): return fileURL != nil
        case #selector(stopTrustingTemplate(_:)): return book != nil && !session.isReadOnly
        case #selector(convertBook(_:)): return book != nil && !session.isReadOnly && isLegacy
        case #selector(NSDocument.save(_:)) where session.isReadOnly: return false
        default: return nil
        }
    }
    private var isInConflict: Bool { if case .unresolvedConflict? = problem { true } else { false } }
    private var window: NSWindow? { book?.bookWindow }
    func attempt(_ body: @escaping @MainActor () async throws -> Void) {
        Task { do { try await body() } catch is CancellationError {} catch { if book != nil { present(error) } } }
    }

    /// `settle`, with what is typed in the windows of texts. Throws if one of them is not saved.
    private func settleWithTexts() async throws -> Bool {
        for book in books { try await book.textEditors.settle(nil, holds: false) }
        return await settle()
    }

    @objc func showBookInFinder(_ sender: Any?) { if let fileURL { Outside.show(fileURL) } }

    // MARK: The title

    /// What the book is called: by its title, or by its file if it has none.
    var shownTitle: String { BookTitle.shown(title, file: fileStem) }
    var fileStem: String { fileURL?.deletingPathExtension().lastPathComponent ?? "" }
    func retitle(_ title: String) { editing.begin { [editing] in await editing.retitle(title) } }

    // MARK: Revert

    @objc func revertToOpened(_ sender: Any?) {
        attempt { [self] in
            guard await SyncQuestion.revertToOpened.ask(on: window) == 0, try await settleWithTexts() else { return }
            if isInConflict { return askForVersion() }
            if try await session.revert(to: .opened) == nil { book?.report("The book is as it was when it was opened.") } else { book?.report("Restored the book as it was opened.") }
        }
    }
    /// What has not been saved yet goes, or the choice is made between it and what another program has written.
    @objc func revertToDisk(_ sender: Any?) {
        if isInConflict { return askForVersion() }
        attempt { [self] in
            guard try await settleWithTexts() else { return }
            if try await session.revert(to: .saved) == nil { book?.report("The book is as it is on the disk.") } else { book?.report("Loaded the version on the disk.") }
        }
    }

    /// Another program has changed the book beside unsaved edits, and nothing is saved until one version is chosen.
    func askForVersion() {
        guard versionQuestion == nil, let window else { return }
        versionQuestion = Task {
            defer { (versionQuestion, versionAlert) = (nil, nil) }
            do {
                let kept = try await session.settleOutsideChange { @MainActor [self] change in
                    guard book != nil, !Task.isCancelled else { return nil }
                    askedAbout = change.id
                    let question = SyncQuestion.versions(shownTitle, change), alert = question.alert
                    versionAlert = alert
                    switch SyncQuestion.VersionAnswer(await question.ask(on: window, with: alert), of: change) {
                    case .mine: return .mine
                    case .outside: return .outside
                    case .later: return nil
                    }
                }
                if let kept { book?.report(kept == .mine ? "Kept your version." : "Loaded the version on the disk.") }
            } catch { if book != nil { present(error) } }
        }
    }
    /// A file that cannot be read may only be half written: nobody is asked about one that can be read a moment later.
    func conflictBegan(_ change: OutsideChange) {
        attempt { [self] in
            if change.problem != nil { try await Task.sleep(for: .seconds(3)) }
            // What is asked now is about the version before, unless it was asked again.
            await versionQuestion?.value
            if askedAbout != change.id, await session.current.outsideChange?.id == change.id, closing == nil { askForVersion() }
        }
    }

    // MARK: Conversion

    /// Asks what the first edit of a book in a format of ImageFlow 1.1 asks, also again after Don’t Edit.
    @objc func convertBook(_ sender: Any?) {
        guard let book else { return }
        attempt { [self] in
            guard await settle() else { return }
            if let words = try await BookEditing.$origin.withValue(book.observation, operation: { try await editing.convertBook() }) { book.report(words) }
        }
    }

    // MARK: Trust

    @objc func stopTrustingTemplate(_ sender: Any?) {
        attempt { [self] in
            guard TemplateTrust(await session.approvals).isTrusted else { _ = await SyncQuestion.notTrusted.ask(on: window); return }
            let syncs = sync?.syncs == true
            guard await SyncQuestion.stopTrusting(syncs: syncs).ask(on: window) == 0 else { return }
            try await editing.sites.stopTrusting()
            for book in books { book.jobs.sitesWithdrawn() }
            // An untrusted book never syncs (docs/decisions/0012). Whatever becomes of that, the trust is gone.
            try await sync?.endHere()
            book?.report("This book’s template is not trusted any more.")
        }
    }

    // MARK: Duplicate

    /// Checks choose the place, and whether all files go with it, without the panel.
    static var placeOfDuplicate: (url: URL, includesFiles: Bool)?

    @objc func duplicateBook(_ sender: Any?) {
        guard !isDuplicating else { return }
        isDuplicating = true
        attempt { [self] in
            defer { isDuplicating = false }
            guard try await settleWithTexts(), let window, let copy = try await makeDuplicate(window) else { return }
            let documents = NSDocumentController.shared
            documents.openDocument(withContentsOf: copy, display: true) { document, _, error in
                if let error { documents.presentError(error) } else { (document as? BookDocument)?.syncFromTheStart() }
            }
        }
    }

    private func makeDuplicate(_ window: NSWindow) async throws -> URL? {
        let shown = await session.current.snapshot
        let links = try await offMain { try CopiedManifests.elsewhere(project: shown.project, photos: shown.photos) }
        let options = DuplicateOptions(hasLinks: !links.isEmpty, syncsToCloud: sync?.app.setting == .iCloud && sync?.syncs == true)
        guard let place = await placeForDuplicate(options, window) else { return nil }
        guard !FileManager.default.fileExists(atPath: place.path) else { throw FreePlace.Taken(name: place.lastPathComponent) }
        let title = place.deletingPathExtension().lastPathComponent, includesAll = options.includesFiles && !links.isEmpty
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("imageflow-duplicate-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = WorkState("Duplicating “\(shownTitle)”…"), session = session, pictures = editing.pictures
        let work = Task { () -> URL in
            var originals: [DuplicatedBook.Original]?
            if includesAll {
                guard let pictures else { throw CocoaError(.featureUnsupported) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                originals = try await pictures.collect(into: folder, in: shown.folder) { done, total in
                    Task { @MainActor in (state.detail, state.done) = ("Original \(min(done + 1, total)) of \(total)", total > 0 ? Double(done) / Double(total) : nil) }
                }.map(DuplicatedBook.Original.init)
            }
            try Task.checkCancellation()
            // From here on it is written whole or not at all, which takes a moment.
            (state.canCancel, state.detail, state.done) = (false, "Copying…", nil)
            let found = originals
            try await session.copy(to: place) { try DuplicatedBook.changes(to: $0, title: title, originals: found) }
            return place
        }
        state.onCancel = { work.cancel() }
        let sheet = WorkSheet(state, on: window)
        defer { sheet.end() }
        return try await work.value
    }

    private func placeForDuplicate(_ options: DuplicateOptions, _ window: NSWindow) async -> URL? {
        if BookJobs.automated {
            options.includesFiles = Self.placeOfDuplicate?.includesFiles ?? true
            return Self.placeOfDuplicate?.url
        }
        let panel = NSSavePanel()
        (panel.title, panel.prompt, panel.nameFieldStringValue) = ("Duplicate Book", "Duplicate", BookDownload.name(for: DuplicatedBook.title(of: shownTitle)))
        if let type = UTType(Self.type) { panel.allowedContentTypes = [type] }
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.delegate = FreePlace.shared
        if options.hasLinks || options.syncsToCloud {
            let view = NSHostingView(rootView: DuplicateOptionsView(options: options))
            view.frame.size = view.fittingSize
            panel.accessoryView = view
        }
        let response = await withCheckedContinuation { answer in panel.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        return response == .OK ? panel.url : nil
    }
}

extension DuplicatedBook.Original {
    init(_ found: CollectedOriginal) {
        let kind: CollectedSource.Kind = switch found.kind { case .photo: .photo; case .markdown: .text; case .file: .file }
        self.init(CollectedSource(kind, id: found.id, path: found.path, title: found.title, caption: found.caption), file: found.file, contents: found.contents)
    }
}

extension BookEditing {
    @discardableResult
    func retitle(_ title: String) async -> Bool {
        await edit([EditOperation(Record(JObject([("op", .string("set_title")), ("title", .string(title))])))], basedOn: nil, ifStale: .apply)
    }
}

/// Says that something is being done, on a sheet; not for what is over at once.
@MainActor
final class WorkSheet {
    private let sheet: SheetHost<Void>
    private var isOver = false
    init(_ state: WorkState, on window: NSWindow) {
        sheet = SheetHost(WorkSheetView(state: state), state: state, dismissed: ())
        Task { [weak window] in
            try? await Task.sleep(for: .milliseconds(500))
            if !isOver, let window { await sheet.ask(on: window) }
        }
    }
    func end() {
        isOver = true
        sheet.dismiss()
    }
}
