import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowSettings
import ImageFlowSync
import ImageFlowSyncSchedule
import Observation

/// What the sync of a book needs from the app: its scheduler, and the storage that the user chose.
@MainActor
public protocol SyncApp: AnyObject {
    var scheduler: SyncScheduler { get }
    /// What the user chose; nil while sync is off.
    var setting: SyncSetting? { get }
    /// What the user calls the storage; nil while there is none.
    var place: String? { get }
    /// The storage there is, taken once before a question about it. Throws why there is none.
    func asked() throws -> (place: String, storage: SyncStorageID)
    /// A storage that this Mac used before, if it can still be reached.
    func formerStorage(_ remoteID: String) async -> SyncRemote?
    func syncTemplates()
    /// Nothing is open in the window of the book any more that held back a synced version.
    func userFinished(_ id: OpenBookID)
    func agentFinished(_ id: OpenBookID)
}

/// The window of a book, as its sync sees it: where it asks and tells, and whether the user is at work there.
@MainActor
public protocol BookSyncWindow: AnyObject {
    var name: String { get }
    /// False once the window is gone: nobody waits for an answer then.
    var isOpen: Bool { get }
    /// The user has begun something that is not in the book yet.
    var isUserAtWork: Bool { get }
    /// What is in the text that has the focus, if it can be edited.
    var focusedText: String? { get }
    /// Says it in passing, in the status bar.
    func report(_ words: String)
    func present(_ error: any Error)
    /// The number of the button. The last one for a question that was taken down, and where the window is gone.
    func ask(_ question: SyncQuestion) async -> Int
    /// A question about conflicts that `ConflictQuestion.ask` puts; nil while the window has another one.
    func conflictQuestion(_ choices: ConflictChoices, isNew: Bool) -> (any ConflictQuestion)?
    /// As the window calls its sheets and assets.
    func names(for divergence: SyncDivergence) async -> ConflictNames?
    func reveal(_ folder: URL)
    func showSyncSettings()
    /// Asks whether the book may be converted to the newest format, and does it. False if not.
    func convertForSync() async throws -> Bool
    /// The book is closed: nothing is to be told any more.
    func ended()
}

@MainActor
public protocol ConflictQuestion: AnyObject {
    var choices: ConflictChoices { get }
    func name(_ names: ConflictNames?)
    /// The book or the remote has changed: what is chosen for a conflict that is still the same stays.
    func show(_ divergence: SyncDivergence, names: ConflictNames?)
    /// nil when the user cancels, or it is taken down.
    func ask() async -> ConflictAnswer?
    func dismiss()
}

/// The sync of a book that has a window: how it stands, what its menu and its status bar offer, and what a synced version waits for while the user is at work.
@MainActor @Observable
public final class BookSyncModel {
    public let id: OpenBookID
    public let app: any SyncApp
    private let session: BookSession
    @ObservationIgnored private let window: any BookSyncWindow
    public private(set) var status: BookSyncStatus?
    /// Whether the book is one of those that sync on this Mac, as far as that was ever known.
    public private(set) var syncs: Bool
    private var following: Task<Void, Never>?
    /// The question that was dealt with, or is being.
    private var question: BookQuestion?
    private var hasToldOfDivergence = false
    private var isAsking = false
    private var hasAskedToConvert = false
    private var isToStart = false
    /// What the user decided about conflicts, until it is carried out.
    public let resolver: ConflictResolver
    /// The sheet that asks, and what was chosen in it last.
    private var conflicts: (any ConflictQuestion)?
    private var choices: ConflictChoices?
    /// While there is one, no synced version is put in place.
    private var work: OpenEdit?
    private var field = FieldHold()
    private var fieldTimer: Task<Void, Never>?

    /// `id`: of a book that the scheduler knows. `window` is kept as long as this.
    public static func following(_ id: OpenBookID, _ session: BookSession, in app: any SyncApp, window: any BookSyncWindow) async -> BookSyncModel {
        // It is here again, if it was missed.
        try? await session.change(syncRecord: .listed)
        let syncs = (try? await session.syncRecord())?.syncsHere == true
        return BookSyncModel(app, window, session, id, syncs: syncs)
    }
    private init(_ app: any SyncApp, _ window: any BookSyncWindow, _ session: BookSession, _ id: OpenBookID, syncs: Bool) {
        (self.app, self.window, self.session, self.id, self.syncs) = (app, window, session, id, syncs)
        resolver = ConflictResolver(app.scheduler, id)
        following = Task { [weak self, scheduler = app.scheduler] in
            for await status in await scheduler.statuses(of: id) { await self?.show(status) }
        }
    }

