import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowPageChannel

/// The backups of what is typed on the page, which the app keeps for it (`InlineDraftStore`), and when the window takes an edit.
extension BookWindowController {
    /// Whether the window takes an edit: the book is open, and not for reading only.
    var acceptsEdits: Bool { coordinator.acceptsEdits && !isReadOnly }
    var isReadOnly: Bool { editing.session.isReadOnly }

    /// This book's file of backups, named by the key the editor page files the book's drafts under, so a renamed or moved book keeps its drafts and another book at its old place never gets
    /// them. A temporary copy's file lives in its work folder; tests keep theirs there too (`InlineDraftStore.folder`).
    var draftsURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = InlineDraftStore.folder(environment: CheckMode.environment, work: directory, support: support,
                                             bundleIdentifier: Bundle.main.bundleIdentifier, inPlace: !editing.isCopy)
        return InlineDraftStore.file(in: folder, bookKey: bookDraftKey ?? directory.path)
    }

    /// The book is open: its backups are the ones of its file, and files nothing was saved to for a month go.
    func loadDrafts(key: String) {
        bookDraftKey = key
        InlineDraftStore.removeExpired(in: draftsURL.deletingLastPathComponent())
        drafts = InlineDraftStore.load(from: draftsURL)
    }

    /// Puts the app's backups into a new editor page before any field can open, which is what makes an earlier
    /// run's unsaved text offered by the page's own recovery. `proceed` runs once the page holds them: at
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
}
