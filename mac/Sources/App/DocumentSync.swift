import AppKit
import ImageFlowAgentTools
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowOpenBook
import ImageFlowSync
import ImageFlowSyncConnection
import ImageFlowSyncSchedule
import ImageFlowSyncSetup
import Observation

/// The sync of a book that has a window: how it stands, what its menu and its status bar offer, and what a synced version waits for while the user is at work.
@MainActor @Observable
final class DocumentSync {
    let id: OpenBookID
    let app: AppSync
    private let session: BookSession
    private weak var document: BookDocument?
    private(set) var status: BookSyncStatus?
    /// Whether the book is one of those that sync on this Mac, as far as that was ever known.
    private(set) var syncs: Bool
    private var noted: (folder: URL, syncs: Bool)?
    private var following: Task<Void, Never>?
    /// The question that was dealt with, or is being.
    private var question: BookQuestion?
    private var hasToldOfDivergence = false
    private var isAsking = false
    private var hasAskedToConvert = false
    private var isToStart = false
    /// What the user decided about conflicts, until it is carried out.
    private let resolver: ConflictResolver
    /// The sheet that asks, and what was chosen in it last.
    private var conflicts: ConflictSheet?
    private var choices: ConflictChoices?
    /// While there is one, no synced version is put in place.
    private var work: OpenEdit?
    private var field = FieldHold()
    private var fieldTimer: Task<Void, Never>?
    private var typing: NSObjectProtocol?

