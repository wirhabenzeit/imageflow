import AppKit
import ImageFlowBookCore
import ImageFlowEditing

/// When the document service ends by itself, the window starts another, opens the same book in it and carries on in the
/// same window, losing as little as possible and saying what it did lose (README: "When the document service stops").
///
///     running ──service ends──▶ reconnecting ──book open again──▶ running      (a notice says what a crash cost)
///        ▲                        │  ▲  service ends again, or the reopen fails
///        └────── Try Again ───── stopped ◀──────────┘  (3 deaths within a minute, or the reopen is refused)
///
/// While it reconnects the window takes no edits (`acceptsEdits`), the editor page is gone (its text is read out first),
/// and the sidebar, canvas and previews stay as they were. What the reopened book holds replaces them like a change
/// from outside does (`bookChanged`).
extension BookWindowController {
    /// Whether the window takes an edit: the service is up with the book open, and nothing is starting over.
    var acceptsEdits: Bool { coordinator.acceptsEdits && supervisor.phase == .running }

    // MARK: - Where the service ended

    /// The service ended by itself. The requests it held have already failed (`ServiceChannel.fail`), each one telling
    /// its caller; this decides what the window does now.
    func serviceEnded(message: String) {
        // What the user was typing into an Inspector field is read before anything can move the focus, which would
        // commit it into a window that takes no edit.
        if let typed = inspector.uncommittedLoss(in: window.firstResponder), !lostRequests.contains(typed) {
            lostRequests.append(typed)
        }
        if !waitingNoted { noteWaitingEdits(whileSending: nil) }
        waitingNoted = false
        removeSessionCookie()
        jobs.serviceStopped()
        editing?.follower.stop()
        // One that ends while it is being replaced, or after that, is a crash again.
        let isReplaced = isFollowingMove && supervisor.isReconnecting && service.isRunning
        if !isReplaced { isFollowingMove = false }
        let decision = isReplaced ? .restart : supervisor.died(at: ProcessInfo.processInfo.systemUptime, closing: coordinator.isClosing)
        let restarting = decision == .restart
        // The window already gave up (the reopen was refused, say): the service going away is no news, and the reason
        // on the banner stays.
        if decision == .ignore, supervisor.stoppedReason != nil {
            coordinator.reconnectAbandoned()
            return
        }
        let effects = coordinator.serviceStopped(
            message: restarting ? reconnecting : message,
            sidebarBusy: sidebar.busy, layoutBusy: inspector.busy, restarting: restarting)
        if !effects.isEmpty {
            previewTask?.cancel()
            captureTask?.cancel()
            closeLayoutPreviewRenderer()
            // With no restart ahead the editor stays hidden; with one it is taken down once its text has been read.
            if decision == .ignore { hideEditor() }
        }
        abandonBookChanges(message)
        perform(effects)
        switch decision {
        case .ignore:
            break
        case .restart:
            if !isReplaced { banner.show(.reconnecting(reconnecting)) }
            startRestart()
        case .stop(let reason):
            giveUp(reason)
        }
    }

    /// What a request that goes out now would lose if the service ended, as the reopened book can be compared with it.
    func lossIfLost<R: ServiceRequest>(_ operation: DocumentCoordinator.Operation, sheet: Int, _ request: R)
        -> LostRequest<ParameterValue>? {
        switch operation {
        case .open, .exportCommand:
            return nil
        case .finish:
            // Every change of sheet saves the live one, whether or not anything was edited: what was open in the editor
            // says whether anything is at stake (`takeDownEditor`).
            return nil
        case .sidebar:
            return .other("your last change to the spreads")
        case .layouts:
            return .other("the layout change")
        case .inspector:
            if let set = request as? SetParameterRequest, let ids = sidebar.state?.ids, ids.indices.contains(set.sheet) {
                let scope = set.scope ?? "spread", target = InspectorController.address(scope: scope, key: set.key, spread: ids[set.sheet], page: set.page)
                var text: String?
                if case .string(let typed) = set.value { text = typed }
                return .parameter(spread: ids[set.sheet], page: set.page, key: set.key, scope: scope,
                                  old: inspector.currentValue(target).flatMap(ParameterValue.init), new: set.value, text: text,
                                  sent: true, label: inspector.parameterInspector.state.field(target.editPath)?.label ?? set.key)
            }
            return .other("your last change in the Inspector")
        case .importCommand:
            return .other("the import")
        case .source:
            return .other("the last change to the book’s files")
        }
    }

