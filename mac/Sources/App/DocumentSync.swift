import AppKit
import ImageFlowBook
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// The sync of a book that has a window: how it stands, what its menu and its status bar offer, and what a synced version waits for while the user is at work.
@MainActor
final class DocumentSync {
    let id: OpenBookID
    private let app: AppSync, session: BookSession
    private weak var document: BookDocument?
    private(set) var status: BookSyncStatus?
    /// Whether the book is one of those that sync on this Mac, as far as that was ever known.
    private var syncs: Bool
    private var noted: (folder: URL, syncs: Bool)?
    private var following: Task<Void, Never>?
    /// The question that was dealt with, or is being.
    private var question: BookQuestion?
    private var hasToldOfDivergence = false, isAsking = false
    /// While there is one, no synced version is put in place.
    private var work: OpenEdit?
    private var field = FieldHold(), fieldTimer: Task<Void, Never>?, typing: NSObjectProtocol?

    /// `opening`: what `AppSync.opening` gave.
    static func begin(_ app: AppSync, _ document: BookDocument, _ opening: SyncScheduler.Opening) async -> DocumentSync {
        let session = document.session!, pictures = document.editing.pictures.map { pictures in
            pictures.forSync { [weak document] in await document?.book?.syncCover() }
        }
        let id = await app.scheduler.opened(opening, SyncableBook(session: session, pictures: pictures))
        return DocumentSync(app, document, id, await session.current.snapshot.folder)
    }
    private init(_ app: AppSync, _ document: BookDocument, _ id: OpenBookID, _ folder: URL) {
        (self.app, session, self.document, self.id) = (app, document.session, document, id)
        syncs = app.settings.syncedBooks.contains { $0.path == folder.path }
        if syncs { noted = (folder, true) }
        typing = NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { if let editor = note.object as? NSTextView { self?.typed(in: editor) } }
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
        document?.book?.syncChanged()
        if case .diverged = next.state {
            if !hasToldOfDivergence { document?.book?.report("Sync paused: this book changed on two Macs. Your edits are saved on this Mac.") }
            hasToldOfDivergence = true
        } else { hasToldOfDivergence = false }
        if case .question(let asked) = next.state { settle(asked) }
        if let notice = next.notice { tell(notice) }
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
    private func tell(_ notice: SyncRecord.Abandoned) {
        guard !isAsking, document?.book != nil else { return }
        isAsking = true
        Task {
            _ = await ask("The last sync of this book could not be finished.", "It was given up when the book was opened, so the book may be partly updated. ImageFlow goes on with the version that is synced. "
                + notice.error, ["OK"])
            isAsking = false
            try? await app.scheduler.noticeWasShown(id)
        }
    }

    // MARK: What the user asks for

    func syncNow() { Task { await app.scheduler.syncNow(id) } }
    /// The status in the status bar.
    func click() {
        switch words?.click {
        case .sync?: syncNow()
        case .settings?: showSettings()
        case .question?:
            question = nil
            if case .question(let asked)? = status?.state { settle(asked, isAsked: true) }
        case Optional.none, SyncWords.Click.none?: break
        }
    }
    func showSettings() { (NSApp.delegate as? DocumentAppDelegate)?.showSettings(nil) }

    func start() {
        guard let place = app.place else { return showSettings() }
        attempt { [self] in
            // Whoever gets a synced book trusts its template (docs/decisions/0012), so only one that the user trusts is sent.
            if await !isTrusted() {
                let detail = "Only books you trust sync. “\(name)” was not trusted on this Mac. Trust it only if you made it or got it from someone you trust: on your other Macs "
                    + "its template may then load maps or data from the sites it declares without asking."
                guard await ask("Trust this book and sync it?", detail, ["Trust and Sync", "Cancel"]) == 0 else { return }
            }
            // Should it not be sent before the app ends, the next launch goes on.
            await note(true)
            if case .off(.otherRemote) = try await app.scheduler.turnOn(id).result {
                _ = await ask("This book last synced somewhere else.", "It cannot start syncing with “\(place)” yet. What it synced before stays where it is.", ["OK"])
            }
        }
    }
    func stop() {
        guard let place = app.place else { return }
        attempt { [self] in
            guard await ask("Stop syncing this book on this Mac?", "The book and its copy in “\(place)” stay as they are. Other Macs keep syncing.", ["Stop Syncing", "Cancel"]) == 0 else { return }
            try await app.scheduler.turnOff(id)
        }
    }
    func downloadOriginals() {
        attempt { [self] in
            let fetched = try await app.scheduler.fetchOriginals(id)
            let words = fetched.placed.isEmpty && fetched.notArrived.isEmpty ? "All originals are on this Mac." : "Originals downloaded: \(fetched.placed.count)"
                + (fetched.notArrived.isEmpty ? "." : ". Not in the sync storage yet: \(fetched.notArrived.count).")
            document?.book?.report(words)
        }
    }
    private func attempt(_ body: @escaping () async throws -> Void) {
        Task {
            do { try await body() } catch is CancellationError {} catch {
                // Nobody waits for the answer of a book whose window is gone.
                if document?.book != nil { document?.present(error) }
            }
        }
    }
    private var name: String { document?.displayName ?? "" }
    private func isTrusted() async -> Bool {
        guard let approvals = await session.approvals, let all = (try? JSONSerialization.jsonObject(with: approvals)) as? [String: Any] else { return false }
        return (all["trust:book"] as? [String: Any])?["path"] as? String == "trusted"
    }

    /// The number of the button. The last one for a sheet that was taken down, and in a book whose window is gone.
    private func ask(_ message: String, _ detail: String, _ buttons: [String]) async -> Int {
        guard let window = document?.book?.window else { return buttons.count - 1 }
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (message, detail)
        for title in buttons { alert.addButton(withTitle: title) }
        if buttons.count > 1 { alert.buttons.last?.keyEquivalent = "\u{1b}" }
        let response = await withCheckedContinuation { answer in alert.beginSheetModal(for: window) { answer.resume(returning: $0) } }
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return buttons.indices.contains(index) ? index : buttons.count - 1
    }

    // MARK: Which book this is

    /// A book that this Mac never saw is asked about only if the storage has it: else nobody could mean another one. The other questions wait for a click.
    private func settle(_ asked: BookQuestion, isAsked: Bool = false) {
        guard question != asked, isAsked || asked.kind == .unseen else { return }
        question = asked
        Task {
            do {
                if asked.kind == .unseen, try await !app.scheduler.isKnown(asked.id) { return try await answer(.same) }
                switch await ask("Is “\(name)” the book that ImageFlow knows?", Self.explanation(asked.kind), ["Same Book", "Separate Copy", "Not Now"]) {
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

    /// Holds back synced versions while something is open in the window that is not in the book yet. Called whenever that may have changed.
    func lookAtWork() {
        guard document?.book?.isUserAtWork == true || field.holds(at: Self.now) else {
            guard work != nil else { return }
            work?.end()
            work = nil
            return app.userFinished(id)
        }
        // It throws while a version is just being put in place. What was begun then meets the new book, by its own stale rule, and the next look holds back the next one.
        if work == nil { work = try? session.beginEdit() }
    }
    var isHoldingBack: Bool { work != nil }
    /// The same, and returns when it does: a version that is just being put in place is waited for, though not for ever.
    func holdBack() async {
        let end = Self.now + 10
        lookAtWork()
        while work == nil, document?.book?.isUserAtWork == true, Self.now < end {
            try? await Task.sleep(for: .milliseconds(50))
            lookAtWork()
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Another view of the window has the focus, or none.
    func focusChanged() {
        if let editor = document?.book?.window.firstResponder as? NSTextView, editor.isEditable { field.began(with: editor.string, at: Self.now) } else { field.ended() }
        lookAtField()
    }
    private func typed(in editor: NSTextView) {
        guard let window = document?.book?.window, editor.window === window, window.firstResponder === editor else { return }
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
        pageTyping || pageEditing != nil || pageHasEdits || isDraggingInList || jobs.exporting
    }

    /// The cover for the next version that is sent; nil while its preview is not of the book as it is. It is never waited for.
    func syncCover() async -> Data? {
        guard let file = coverPreview else { return nil }
        let isSpread = sidebar.state?.ids.first == ".cover" || (sidebar.state?.labels?.first?.pages).map { !$0.contains("–") } ?? false
        let picture = await Task.detached(priority: .utility) { CoverPicture.jpeg(of: file, rightHalf: isSpread) }.value
        // Edited meanwhile.
        return coverPreview == file ? picture : nil
    }
    private var coverPreview: URL? {
        guard changesToShow.isEmpty, let first = sidebar.state?.ids.first, !sidebar.dirtyIDs.contains(first), canvas.document.sheets.first?.isReadable == true else { return nil }
        if let pass = previewPass, !pass.completed.contains(0) || pass.incomplete.contains(0) { return nil }
        return previewFile(0)
    }
}
