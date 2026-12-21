import AppKit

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
        let decision = supervisor.died(at: ProcessInfo.processInfo.systemUptime, closing: coordinator.isClosing)
        let restarting = decision == .restart
        // The window already gave up (the reopen was refused, say): the service going away is no news, and the reason
        // on the banner stays.
        if decision == .ignore, supervisor.stoppedReason != nil {
            coordinator.reconnectAbandoned()
            return
        }
        let effects = coordinator.serviceStopped(
            message: restarting ? "The document service stopped. Reconnecting…" : message,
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
            banner.show(.reconnecting("The document service stopped. Reconnecting…"))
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
            return .other("the save of spread \(sheet + 1)")
        case .sidebar:
            return .other("your last change to the spreads")
        case .layouts:
            return .other("the layout change")
        case .inspector:
            if let set = request as? SetParameterRequest, let ids = sidebar.state?.ids, ids.indices.contains(set.sheet) {
                let scope = set.scope ?? "spread"
                return .parameter(spread: ids[set.sheet], page: set.page, key: set.key, scope: scope,
                                  old: inspector.currentValue(scope: scope, key: set.key), new: set.value)
            }
            return .other("your last change in the Inspector")
        case .importCommand:
            return .other("the import")
        case .source:
            return .other("the last change to the book’s files")
        }
    }

    // MARK: - Starting over

    func startRestart() {
        restartTask?.cancel()
        report("The document service stopped. Reconnecting…")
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
        let next = DocumentService(node: launch.node, script: launch.service, directory: launch.work,
                                   pages: (engine as? HiddenPageProviding)?.makeHiddenPages())
        service = next
        attach(next)
        do { try next.start() } catch { restartFailed(error.localizedDescription) }
    }

    /// Lets the window hear a service, until a newer one replaces it.
    func attach(_ next: DocumentService) {
        serviceGeneration += 1
        let generation = serviceGeneration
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
        banner.show(.stopped("The book could not be opened again. \(message)", detail: keptLines()))
    }

    /// No more attempts: the window stays as it is, the editor taken down so nothing can be typed into it.
    private func giveUp(_ reason: String) {
        coordinator.reconnectAbandoned()
        report(reason)
        banner.show(.stopped(reason, detail: keptLines()))
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            await self?.takeDownEditor()
            guard let self, !Task.isCancelled else { return }
            if case .stopped(let reason) = self.supervisor.phase { self.banner.show(.stopped(reason, detail: self.keptLines())) }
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
                    + Self.shown(rescued.draft.text))
        }
        return lines
    }

    /// A line the notice after the restart carries, once.
    func noteForRestart(_ line: String) {
        if !restartNotes.contains(line) { restartNotes.append(line) }
    }

    /// Whether a field of the reopened book can offer a text that was kept for it: backups belong to the book's place,
    /// which a temporary copy (no `--edit`) does not keep from one service to the next.
    private var offersDrafts: Bool { jobs.info?.editsInPlace == true }

    private static func shown(_ text: String) -> String {
        "“" + (text.count > 300 ? String(text.prefix(300)) + "…" : text) + "”"
    }

    // MARK: - The editor page

    /// Reads what is typed in the editor page, which outlives the service, then takes the page down: the window then has
    /// no editor to type into, and the next sheet opens a new one at the new service's address.
    func takeDownEditor() async {
        guard let browser else { return }
        setEditorVisible(browser, false)
        queuedClick = nil
        window.makeFirstResponder(canvas)
        let reply = await evaluate(browser, Self.readEditorScript, within: 3)
        stopEditBarPolling()
        engine.closeEditorView(browser)
        editorContainer?.removeFromSuperview()
        if self.browser === browser {
            self.browser = nil
            editorContainer = nil
        }
        absorb(reply, seeded: draftsSeeded == ObjectIdentifier(browser))
        draftsSeeded = nil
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
    private func absorb(_ reply: String?, seeded: Bool) {
        guard let reply, let data = reply.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(EditorSnapshot.self, from: data) else { return }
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
    }

    /// An evaluation that gives up after `seconds`: a page that hangs must not hold the window.
    func evaluate(_ view: NSView, _ script: String, within seconds: Double) async -> String? {
        let job = HiddenPageJob<String?>()
        let engine = engine
        Task { @MainActor in job.settle(try? await engine.evaluate(view, script)) }
        return await job.value(within: .seconds(seconds), cancelled: nil)
    }

    // MARK: - Drafts the page keeps

    /// This book's file of backups. A book edited in place is named by its place, so a later run finds it; a temporary
    /// copy by the run's work folder. Tests keep it under their own work folder (`InlineDraftStore.folder`).
    var draftsURL: URL {
        let environment = ProcessInfo.processInfo.environment
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = InlineDraftStore.folder(environment: environment, work: launch.work, support: support,
                                             bundleIdentifier: Bundle.main.bundleIdentifier)
        // The service takes IMAGEFLOW_EDIT only with its launch marker (mac/run.mjs --edit).
        var key = launch.work.path
        if environment["IMAGEFLOW_EDIT_LAUNCH"] == "1", let edit = environment["IMAGEFLOW_EDIT"], !edit.isEmpty { key = edit }
        return InlineDraftStore.file(in: folder, bookKey: key)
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
        let literal = PreviewImage.jsonLiteral(drafts.json)
        let script = """
        (() => { try {
          const key = '\(InlineDraftStore.storageKey)';
          const incoming = JSON.parse(\(literal));
          const current = JSON.parse(localStorage.getItem(key) || '{}');
          for (const [field, list] of Object.entries(incoming)) {
            const have = Array.isArray(current[field]) ? current[field] : [];
            const sessions = new Set(have.map((draft) => draft.session));
            current[field] = [...have, ...list.filter((draft) => !sessions.has(draft.session))]
              .sort((a, b) => b.at - a.at).slice(0, 3);
          }
          localStorage.setItem(key, JSON.stringify(current));
          return 'ok';
        } catch (error) { return 'failed'; } })()
        """
        Task { @MainActor [weak self] in
            let result = await self?.evaluate(browser, script, within: 5)
            guard let self, self.browser === browser else { return }
            if result == "ok" { self.draftsSeeded = id }
            proceed()
        }
    }

    /// Copies the page's backups out after its editor changed them: typing, saving (which forgets them) or closing.
    func mirrorDrafts() {
        Task { @MainActor [weak self] in await self?.mirrorDraftsNow() }
    }

    func mirrorDraftsNow() async {
        guard let browser, draftsSeeded == ObjectIdentifier(browser) else { return }
        draftMirrors += 1
        let turn = draftMirrors
        let script = "localStorage.getItem('\(InlineDraftStore.storageKey)') || ''"
        let raw = await evaluate(browser, script, within: 3)
        // The answers of two reads may cross; only the newest counts, and only for the page that was read.
        guard let raw, turn == draftMirrors, self.browser === browser else { return }
        var next = drafts
        next.mirror(pageJSON: raw.isEmpty ? nil : raw)
        guard next != drafts else { return }
        drafts = next
        next.save(to: draftsURL)
    }

    // MARK: - The book is open again

    /// The new service opened the book: the window is rebuilt from what it says, what the dead service may have lost is
    /// looked for in it, and the selected sheet opens again.
    func reopened(_ book: OpenedBook) {
        guard supervisor.isReconnecting else { return }
        let generation = serviceGeneration
        base = URL(string: book.url)
        cookieName = book.cookieName
        coordinator.serviceReady()
        // The sheets, as after a change from outside: the book may hold a save the dead service had begun.
        bookChanged(BookChanged(revision: book.revision, previews: book.previews, sidebar: book.sidebar,
                                history: book.history, assets: book.assets, info: book.info))
        banner.show(.reconnecting("Reconnected. Checking what the last moments changed…"))
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in await self?.settleAfterRestart(generation) }
    }

    private func settleAfterRestart(_ generation: Int) async {
        var notes = ["The document service stopped and was restarted. This book is open again; its Undo history is gone."]
        if jobs.info?.editsInPlace != true {
            notes.append("This is a temporary copy, so it started again from the starter book.")
        }
        notes += restartNotes
        // What was lost stays on the window until the notice is made: another end of the service in between starts
        // over with it.
        let losses = lostRequests, rescued = rescued
        for lost in losses { notes += await reconcile(lost, generation) }
        if let rescued { notes += await settle(rescued, generation) }
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return }
        lostRequests = []
        self.rescued = nil
        restartNotes = []
        supervisor.opened()
        banner.show(.notice(notes))
        report("The document service was restarted.")
        perform(coordinator.resumeAfterReconnect(sidebarBusy: sidebar.busy, layoutBusy: inspector.busy))
        refreshLayouts()
        refreshInspector()
    }

    /// The request in flight when the service ended: sent again if the book still holds what it was set from, never
    /// otherwise.
    private func reconcile(_ lost: LostRequest<ParameterValue>, _ generation: Int) async -> [String] {
        guard case .parameter(let spread, let page, let key, let scope, _, let new, _, _) = lost else {
            if case .tell(let message) = lost.reconcile(with: .missing) { return [message] }
            return []
        }
        guard let sheet = sidebar.state?.ids.firstIndex(of: spread) else {
            return [lost.notice]
        }
        let held = await parameterValue(sheet: sheet, page: page, scope: scope, key: key)
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return [] }
        switch lost.reconcile(with: held.map { .value($0) } ?? .missing) {
        case .applied:
            return []
        case .resend:
            do {
                try await setParameter(sheet: sheet, page: page, scope: scope, key: key, value: new)
                return ["Your last change (“\(key)”) had not been saved, and was applied again."]
            } catch {
                return [lost.notice]
            }
        case .tell(let message):
            return [message]
        }
    }

    /// The text of an open inline editor: saved as a change of its field when the field is as it was, otherwise kept and
    /// offered by the page's recovery when the field opens (its store is put into the page, `whenDraftsSeeded`).
    private func settle(_ rescued: RescuedText, _ generation: Int) async -> [String] {
        let sheet = sidebar.state?.ids.firstIndex(of: rescued.field.spread)
        var saved: String?
        if let sheet, let parameter = rescued.field.parameter,
           case .string(let text)? = await parameterValue(sheet: sheet, page: rescued.field.page, scope: parameter.scope,
                                                          key: parameter.key) {
            saved = text
        }
        guard generation == serviceGeneration, !Task.isCancelled, !coordinator.isClosing else { return [] }
        let offered = offersDrafts
            ? "Your unsaved text in “\(rescued.label)” was kept. It is offered when you open that field."
            : "Your unsaved text in “\(rescued.label)” was not put back, and a temporary copy cannot offer it again: "
                + Self.shown(rescued.draft.text)
        switch rescued.outcome(saved: saved) {
        case .alreadySaved:
            forget(rescued)
            return []
        case .apply:
            guard let sheet, let parameter = rescued.field.parameter else { return [offered] }
            do {
                try await setParameter(sheet: sheet, page: rescued.field.page, scope: parameter.scope, key: parameter.key,
                                       value: .string(rescued.draft.text))
                forget(rescued)
                return ["Your text in “\(rescued.label)” was saved."]
            } catch {
                return [offered]
            }
        case .offer:
            // A spread that is gone has no field to open: the text is shown here, so it is not lost.
            if sheet == nil {
                let text = rescued.draft.text
                return ["Your unsaved text in “\(rescued.label)” could not be put back (its spread is gone): "
                    + (text.count > 300 ? String(text.prefix(300)) + "…" : text)]
            }
            return [offered]
        }
    }

    private func forget(_ rescued: RescuedText) {
        drafts.forget(field: rescued.field.backup)
        drafts.save(to: draftsURL)
    }

    // MARK: - Asking the reopened book

    private func parameterValue(sheet: Int, page: String?, scope: String, key: String) async -> ParameterValue? {
        guard let reply = try? await request(GetInspectorRequest(sheet: sheet, page: page)) else { return nil }
        return reply.inspector.sections.lazy.flatMap(\.fields).first { $0.scope == scope && $0.key == key }?.value
    }

    private func setParameter(sheet: Int, page: String?, scope: String, key: String, value: ParameterValue) async throws {
        let reply = try await request(SetParameterRequest(sheet: sheet, page: page, revision: currentRevision, key: key,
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