    // MARK: - Starting over

    private var reconnecting: String { isFollowingMove ? "Opening the book at its new place…" : "The document service stopped. Reconnecting…" }

    func startRestart() {
        restartTask?.cancel()
        report(reconnecting)
        restartTask = Task { @MainActor [weak self] in await self?.restart() }
    }

    private func restart() async {
        let generation = serviceGeneration
        await takeDownEditor()
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return }
        let old = service
        old.stop()
        // The old service's writer lock goes with its process; the new one recovers a lock a dead process left, but a
        // live one must not still be writing.
        await old.waitForExit()
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return }
        try? await Task.sleep(for: .milliseconds(100))
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return }
        launchService()
        greetService(restarting: true)
    }

    /// A new service, with new hidden pages of its own (the old ones were closed with it) and the same arguments, so it
    /// opens the same book. A start that fails is a failed reopen.
    func launchService() {
        let next = DocumentService(node: launch.node, script: launch.service, directory: launch.work, copyOf: launch.copyOf, follows: editing != nil, sites: editing?.sites.reachable,
                                   pages: (engine as? HiddenPageProviding)?.makeHiddenPages(), photos: PhotosLibraries.shared)
        service = next
        attach(next)
        do { try next.start() } catch { restartFailed(error.localizedDescription) }
    }

    /// Lets the window hear a service, until a newer one replaces it.
    func attach(_ next: DocumentService) {
        serviceGeneration += 1
        let generation = serviceGeneration
        // A question the earlier service asked goes with it: the new one asks again, as the book opens.
        // Of a book that the app edits itself the app asks (`BookSites`), whatever becomes of its service.
        if editing == nil {
            trustQuestion.dismiss()
            next.onTrustQuestion = { [weak self] origins in
                guard let self, self.serviceGeneration == generation, !self.coordinator.isClosing else { return false }
                return await self.trustQuestion.ask(origins, in: self.window)
            }
        }
        next.onEvent = { [weak self] event in
            guard let self, self.serviceGeneration == generation else { return }
            self.receive(event)
        }
        next.onStop = { [weak self] message in
            guard let self, self.serviceGeneration == generation else { return }
            self.serviceStopped(message)
        }
    }

    /// The new service could not open the book (a lock that is stuck, a book that no longer loads): no loop. The reason
    /// is the service's own.
    func restartFailed(_ message: String) {
        guard supervisor.reopenFailed(message) else { return }
        coordinator.reconnectAbandoned()
        report(message)
        banner.show(.stopped("The book could not be opened again. \(message)", detail: keptLines(), copy: copyableText()))
    }

    /// No more attempts: the window stays as it is, the editor taken down so nothing can be typed into it.
    private func giveUp(_ reason: String) {
        coordinator.reconnectAbandoned()
        report(reason)
        banner.show(.stopped(reason, detail: keptLines(), copy: copyableText()))
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            await self?.takeDownEditor()
            guard let self, !Task.isCancelled else { return }
            if case .stopped(let reason) = self.supervisor.phase {
                self.banner.show(.stopped(reason, detail: self.keptLines(), copy: self.copyableText()))
            }
        }
    }

    /// "Try Again": a fresh start, as if the service had just ended.
    func tryAgain() {
        guard supervisor.retry() else { return }
        coordinator.reconnectResumed()
        banner.show(.reconnecting("Reconnecting to the document service…"))
        startRestart()
    }

    /// What the window kept or lost that the banner says while it waits for a decision.
    private func keptLines() -> [String] {
        var lines = restartNotes
        lines += lostRequests.map(\.notice)
        if let rescued {
            lines.append(offersDrafts
                ? "Your unsaved text in “\(rescued.label)” is kept. It is offered again when the book is open and you open that field."
                : "Your unsaved text in “\(rescued.label)” is shown here, because a temporary copy cannot offer it again: "
                    + InlineDraft.shown(rescued.draft.text))
        }
        return lines
    }

    /// The whole of every text the window holds that no field can offer, for the banner's Copy Text.
    private func copyableText() -> String? {
        var texts: [String] = []
        for lost in lostRequests {
            if case .parameter(_, _, _, _, _, .string(let typed), _, false, _) = lost { texts.append(typed) }
        }
        if let rescued, !offersDrafts { texts.append(rescued.draft.text) }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }

    /// A line the notice after the restart carries, once.
    func noteForRestart(_ line: String) {
        if !restartNotes.contains(line) { restartNotes.append(line) }
    }

    /// Whether a field of the reopened book can offer a text that was kept for it: backups belong to the book's place,
    /// which a temporary copy (no `--edit`) does not keep from one service to the next.
    private var offersDrafts: Bool { editing.map { !$0.isCopy } ?? (jobs.info?.editsInPlace == true) }

    // MARK: - The editor page

    /// Reads what is typed in the editor page, which outlives the service, then takes the page down: the window then has
    /// no editor to type into, and the next sheet opens a new one at the new service's address.
    func takeDownEditor() async {
        guard let browser else { return }
        setEditorVisible(browser, false)
        applyEditBar()
        queuedClick = nil
        window.makeFirstResponder(canvas)
        // One script rather than requests of the channel: it reads both at one moment, and has to work on a page that is
        // about to go and may not have connected.
        let reply = await evaluate(browser, Self.readEditorScript, within: 3)
        stopEditBar()
        closePageChannel()
        engine.closeEditorView(browser)
        editorContainer?.removeFromSuperview()
        if self.browser === browser {
            self.browser = nil
            editorContainer = nil
        }
        let readable = absorb(reply, seeded: draftsSeeded == ObjectIdentifier(browser))
        draftsSeeded = nil
        // A save was out when the service ended and the page cannot say whether anything was open in it: the user checks.
        if let sheet = finishLostSheet, !readable {
            noteForRestart("The document service stopped while spread \(sheet + 1) was being saved. "
                + "Please check that your last changes there are in the book.")
        }
        finishLostSheet = nil
    }

    private static let readEditorScript = """
    (() => { try { return JSON.stringify({ bar: window.__imageflowEditBar ? window.__imageflowEditBar.getState() : null, \
    drafts: localStorage.getItem('\(InlineDraftStore.storageKey)') }); } catch (error) { return ''; } })()
    """

    private struct EditorSnapshot: Decodable {
        var bar: EditBarState?
        var drafts: String?
    }

    /// The page's backups, and the text of an editor that was open, into the store and the notice.
    @discardableResult
    private func absorb(_ reply: String?, seeded: Bool) -> Bool {
        guard let reply, let data = reply.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(EditorSnapshot.self, from: data) else { return false }
        // The page's copy knows what it saved and forgot, but only once it holds ours.
        if seeded { drafts.mirror(pageJSON: snapshot.drafts) }
        if let bar = snapshot.bar, bar.kind == .crop {
            noteForRestart("The crop editor was open: anything you changed in it was not saved.")
        }
        if let bar = snapshot.bar, bar.kind == .text, let typed = bar.draft, typed.text != typed.before,
           let field = DraftField(backup: typed.field) {
            let draft = InlineDraft(session: typed.session, text: typed.text, before: typed.before,
                                    at: (Date().timeIntervalSince1970 * 1000).rounded())
            drafts.record(field: typed.field, draft)
            rescued = RescuedText(field: field, draft: draft, label: bar.label)
        }
        drafts.save(to: draftsURL)
        return true
    }

    /// An evaluation that gives up after `seconds`: a page that hangs must not hold the window.
    func evaluate(_ view: NSView, _ script: String, within seconds: Double) async -> String? {
        let job = HiddenPageJob<String?>()
        let engine = engine
        Task { @MainActor in job.settle(try? await engine.evaluate(view, script)) }
        return await job.value(within: .seconds(seconds), cancelled: nil)
    }

    // MARK: - Drafts the page keeps

    /// This book's file of backups, named by the key the editor page files the book's drafts under (the service says it
    /// when the book opens), so a renamed or moved book keeps its drafts and another book at its old place never gets
    /// them. A temporary copy's file lives in its work folder; tests keep theirs there too (`InlineDraftStore.folder`).
    var draftsURL: URL {
        let environment = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The service takes IMAGEFLOW_EDIT only with its launch marker (mac/run.mjs --edit).
        let edit = environment["IMAGEFLOW_EDIT_LAUNCH"] == "1" ? environment["IMAGEFLOW_EDIT"] : nil
        let inPlace = editing.map { !$0.isCopy } ?? jobs.info?.editsInPlace ?? (edit?.isEmpty == false)
        let folder = InlineDraftStore.folder(environment: environment, work: launch.work, support: support,
                                             bundleIdentifier: Bundle.main.bundleIdentifier, inPlace: inPlace)
        return InlineDraftStore.file(in: folder, bookKey: bookDraftKey ?? edit ?? launch.work.path)
    }

    /// The book is open: its backups are the ones of its file, and files nothing was saved to for a month go.
    func loadDrafts(for book: OpenedBook) {
        bookDraftKey = book.info?.draftKey
        InlineDraftStore.removeExpired(in: draftsURL.deletingLastPathComponent())
        drafts = InlineDraftStore.load(from: draftsURL)
    }

    /// Puts the app's backups into a new editor page before any field can open, which is what makes an earlier run's (or
    /// the dead service's) unsaved text offered by the page's own recovery. `proceed` runs once the page holds them: at
    /// once when it already does (or there is nothing to give it), otherwise when the page has answered.
    func whenDraftsSeeded(_ proceed: @escaping @MainActor () -> Void) {
        guard let browser, draftsSeeded != ObjectIdentifier(browser) else { return proceed() }
        let id = ObjectIdentifier(browser)
        guard !drafts.isEmpty else {
            draftsSeeded = id
            return proceed()
        }
        guard let page else { return proceed() }
        page.send(PageAsksAddDrafts(json: drafts.json), timeout: .seconds(5)) { [weak self] result in
            guard let self, self.browser === browser else { return }
            if case .success(let reply) = result, reply.ok { self.draftsSeeded = id }
            proceed()
        }
    }

    /// Copies the page's backups out after its editor changed them: typing, saving (which forgets them) or closing.
    /// The changes of one moment are copied together: every keystroke is one.
    func mirrorDrafts() {
        guard !draftMirrorDue else { return }
        draftMirrorDue = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.draftMirrorDue = false
            await self.mirrorDraftsNow()
        }
    }

    /// Reads run one after the other, so the answer of an earlier one is never dropped for a later one's: the last
    /// read to finish is the newest, and a caller that awaits this returns when its own read has been taken in.
    func mirrorDraftsNow() async {
        let previous = draftMirror
        let read = Task { @MainActor [weak self] in
            await previous?.value
            await self?.readDrafts()
        }
        draftMirror = read
        await read.value
    }

    private func readDrafts() async {
        guard let browser, let page, draftsSeeded == ObjectIdentifier(browser),
              let reply = try? await page.request(PageAsksReadDrafts(), timeout: .seconds(3)) else { return }
        // Only for the page that was read: it may have been taken down meanwhile.
        guard self.browser === browser else { return }
        var next = drafts
        next.mirror(pageJSON: reply.json)
        guard next != drafts else { return }
        drafts = next
        next.save(to: draftsURL)
    }

    // MARK: - The book is open again

    /// The new service opened the book: the window is rebuilt from what it says, what the dead service may have lost is
    /// looked for in it, and the selected sheet opens again.
    func reopened(_ book: OpenedBook, _ sheets: ShownSheets? = nil) {
        guard supervisor.isReconnecting else { return }
        let generation = serviceGeneration
        base = URL(string: book.url)
        cookieName = book.cookieName
        bookDraftKey = book.info?.draftKey ?? bookDraftKey
        coordinator.serviceReady()
        // The sheets, as after a change from outside: the book may hold a save the dead service had begun.
        if editing != nil { showAgain(sheets) } else {
            bookChanged(BookChanged(revision: book.revision, previews: book.previews, sidebar: book.sidebar,
                                    history: book.history, assets: book.assets, info: book.info))
        }
        if !isFollowingMove { banner.show(.reconnecting("Reconnected. Checking what the last moments changed…")) }
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in await self?.settleAfterRestart(generation) }
    }

    private func settleAfterRestart(_ generation: Int) async {
        // Where the app has the book, a service that ends takes nothing of it along.
        var notes = isFollowingMove ? [] : [editing == nil ? "The document service stopped and was restarted. This book is open again; its Undo history is gone."
            : "The document service stopped and was restarted. No change of the book was lost."]
        if editing == nil, jobs.info?.editsInPlace != true {
            notes.append("This is a temporary copy, so it started again from the starter book.")
        }
        notes += restartNotes
        // What was lost stays on the window until the notice is made: another end of the service in between starts
        // over with it.
        let losses = lostRequests, rescued = rescued
        unplacedTexts = []
        for lost in losses { notes += await reconcile(lost, generation) }
        if let rescued { notes += await settle(rescued, generation) }
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return }
        lostRequests = []
        self.rescued = nil
        restartNotes = []
        supervisor.opened()
        if !notes.isEmpty { banner.show(.notice(notes, copy: unplacedTexts.isEmpty ? nil : unplacedTexts.joined(separator: "\n\n"))) }
        report(isFollowingMove ? "Click a photo or text to edit" : "The document service was restarted.")
        isFollowingMove = false
        perform(coordinator.resumeAfterReconnect(sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
        refreshLayouts()
        refreshInspector()
    }

    /// A change the dead service may not have taken: compared with what the reopened book holds. Sent again only if the
    /// book still has the old value, and only if the sheet and the book are still as they were when it was read; a
    /// change that cannot be saved is told with the reason, and a text with it is kept (`keep`).
    private func reconcile(_ lost: LostRequest<ParameterValue>, _ generation: Int) async -> [String] {
        guard case .parameter(let spread, let page, let key, let scope, _, let new, _, _, let label) = lost else {
            if case .tell(let message) = lost.reconcile(with: .missing) { return [message] }
            return []
        }
        let name = label ?? key
        func unsaved(_ reason: String) -> [String] {
            guard case .string(let text) = new else { return [reason] }
            keep(text, spread: spread, page: page, scope: scope, key: key)
            return [reason + " Your text: " + InlineDraft.shown(text)]
        }
        guard let sheet = sidebar.state?.ids.firstIndex(of: spread) else {
            if case .tell(let message) = lost.reconcile(with: .missing) { return unsaved(message) }
            return unsaved(lost.notice)
        }
        let revision = currentRevision
        let held = await parameterValue(sheet: sheet, page: page, scope: scope, key: key)
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return [] }
        switch lost.reconcile(with: held.map { .value($0.value) } ?? .missing) {
        case .applied:
            return []
        case .tell(let message):
            return unsaved(message)
        case .resend:
            // The sheet number was read before the wait: the book and the sheet must be as they were.
            guard currentRevision == revision, sidebar.state?.ids.firstIndex(of: spread) == sheet else {
                return unsaved("Your change to “\(name)” was not saved, because the book changed in the meantime.")
            }
            do {
                try await setParameter(sheet: sheet, page: page, scope: scope, key: key, value: new, revision: revision, basis: held?.basis)
                return ["Your change to “\(name)” had not been saved. It is saved now."]
            } catch {
                return unsaved("Your change to “\(name)” was not saved: " + Self.reason(error))
            }
        }
    }

    private static func reason(_ error: Error) -> String {
        (error as? ServiceFailure)?.message ?? error.localizedDescription
    }

    /// A text that went into no field: its whole is a draft where a field of the book can offer it (the field's own draft
    /// UI, once its editor opens) and, in `unplacedTexts`, what the banner's Copy Text puts on the pasteboard.
    private func keep(_ text: String, spread: String, page: String?, scope: String, key: String) {
        if !unplacedTexts.contains(text) { unplacedTexts.append(text) }
        guard let bookDraftKey else { return }
        let field = DraftField.backup(book: bookDraftKey, spread: spread, page: page, key: scope == "document" ? "document." + key : key)
        drafts.record(field: field, InlineDraft(session: "restart-" + field, text: text, before: "",
                                                at: (Date().timeIntervalSince1970 * 1000).rounded()))
        drafts.save(to: draftsURL)
    }

    /// The text of an open inline editor: saved as a change of its field when the field is as it was, otherwise kept and
    /// offered by the page's recovery when the field opens (its store is put into the page, `whenDraftsSeeded`).
    private func settle(_ rescued: RescuedText, _ generation: Int) async -> [String] {
        let sheet = sidebar.state?.ids.firstIndex(of: rescued.field.spread)
        let revision = currentRevision
        var saved: String?, basis: ControlBasis?
        if let sheet, let parameter = rescued.field.parameter,
           let held = await parameterValue(sheet: sheet, page: rescued.field.page, scope: parameter.scope, key: parameter.key),
           case .string(let text) = held.value {
            (saved, basis) = (text, held.basis)
        }
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return [] }
        let text = rescued.draft.text
        // Where no field can offer it again (a temporary copy, a spread that is gone) the text is shown, whole on request.
        let shown: () -> [String] = {
            if !self.unplacedTexts.contains(text) { self.unplacedTexts.append(text) }
            return ["Your unsaved text in “\(rescued.label)” was not put back: " + InlineDraft.shown(text)]
        }
        let offered = ["Your unsaved text in “\(rescued.label)” was kept. It is offered when you open that field."]
        switch rescued.outcome(saved: saved) {
        case .alreadySaved:
            forget(rescued)
            return []
        case .apply:
            guard let sheet, let parameter = rescued.field.parameter else { return offersDrafts ? offered : shown() }
            guard currentRevision == revision, sidebar.state?.ids.firstIndex(of: rescued.field.spread) == sheet else {
                return offersDrafts ? offered : shown()
            }
            do {
                try await setParameter(sheet: sheet, page: rescued.field.page, scope: parameter.scope, key: parameter.key,
                                       value: .string(text), revision: revision, basis: basis)
                forget(rescued)
                return ["Your text in “\(rescued.label)” was saved."]
            } catch {
                return (offersDrafts ? offered : shown()) + ["The document service said: " + Self.reason(error)]
            }
        case .offer:
            return sheet != nil && offersDrafts ? offered : shown()
        }
    }

    private func forget(_ rescued: RescuedText) {
        drafts.forget(field: rescued.field.backup)
        drafts.save(to: draftsURL)
    }

    // MARK: - Asking the reopened book

    private func parameterValue(sheet: Int, page: String?, scope: String, key: String) async -> (value: ParameterValue, basis: ControlBasis)? {
        guard let reply = try? await request(GetInspectorRequest(sheet: sheet, page: page)) else { return nil }
        return reply.inspector.sections.lazy.flatMap(\.fields).first { $0.scope == scope && $0.key == key }.map { ($0.value, InspectorForm(reply.inspector).basis(reply.followed)) }
    }

    private func setParameter(sheet: Int, page: String?, scope: String, key: String, value: ParameterValue,
                              revision: String?, basis: ControlBasis?) async throws {
        if let editing {
            guard let ids = sidebar.state?.ids, ids.indices.contains(sheet),
                  await editing.edit([.setParameter(InspectorController.address(scope: scope, key: key, spread: ids[sheet], page: page), to: value.value)],
                                     basedOn: basis?.book, ifStale: InspectorController.rule(for: basis, scope: scope))
            else { throw ServiceFailure(message: status.stringValue) }
            return
        }
        let reply = try await request(SetParameterRequest(sheet: sheet, page: page, revision: revision, key: key,
                                                          value: value, scope: scope))
        let next = reply.sidebar
        guard next.ids.count == reply.previews.count, next.ids.count == canvas.document.sheets.count else {
            throw ServiceFailure(message: "The document service sent an inconsistent state.")
        }
        sidebar.accept(next)
        previewURLs = reply.previews
        currentRevision = reply.revision
        // Every sheet's artwork is redone anyway after a restart: this edit joins that pass.
        beginPreviewPass(reply.previews, first: requested, refreshing: Set(next.ids.indices))
    }

    private func request<R: ServiceRequest>(_ request: R) async throws -> R.Reply {
        try await withCheckedThrowingContinuation { continuation in
            ask(request) { continuation.resume(with: $0.mapError { $0 as Error }) }
        }
    }
}
