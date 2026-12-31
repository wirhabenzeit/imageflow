import AppKit
import ImageFlowAppSupport
import ImageFlowBookCore
import ImageFlowPageChannel

/// The backups of what is typed on the page, which the app keeps for it (`InlineDraftStore`).
@MainActor
final class PageDrafts {
    typealias Page = (browser: NSView, channel: PageChannel?)
    /// The editor page there is now.
    var page: () -> Page? = { nil }

    /// The window's own folder, and whether the book in it is a disposable copy.
    private let directory: URL, isCopy: Bool
    private var drafts = InlineDraftStore()
    /// The key the editor page files this book's drafts under. nil until the book is open.
    private var bookKey: String?
    /// The editor page that holds the app's backups.
    private var seeded: ObjectIdentifier?
    /// The last read of the page's backups, which the next one waits for.
    private var reading: Task<Void, Never>?
    /// A copy of the page's backups is due in a moment (`mirror`).
    private var isDue = false

    init(directory: URL, isCopy: Bool) { (self.directory, self.isCopy) = (directory, isCopy) }

    /// This book's file of backups, named by the key the editor page files the book's drafts under, so a renamed or moved book keeps its drafts and another book at its old place never gets
    /// them. A temporary copy's file lives in its work folder; tests keep theirs there too (`InlineDraftStore.folder`).
    private var file: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = InlineDraftStore.folder(environment: CheckMode.environment, work: directory, support: support,
                                             bundleIdentifier: Bundle.main.bundleIdentifier, inPlace: !isCopy)
        return InlineDraftStore.file(in: folder, bookKey: bookKey ?? directory.path)
    }

    /// The book is open: its backups are the ones of its file, and files nothing was saved to for a month go.
    func load(key: String) {
        bookKey = key
        InlineDraftStore.removeExpired(in: file.deletingLastPathComponent())
        drafts = InlineDraftStore.load(from: file)
    }

    /// Puts the app's backups into a new editor page before any field can open, which is what makes an earlier
    /// run's unsaved text offered by the page's own recovery. `proceed` runs once the page holds them: at
    /// once when it already does (or there is nothing to give it), otherwise when the page has answered.
    func whenSeeded(_ proceed: @escaping @MainActor () -> Void) {
        guard let page = page(), seeded != ObjectIdentifier(page.browser) else { return proceed() }
        let id = ObjectIdentifier(page.browser)
        guard !drafts.isEmpty else {
            seeded = id
            return proceed()
        }
        guard let channel = page.channel else { return proceed() }
        channel.send(PageAsksAddDrafts(json: drafts.json), timeout: .seconds(5)) { [weak self] result in
            guard let self, self.page()?.browser === page.browser else { return }
            if case .success(let reply) = result, reply.ok { self.seeded = id }
            proceed()
        }
    }
    /// The page is gone, and the next one holds none.
    func pageEnded() { seeded = nil }

    /// Copies the page's backups out after its editor changed them: typing, saving (which forgets them) or closing.
    /// The changes of one moment are copied together: every keystroke is one.
    func mirror() {
        guard !isDue else { return }
        isDue = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.isDue = false
            await self.mirrorNow()
        }
    }

    /// Reads run one after the other, so the answer of an earlier one is never dropped for a later one's: the last
    /// read to finish is the newest, and a caller that awaits this returns when its own read has been taken in.
    func mirrorNow() async {
        let previous = reading
        let read = Task { @MainActor [weak self] in
            await previous?.value
            await self?.read()
        }
        reading = read
        await read.value
    }

    private func read() async {
        guard let page = page(), let channel = page.channel, seeded == ObjectIdentifier(page.browser),
              let reply = try? await channel.request(PageAsksReadDrafts(), timeout: .seconds(3)) else { return }
        // Only for the page that was read: it may have been taken down meanwhile.
        guard self.page()?.browser === page.browser else { return }
        var next = drafts
        next.mirror(pageJSON: reply.json)
        guard next != drafts else { return }
        drafts = next
        next.save(to: file)
    }
}