    /// `opening`: what `AppSync.opening` gave.
    static func begin(_ app: AppSync, _ document: BookDocument, _ opening: SyncScheduler.Opening) async -> DocumentSync {
        let session = document.session, pictures = document.editing.pictures.map { pictures in
            pictures.forSync { [weak document] in await document?.book?.syncCover() }
        }
        let id = await app.scheduler.opened(opening, SyncableBook(session: session, pictures: pictures, templates: AppSync.compiledTemplates()))
        app.logger.names[id] = SyncLogger.bookID(in: await session.current.snapshot.folder)
        return DocumentSync(app, document, id, await session.current.snapshot.folder)
    }
    private init(_ app: AppSync, _ document: BookDocument, _ id: OpenBookID, _ folder: URL) {
        (self.app, session, self.document, self.id) = (app, document.session, document, id)
        resolver = ConflictResolver(app.scheduler, id)
        syncs = app.settings.syncedBooks.contains { $0.path == folder.path }
        if syncs { noted = (folder, true) }
        typing = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self] note in
            let editor = note.object as? NSTextView
            MainActor.assumeIsolated { if let editor { self?.typed(in: editor) } }
        }
        following = Task { [weak self] in
            for await status in await app.scheduler.statuses(of: id) { await self?.show(status) }
        }
    }

    // MARK: What is shown

    var words: SyncWords? { status.flatMap { SyncWords($0, syncs: syncs, place: app.place) } }
    var offers: SyncOffers { SyncOffers(app.place == nil ? nil : status) }

    private func show(_ next: BookSyncStatus) async {
        status = next
        if let syncs = SyncWords.syncs(next.state) { await note(syncs) }
        // A version that was put in place is there now, or was given up: what the user has begun meanwhile holds the next one back.
        lookAtWork()
        if case .diverged = next.state {
            if !hasToldOfDivergence { document?.book?.report("Sync paused: this book changed on two Macs. Edits are saved locally until you click “Changed on two Macs” to merge.") }
            hasToldOfDivergence = true
        } else { hasToldOfDivergence = false }
        lookAtConflicts(next)
        if case .question(let asked) = next.state { settle(asked) }
        if let notice = next.notice { tell(notice) }
        // Once by itself. After Not Now it waits for a click, or for the next opening of the book.
        if case .convertedElsewhere = next.state, !next.isSyncing, !hasAskedToConvert, await !session.isDeclined { convert() }
        await tellOfConversion()
        startIfItCan()
    }
    /// For the next launch, which syncs the books that are not open.
    private func note(_ syncs: Bool) async {
        let folder = await session.current.snapshot.folder
        self.syncs = syncs
        guard noted?.folder != folder || noted?.syncs != syncs else { return }
        // Tried again with the next status.
        do { try app.settings.note(folder, syncs: syncs, was: noted?.folder) } catch { return }
        noted = (folder, syncs)
    }
    /// Asks whether the book may be converted here, as another Mac has done, and then syncs what was edited on this one.
    private func convert() {
        guard let book = document?.book, let editing = document?.editing, !isAsking else { return }
        (isAsking, hasAskedToConvert) = (true, true)
        attempt { [self] in
            defer { isAsking = false }
            if try await BookEditing.$origin.withValue(book.observation, operation: { try await editing.convertForSync() }) { await app.scheduler.syncNow(id) }
        }
    }
    /// A version of another Mac has converted the book, now or while it was closed.
    private func tellOfConversion() async {
        guard let book = document?.book, await session.wasConvertedBySync else { return }
        book.report("This book was converted on another Mac. ImageFlow 1.1 can no longer open it.")
        try? await session.toldOfConversion()
    }
    private func tell(_ notice: SyncRecord.Abandoned) {
        guard !isAsking, document?.book != nil else { return }
        isAsking = true
        Task {
            _ = await ask(SyncQuestion(message: "The last sync of this book could not be finished.", detail: "It was given up when the book was opened, so the book may be partly updated. "
                + "ImageFlow goes on with the version that is synced. " + notice.error, buttons: ["OK"]))
            isAsking = false
            try? await app.scheduler.noticeWasShown(id)
        }
    }

    // MARK: What the user asks for

    /// What waits for a decision is decided first: a sync alone would find the same again.
    func syncNow() {
        if case .diverged(let divergence)? = status?.state { return decide(divergence) }
        if case .convertedElsewhere? = status?.state { return convert() }
        Task { await app.scheduler.syncNow(id) }
        app.templates.syncNow()
    }
    /// The status in the status bar.
    func click() {
        switch words?.click {
        case .sync?: syncNow()
        case .settings?: showSettings()
        case .question?:
            question = nil
            if case .question(let asked)? = status?.state { settle(asked, isAsked: true) }
        case .conflicts?: syncNow()
        case .conversion?: convert()
        case .deleted?, .elsewhere?: start()
        case .template?: tellOfTemplate()
        case Optional.none, SyncWords.Click.none?: break
        }
    }
    func showSettings() { (NSApp.delegate as? DocumentAppDelegate)?.showSyncSettings(nil) }

    /// A new book syncs from the start where sync is set up, as in the Electron app; not one whose template is still to be trusted, which would have to be asked first. Whose the storage is may
    /// not be known yet, or not while the Mac is offline: it then begins once that is.
    func startOnceItCan() {
        isToStart = true
        startIfItCan()
    }
    private func startIfItCan() {
        guard isToStart, let status else { return }
        guard app.setting != nil else { return isToStart = false }
        switch status.state {
        case .unavailable, .notYetKnown: return
        case .off(.neverStarted): Task { if await isTrusted() { start() } }
        default: break
        }
        isToStart = false
    }

    func start() {
        isToStart = false
        guard app.place != nil else { return showSettings() }
        attempt { [self] in
            let (place, storage) = try app.asked()
            // One with a history begins a new one, or none.
            var isAnew = true, wasDeleted = false
            switch status?.state {
            case .deleted?:
                switch await ask(.deletedElsewhere(name)) {
                case 0: return try await app.scheduler.turnOff(id, on: storage)
                case 1: wasDeleted = true
                default: return
                }
            case .off(.otherRemote)?, .off(.otherAccount)?: guard try await mayStartAnew(place, storage) else { return }
            default: isAnew = false
            }
            // Whoever gets a synced book trusts its template (docs/decisions/0012), so only one that the user trusts is sent.
            if await !isTrusted() {
                guard await ask(.trust(name)) == 0 else { return }
                try await session.trustTemplate([], hash: nil)
            }
            // Should it not be sent before the app ends, the next launch goes on.
            let syncedBefore = syncs
            await note(true)
            do {
                if isAnew { try await app.scheduler.startAnew(id, asAnotherBook: wasDeleted, on: storage) } else if case .off(.otherRemote) = try await app.scheduler.turnOn(id, on: storage).result,
                    try await mayStartAnew(place, storage) { try await app.scheduler.startAnew(id, asAnotherBook: false, on: storage) }
            } catch SyncScheduleError.changedMeanwhile {
                await note(syncedBefore)
                throw SyncScheduleError.changedMeanwhile
            }
        }
    }
    private func mayStartAnew(_ place: String, _ storage: SyncStorageID) async throws -> Bool {
        var otherAccount = false
        if case .off(.otherAccount)? = status?.state { otherAccount = true }
        // What only the storage before has does not come along.
        let missing = await SyncEngine.missingOriginals(of: session).count, former = missing > 0 ? await formerStorage() : nil
        let question = SyncQuestion.elsewhere(name, place, otherAccount: otherAccount, missing: missing > 0 ? .some(missing, canFetch: former != nil) : .none)
        switch question.buttons[await ask(question)] {
        case SyncQuestion.startHere: return true
        case SyncQuestion.dontSync: try await app.scheduler.turnOff(id, on: storage)
        case SyncQuestion.originalsFirst: try await fetchOriginals(from: former)
        default: break
        }
        return false
    }
    private func formerStorage() async -> SyncRemote? {
        guard let remoteID = try? await session.syncRecord().remoteID else { return nil }
        return await SyncConnection.remote(remoteID, among: app.settings.formerSync)
    }
    private func tellOfTemplate() {
        attempt { [self] in
            switch await ask(.templateMissing(name)) {
            case 0: await app.scheduler.syncNow(id)
            case 1: NSWorkspace.shared.activateFileViewerSelecting([await session.current.snapshot.folder])
            default: break
            }
        }
    }

    // MARK: Conflicts

    /// Asks what is to be kept. `isNew`: something else than what the user has decided already.
    private func decide(_ divergence: SyncDivergence, isNew: Bool = false) {
        guard conflicts == nil, !isAsking, let window = document?.book?.bookWindow, window.attachedSheet == nil else { return }
        let sheet = ConflictSheet(choices?.carried(to: divergence) ?? ConflictChoices(divergence), isNew: isNew, names: nil)
        conflicts = sheet
        Task {
            let names = await names(for: divergence)
            // The sheet may show later ones by now, with their names.
            if sheet.choices.divergence.id == divergence.id { sheet.state.names = names }
            // A decision that still waits is made anew. From here on no agent decides.
            guard await resolver.userChooses() else {
                conflicts = nil
                document?.book?.report("The conflicts of this book are just being resolved.")
                return
            }
            let answer = await sheet.ask(on: window)
            (conflicts, choices) = (nil, sheet.choices)
            guard let answer else { return await resolver.userChoseNothing() }
            took(await resolver.answer(answer, to: sheet.choices.divergence))
        }
    }
    /// As the window calls its sheets and assets, and the template its fields. What only the other version has goes by that one.
    private func names(for divergence: SyncDivergence) async -> ConflictNames? {
        guard let window = document?.book, let mine = try? await window.editing.queue.book().book else { return nil }
        let sheets = window.workspace.sheets.map { Dictionary($0.rows.map { ($0.id.text, $0.name) }, uniquingKeysWith: { first, _ in first }) }
        let sources = Dictionary((window.assets?.items ?? []).map { ($0.id.text, $0.name) }, uniquingKeysWith: { first, _ in first })
        return ConflictNames(mine, others: divergence.versions.reversed().map { ($0.project, $0.photos) }, titles: sheets ?? [:], sources: sources,
                             facts: [divergence.facts] + divergence.versions.reversed().map(\.facts))
    }
    private func lookAtConflicts(_ status: BookSyncStatus) {
        switch status.state {
        case .diverged(let divergence):
            guard let conflicts else { break }
            Task {
                let names = await names(for: divergence)
                // Not over a later one.
                if case .diverged(let now)? = self.status?.state, now.id == divergence.id { conflicts.show(divergence, names: names) }
            }
        case .notYetKnown, .failed, .waitingForNetwork, .waitingForUser, .remoteBehind, .signInNeeded, .storageFull: break
        // There is nothing to decide any more.
        default: conflicts?.dismiss()
        }
        goOnWithDecision()
    }
    private func goOnWithDecision() {
        Task {
            guard let (decision, by) = await resolver.goOnWithDecision(userIsDone: !isHoldingBack) else { return }
            switch by {
            case .user: took(decision.end)
            // The agent has its answer already, and the user is not asked anything on its account: the status says what is still to be decided.
            case .agent: tell(ofAgent: decision)
            }
        }
    }
    private func kept(_ copies: [URL]) -> String { copies.isEmpty ? "" : " Kept beside the book: " + copies.map(\.lastPathComponent).joined(separator: ", ") + "." }
    private func took(_ end: ConflictResolver.End) {
        guard let book = document?.book else { return }
        switch end {
        case .inSync(let copies):
            choices = nil
            book.report("The versions are merged and synced." + kept(copies))
        case .asks(let divergence, let copies):
            if !copies.isEmpty { book.report(kept(copies).trimmingCharacters(in: .whitespaces)) }
            decide(divergence, isNew: true)
        case .waitsForUser: book.report("Your choice for the conflicts is carried out once you have finished what is open in this window.")
        case .waitsForStorage(let why): book.report("Your choice for the conflicts is carried out once the book can sync again. " + why)
        case .tookIn(let copies, let why):
            choices = nil
            book.report("Your choice is in the book. It is sent once the book can sync again. " + why + kept(copies))
        case .failed(let error): document?.present(error)
        case .over: break
        }
    }

    private func tell(ofAgent decision: ConflictResolver.Decision) { if let words = decision.words { document?.book?.report(words) } }

    /// For the tools of agents. They decide with the same `resolver`, so never at the same time as the user.
    @ObservationIgnored private(set) lazy var forAgents = BookSyncAccess(app.scheduler, id, resolver) { @MainActor [weak self] in
        BookSyncAccess.Facts(place: self?.app.place, syncs: self?.syncs ?? false, isAutomatic: self?.app.settings.syncAutomatically ?? false)
    } tookIn: { @MainActor [weak self] in self?.tell(ofAgent: $0) }

    func stop() {
        guard app.place != nil else { return }
        attempt { [self] in
            let (place, storage) = try app.asked()
            guard await ask(.stop(name, place)) == 0 else { return }
            try await app.scheduler.turnOff(id, on: storage)
        }
    }
    /// The user trusts the template no longer, and was told of this. It needs no storage: there may be none now, and one later.
    func endHere() async throws {
        try await app.scheduler.endHere(id)
        if syncs { await note(false) }
    }
    func downloadOriginals() { attempt { [self] in try await fetchOriginals() } }
    private func fetchOriginals(from other: SyncRemote? = nil) async throws {
        let fetched = if let other { try await app.scheduler.fetchMissingOriginals(id, from: other) } else { try await app.scheduler.fetchOriginals(id) }
        let words = fetched.placed.isEmpty && fetched.notArrived.isEmpty ? "All originals are on this Mac." : "Originals downloaded: \(fetched.placed.count)"
                + (fetched.notArrived.isEmpty ? "." : ". Not in the sync storage yet: \(fetched.notArrived.count).")
        document?.book?.report(words)
    }
    func cancelOriginals() { Task { await app.scheduler.cancelOriginals(id) } }
    private func attempt(_ body: @escaping () async throws -> Void) {
        Task {
            do { try await body() } catch is CancellationError {} catch {
                // Nobody waits for the answer of a book whose window is gone.
                if document?.book != nil { document?.present(error) }
            }
        }
    }
    private var name: String { document?.displayName ?? "" }
    private func isTrusted() async -> Bool { TemplateTrust(await session.approvals).isTrusted }

    /// The number of the button. The last one for a sheet that was taken down, and in a book whose window is gone.
    private func ask(_ question: SyncQuestion) async -> Int { await question.ask(on: document?.book?.bookWindow) }

    // MARK: Which book this is

    /// A book that this Mac never saw is asked about only if the storage has it: else nobody could mean another one. The other questions wait for a click.
    private func settle(_ asked: BookQuestion, isAsked: Bool = false) {
        guard question != asked, isAsked || asked.kind == .unseen else { return }
        question = asked
        Task {
            do {
                if asked.kind == .unseen, try await !app.scheduler.isKnown(asked.id) { return try await answer(.same) }
                switch await ask(SyncQuestion(message: "Is “\(name)” the book that ImageFlow knows?", detail: Self.explanation(asked.kind), buttons: ["Same Book", "Separate Copy", "Not Now"])) {
                case 0: try await answer(.same)
                case 1: try await answer(.separate)
                default: break
                }
            } catch {
                // The storage could not be asked: again with the next look at the book.
                question = nil
                if isAsked { document?.present(error) }
            }
        }
    }
    private func answer(_ answer: BookAnswer) async throws {
        try await session.answer(answer)
        await app.scheduler.questionAnswered(id)
    }
    private static func explanation(_ kind: BookQuestion.Kind) -> String {
        let choice = "The same book keeps its history and its sync. A separate copy becomes a book of its own."
        switch kind {
        case .unseen: return "The sync storage has a book like this one, which was not open on this Mac before. " + choice
        case .moved(let place, _): return "The book was last seen at \(place?.path ?? "another place"), which cannot be found now. " + choice
        case .restored: return "The book was here before and is gone, and this folder holds something else, such as a backup of it. " + choice
        case .displaced(let other): return "While this folder was gone, the one at \(other.path) took its place. " + choice
        case .otherID: return "This folder was another book when it was last open. " + choice
        }
    }

    // MARK: While the user is at work

    /// Holds back synced versions while something is open in the window that is not in the book yet. Called where such work begins and ends: the page (`editorWorkStateDidChange`), a drag
    /// (`isDraggingInList`), an export (`exportingChanged`), a field (`lookAtField`), and a window that goes. And, for the case that it could not hold back at once, after whatever a version is put in
    /// place with: the state of the sync (`show`), the book's own (`BookDocument.show`), its change and its drawing (`sheetsChange`, `show(_:)` of the window).
    func lookAtWork() {
        guard document?.isUserAtWork == true || field.holds(at: Self.now) else {
            guard work != nil else { return }
            work?.end()
            work = nil
            app.userFinished(id)
            return goOnWithDecision()
        }
        // It throws while a version is just being put in place. What was begun then meets the new book, by its own stale rule, and the next look holds back the next one.
        if work == nil { work = try? session.beginEdit() }
    }
    var isHoldingBack: Bool { work != nil }
    /// The same, and returns when it does: a version that is just being put in place is waited for, though not for ever.
    func holdBack() async {
        let end = Self.now + 10
        lookAtWork()
        while work == nil, document?.isUserAtWork == true, Self.now < end {
            try? await Task.sleep(for: .milliseconds(50))
            lookAtWork()
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Another view of the window has the focus, or none.
    func focusChanged() {
        if let editor = document?.book?.bookWindow.firstResponder as? NSTextView, editor.isEditable { field.began(with: editor.string, at: Self.now) } else { field.ended() }
        lookAtField()
    }
    private func typed(in editor: NSTextView) {
        guard let window = editor.window, document?.books.contains(where: { $0.bookWindow === window }) == true, window.firstResponder === editor else { return }
        field.typed(editor.string, at: Self.now)
        lookAtField()
    }
    private func lookAtField() {
        fieldTimer?.cancel()
        fieldTimer = field.end.map { end in
            Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, end - Self.now) + 0.05)) } catch { return }
                self?.lookAtWork()
            }
        }
        lookAtWork()
    }

    func agentFinished() { app.agentFinished(id) }

    // MARK: Closing

    /// True when that took its time.
    func willClose() async -> Bool { await app.scheduler.willClose(id) }
    func closeWasCancelled() async { await app.scheduler.closeWasCancelled(id) }
    /// The session is closed.
    func closed() async {
        following?.cancel()
        fieldTimer?.cancel()
        if let typing { NotificationCenter.default.removeObserver(typing) }
        work?.end()
        work = nil
        await app.scheduler.closed(id)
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