    // MARK: What is shown

    public var words: SyncWords? { status.flatMap { SyncWords($0, syncs: syncs, place: app.place) } }
    public var offers: SyncOffers { SyncOffers(app.place == nil ? nil : status) }

    /// Returns when the first sync has ended, with what is known of the book in the storage, or after `limit`. Nothing is known before, as of a conflict.
    public func firstSync(within limit: Duration) async throws {
        _ = try await statusChanges.wait(within: limit) { if case .notYetKnown? = status?.state { false } else { true } }
    }
    @ObservationIgnored private let statusChanges = StateChanges()

    private func show(_ next: BookSyncStatus) async {
        status = next
        statusChanges.note()
        if let syncs = SyncWords.syncs(next.state) { self.syncs = syncs }
        // A version that was put in place is there now, or was given up: what the user has begun meanwhile holds the next one back.
        lookAtWork()
        if case .diverged = next.state {
            if !hasToldOfDivergence { window.report("Sync paused: this book changed on two Macs. Edits are saved locally until you click “Changed on two Macs” to merge.") }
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
    /// Asks whether the book may be converted here, as another Mac has done, and then syncs what was edited on this one.
    private func convert() {
        guard window.isOpen, !isAsking else { return }
        (isAsking, hasAskedToConvert) = (true, true)
        attempt { [self] in
            defer { isAsking = false }
            if try await window.convertForSync() { await app.scheduler.syncNow(id) }
        }
    }
    /// A version of another Mac has converted the book, now or while it was closed.
    private func tellOfConversion() async {
        guard window.isOpen, await session.wasConvertedBySync else { return }
        window.report("This book was converted on another Mac. ImageFlow 1.1 can no longer open it.")
        try? await session.toldOfConversion()
    }
    private func tell(_ notice: SyncRecord.Abandoned) {
        guard !isAsking, window.isOpen else { return }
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
    public func syncNow() {
        if case .diverged(let divergence)? = status?.state { return decide(divergence) }
        if case .convertedElsewhere? = status?.state { return convert() }
        Task { await app.scheduler.syncNow(id) }
        app.syncTemplates()
    }
    /// The status in the status bar.
    public func click() {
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
    func showSettings() { window.showSyncSettings() }

    /// A new book syncs from the start where sync is set up, as in the Electron app; not one whose template is still to be trusted, which would have to be asked first. Whose the storage is may
    /// not be known yet, or not while the Mac is offline: it then begins once that is.
    public func startOnceItCan() {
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

    public func start() {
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
            // From here on the book's own record says that it syncs. Should it not be sent before the app ends, the next launch goes on.
            syncs = true
            do {
                if isAnew { try await app.scheduler.startAnew(id, asAnotherBook: wasDeleted, on: storage) } else if case .off(.otherRemote) = try await app.scheduler.turnOn(id, on: storage).result,
                    try await mayStartAnew(place, storage) { try await app.scheduler.startAnew(id, asAnotherBook: false, on: storage) }
            } catch {
                syncs = (try? await session.syncRecord())?.syncsHere == true
                throw error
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
        return await app.formerStorage(remoteID)
    }
    private func tellOfTemplate() {
        attempt { [self] in
            switch await ask(.templateMissing(name)) {
            case 0: await app.scheduler.syncNow(id)
            case 1: window.reveal(await session.current.snapshot.folder)
            default: break
            }
        }
    }

    // MARK: Conflicts

    /// Asks what is to be kept. `isNew`: something else than what the user has decided already.
    private func decide(_ divergence: SyncDivergence, isNew: Bool = false) {
        guard conflicts == nil, !isAsking, let sheet = window.conflictQuestion(choices?.carried(to: divergence) ?? ConflictChoices(divergence), isNew: isNew) else { return }
        conflicts = sheet
        Task {
            let names = await window.names(for: divergence)
            // The sheet may show later ones by now, with their names.
            if sheet.choices.divergence.id == divergence.id { sheet.name(names) }
            // A decision that still waits is made anew. From here on no agent decides.
            guard await resolver.userChooses() else {
                conflicts = nil
                window.report("The conflicts of this book are just being resolved.")
                return
            }
            let answer = await sheet.ask()
            (conflicts, choices) = (nil, sheet.choices)
            guard let answer else { return await resolver.userChoseNothing() }
            took(await resolver.answer(answer, to: sheet.choices.divergence))
        }
    }
    private func lookAtConflicts(_ status: BookSyncStatus) {
        switch status.state {
        case .diverged(let divergence):
            guard let conflicts else { break }
            Task {
                let names = await window.names(for: divergence)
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
        guard window.isOpen else { return }
        switch end {
        case .inSync(let copies):
            choices = nil
            window.report("The versions are merged and synced." + kept(copies))
        case .asks(let divergence, let copies):
            if !copies.isEmpty { window.report(kept(copies).trimmingCharacters(in: .whitespaces)) }
            decide(divergence, isNew: true)
        case .waitsForUser: window.report("Your choice for the conflicts is carried out once you have finished what is open in this window.")
        case .waitsForStorage(let why): window.report("Your choice for the conflicts is carried out once the book can sync again. " + why)
        case .tookIn(let copies, let why):
            choices = nil
            window.report("Your choice is in the book. It is sent once the book can sync again. " + why + kept(copies))
        case .failed(let error): window.present(error)
        case .over: break
        }
    }

    public func tell(ofAgent decision: ConflictResolver.Decision) { if let words = decision.words { window.report(words) } }

    public func stop() {
        guard app.place != nil else { return }
        attempt { [self] in
            let (place, storage) = try app.asked()
            guard await ask(.stop(name, place)) == 0 else { return }
            try await app.scheduler.turnOff(id, on: storage)
        }
    }
    /// The user trusts the template no longer, and was told of this. It needs no storage: there may be none now, and one later.
    public func endHere() async throws {
        try await app.scheduler.endHere(id)
        syncs = false
    }
    public func downloadOriginals() { attempt { [self] in try await fetchOriginals() } }
    private func fetchOriginals(from other: SyncRemote? = nil) async throws {
        let fetched = if let other { try await app.scheduler.fetchMissingOriginals(id, from: other) } else { try await app.scheduler.fetchOriginals(id) }
        let words = fetched.placed.isEmpty && fetched.notArrived.isEmpty ? "All originals are on this Mac." : "Originals downloaded: \(fetched.placed.count)"
                + (fetched.notArrived.isEmpty ? "." : ". Not in the sync storage yet: \(fetched.notArrived.count).")
        window.report(words)
    }
    public func cancelOriginals() { Task { await app.scheduler.cancelOriginals(id) } }
    private func attempt(_ body: @escaping () async throws -> Void) {
        Task {
            do { try await body() } catch is CancellationError {} catch {
                // Nobody waits for the answer of a book whose window is gone.
                if window.isOpen { window.present(error) }
            }
        }
    }
    private var name: String { window.name }
    private func isTrusted() async -> Bool { TemplateTrust(await session.approvals).isTrusted }

    /// The number of the button. The last one for a sheet that was taken down, and in a book whose window is gone.
    private func ask(_ question: SyncQuestion) async -> Int { await window.ask(question) }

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
                if isAsked { window.present(error) }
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
    /// (`isDraggingInList`), an export (`BookExports.onChange`), a field (`lookAtField`), and a window that goes. And, for the case that it could not hold back at once, after whatever a version is put in
    /// place with: the state of the sync (`show`), the book's own (`BookDocument.show`), its change and its drawing (`sheetsChange`, `show(_:)` of the window).
    public func lookAtWork() {
        guard window.isUserAtWork || field.holds(at: Self.now) else {
            guard work != nil else { return }
            work?.end()
            work = nil
            app.userFinished(id)
            return goOnWithDecision()
        }
        // It throws while a version is just being put in place. What was begun then meets the new book, by its own stale rule, and the next look holds back the next one.
        if work == nil { work = try? session.beginEdit() }
    }
    public var isHoldingBack: Bool { work != nil }
    /// The same, and returns when it does: a version that is just being put in place is waited for, though not for ever, and only until the task that waits is cancelled.
    public func holdBack() async {
        let end = ContinuousClock.now + .seconds(10)
        lookAtWork()
        while work == nil, window.isUserAtWork, .now < end {
            guard (try? await session.mayBeginEdit(by: end)) != nil else { return }
            lookAtWork()
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// Another view of the window has the focus, or none.
    public func focusChanged() {
        if let text = window.focusedText { field.began(with: text, at: Self.now) } else { field.ended() }
        lookAtField()
    }
    /// The user has typed in the text that has the focus, which is this now.
    public func typed(_ text: String) {
        field.typed(text, at: Self.now)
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

    public func agentFinished() { app.agentFinished(id) }

    // MARK: Closing

    /// True when that took its time.
    public func willClose() async -> Bool { await app.scheduler.willClose(id) }
    public func closeWasCancelled() async { await app.scheduler.closeWasCancelled(id) }
    /// The session is closed.
    public func closed() async {
        following?.cancel()
        fieldTimer?.cancel()
        window.ended()
        work?.end()
        work = nil
        await app.scheduler.closed(id)
    }
}
