import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSchedule
import ImageFlowSyncSetup

/// What agents see of an open book's sync, and `resolve_sync_conflicts`: `executeResolveSyncConflicts` of desktop/agent-sync.ts over the app's own `ConflictResolver`.
///
/// An agent decides under the rules of the user's sheet. A decision is about conflicts that this agent was shown, here or in `list_books` and `inspect_book`, and holds only while both
/// versions still have there what they had then: the contract names a conflict by its place alone, so what was shown is remembered for each connection. Otherwise nothing is done, and the
/// conflicts as they are now come back. While the user decides, or has decided, no agent does.
public actor AgentSync {
    private let handle: String, session: BookSession, access: BookSyncAccess, revisionOf: @Sendable (BookSnapshot) async -> String
    private var shown: [String: SyncDivergence] = [:], callers: [String] = []

    /// `revision`: what agents call a state of the book (`AgentBook.revision(of:)`).
    public init(_ handle: String, _ session: BookSession, _ access: BookSyncAccess, revision: @escaping @Sendable (BookSnapshot) async -> String) {
        (self.handle, self.session, self.access, revisionOf) = (handle, session, access, revision)
    }

    // MARK: How it stands

    /// `sync` of a book for an answer. Whoever sends that says so with `wasShown`, as only then the agent knows the conflicts.
    public struct State: Sendable {
        public let value: AgentValue
        fileprivate let divergence: SyncDivergence?
    }
    /// nil for a book that does not sync on this Mac. Asks nothing of the storage, and saves nothing.
    public func state() async -> State? { await standing().map { State(value: $0.value, divergence: $0.divergence) } }
    /// The last thing a call does before its answer goes out. Nobody gets that of a call that was cancelled.
    public func wasShown(_ state: State, to client: AgentCaller) {
        guard !Task.isCancelled, let divergence = state.divergence else { return }
        show(divergence, to: client)
    }
    private func standing() async -> AgentSyncState? {
        let facts = await access.facts(), decisionWaits = await access.resolver.isPending
        guard let status = await access.scheduler.status(of: access.id) else { return nil }
        return AgentSyncState(status, facts, isAsSynced: await access.scheduler.isAsSynced(access.id), decisionWaits: decisionWaits)
    }
    private func show(_ divergence: SyncDivergence, to client: AgentCaller) {
        if shown.updateValue(divergence, forKey: client.session) == nil { callers.append(client.session) }
        // Whoever has been gone the longest is shown them again.
        if callers.count > 20 { shown[callers.removeFirst()] = nil }
    }

    // MARK: Beside a write

    /// What an agent that writes now has to know: the book has changes of another Mac to fetch, or differs on two Macs (`beforeAgentWrite` of desktop/agent-sync.ts). Unlike Electron,
    /// this fetches nothing: `SyncScheduler` takes such changes as soon as it hears of them.
    public func noticeForWrite() async -> String? { await standing()?.noticeForWrite }
    /// The answer of a write that began with this notice.
    public func told(_ notice: String, in answer: AgentValue, to client: AgentCaller) async -> AgentValue {
        guard var fields = answer.value.record, fields["state"]?.text != "error", let now = await state(), var sync = now.value.value.record else { return answer }
        sync.set("notice", .text(ExactString(notice)))
        fields.set("sync", .record(sync))
        wasShown(now, to: client)
        return AgentValue(.record(fields))
    }

    // MARK: resolve_sync_conflicts

    /// One call. What it decides is about what the agent had been shown when it came: what another call finds meanwhile, or this one, the agent does not know yet.
    private final class Call {
        let seen: SyncDivergence?
        /// What its answer shows.
        var shows: SyncDivergence?
        var hasDecided = false
        init(seen: SyncDivergence?) { self.seen = seen }
    }
    /// Throws an `AgentFailure`, or a `CancellationError`.
    public func resolve(_ asked: ResolveSyncConflictsArguments, by client: AgentCaller) async throws -> ResolveSyncConflictsResult {
        // Before anything is waited for.
        let call = Call(seen: shown[client.session]), result = try await resolve(asked, call)
        if call.hasDecided {
            shown[client.session] = nil
            callers.removeAll { $0 == client.session }
        }
        if let shows = call.shows, !Task.isCancelled { show(shows, to: client) }
        return result
    }
    private func resolve(_ asked: ResolveSyncConflictsArguments, _ call: Call) async throws -> ResolveSyncConflictsResult {
        guard await session.current.snapshot.bookID != nil else { throw AgentFailure.readOnly }
        try await checkSetUp()
        // Before anything is asked of the storage; and again as the decision is made.
        if !asked.dryRun { do { try await access.resolver.agentMayDecide() } catch { throw try failure(error) } }
        let found: SyncLook
        do { found = try await access.scheduler.look(access.id) } catch {
            guard case .needsUpdate = BookSyncState(error), asked.dryRun else { throw try failure(error) }
            return await answer(asked, .preview, [], AgentFailure(BookSyncState(error)).message, canMerge: false)
        }
        if case .ends(.diverged(let divergence)) = found {
            return asked.dryRun ? try await preview(divergence, asked, call) : try await decide(divergence, asked, call)
        }
        try Self.check(asked.choices, among: [])
        return asked.dryRun ? await preview(found, asked) : try await sync(asked, call)
    }
    /// How a book has to stand for its storage to be asked at all.
    private func checkSetUp() async throws {
        guard await access.facts().place != nil else { throw AgentFailure("SYNC_NOT_CONFIGURED", "Synced Books is not configured on this Mac.") }
        guard let status = await access.scheduler.status(of: access.id) else { throw AgentFailure.closed }
        switch status.state {
        case .unavailable, .off: throw AgentFailure(status.state)
        default: break
        }
    }

    // MARK: Looking

    private func preview(_ divergence: SyncDivergence, _ asked: ResolveSyncConflictsArguments, _ call: Call) async throws -> ResolveSyncConflictsResult {
        try Self.check(asked.choices, among: divergence.conflicts)
        call.shows = divergence
        guard case .conflicts(let conflicts) = divergence.reason else { return await answer(asked, .preview, [], Self.notice(ofUnmergeable: divergence), canMerge: false) }
        let notice = (conflicts.count == 1 ? "1 sync conflict" : "\(conflicts.count) sync conflicts") + " can be resolved by 3-way merge: " + divergence.places
            + ". Call resolve_sync_conflicts with dryRun: false to merge and sync."
        var result = await answer(asked, .preview, Self.listed(ConflictChoices(divergence, asked)), notice, canMerge: true)
        (result.suggestBackup, result.remoteDate) = (divergence.suggestsCopy, divergence.versions.last?.savedAt.map(SyncTime.text))
        return result
    }
    private func preview(_ found: SyncLook, _ asked: ResolveSyncConflictsArguments) async -> ResolveSyncConflictsResult {
        switch found {
        case .inSync: return await answer(asked, .preview, [], "This book is already in sync with the remote.", canMerge: false)
        case .takes: return await answer(asked, .preview, [], "This book is behind the remote with no local divergence. Call resolve_sync_conflicts with dryRun: false to pull the remote changes.", canMerge: false)
        case .sends: return await answer(asked, .preview, [], "This book has local changes to send with no remote divergence. Call resolve_sync_conflicts with dryRun: false to push them.", canMerge: false)
        case .joins(let date):
            let notice = "Both Macs changed different parts of this book and can be merged cleanly with no conflicts. Call resolve_sync_conflicts with dryRun: false to merge and sync."
            var result = await answer(asked, .preview, [], notice, canMerge: true)
            (result.suggestBackup, result.remoteDate) = (false, date.map(SyncTime.text))
            return result
        case .settlesFirst:
            return await answer(asked, .preview, [], "What is in conflict is not known yet: this book’s last sync was cut off, or files of it are missing on this Mac, and the next sync settles that first. "
                                + "Call resolve_sync_conflicts with dryRun: false to sync now. No conflicts are decided by that.")
        case .ends(let result): return await answer(asked, .preview, [], AgentFailure(BookSyncState(result)).message, canMerge: false)
        }
    }
    private static func notice(ofUnmergeable divergence: SyncDivergence) -> String {
        guard divergence.versions.count < 2 else {
            return divergence.detail + " The remote has \(divergence.versions.count) competing versions. Ask the user to choose File → Sync → Sync Now in ImageFlow to pick which version to keep."
        }
        return divergence.detail + " Calling resolve_sync_conflicts with dryRun: false saves a conflict copy of this Mac’s book and pulls the remote version."
    }

    // MARK: Deciding

    private func decide(_ now: SyncDivergence, _ asked: ResolveSyncConflictsArguments, _ call: Call) async throws -> ResolveSyncConflictsResult {
        guard let seen = call.seen else {
            try Self.check(asked.choices, among: now.conflicts)
            return await undecided(now, asked, call, "You were not shown these conflicts before, so nothing was changed.")
        }
        try Self.check(asked.choices, among: seen.conflicts)
        let outdated = "The book has changed on one of the Macs since you were shown its conflicts, so nothing was changed."
        let given: ConflictAnswer, choices = ConflictChoices(seen, asked)
        if case .conflicts = now.reason {
            guard choices.decides(now) else { return await undecided(now, asked, call, outdated) }
            given = .merge(choices)
        } else {
            // Of whole versions.
            guard seen.id == now.id else { return await undecided(now, asked, call, outdated) }
            guard now.versions.count < 2 else { return await undecided(now, asked, call, "Nothing was changed.") }
            given = .keepBoth(goingOnWith: nil)
        }
        let decision: ConflictResolver.Decision
        do { decision = try await access.resolver.agentAnswers(given, to: now) } catch { throw try failure(error) }
        if decision.isInBook { await access.tookIn(decision) }
        return try await answer(asked, call, given, decision)
    }
    /// The conflicts as they are now, to be decided with the next call.
    private func undecided(_ now: SyncDivergence, _ asked: ResolveSyncConflictsArguments, _ call: Call, _ why: String, copies: [URL] = []) async -> ResolveSyncConflictsResult {
        call.shows = now
        guard case .conflicts = now.reason else { return await answer(asked, .diverged, [], why + " " + Self.notice(ofUnmergeable: now) + Self.words(copies), canMerge: false, copies: copies) }
        let notice = why + " These are to be decided now: " + now.places + ". Look at them, and call resolve_sync_conflicts again." + Self.words(copies)
        return await answer(asked, .diverged, Self.listed(ConflictChoices(now, asked)), notice, canMerge: true, copies: copies)
    }
    private func answer(_ asked: ResolveSyncConflictsArguments, _ call: Call, _ given: ConflictAnswer, _ decision: ConflictResolver.Decision) async throws -> ResolveSyncConflictsResult {
        var conflicts: [ResolveSyncConflictsResult.Conflict] = [], isMerge = false, copyWords = ""
        if case .merge(let choices) = given {
            isMerge = true
            if asked.keepBackup == false, choices.keepsCopy, !decision.copies.isEmpty { copyWords = " It was made although keepBackup is false, as a text or file of this Mac gave way." }
            conflicts = decision.settled.isEmpty ? Self.listed(choices, asChosen: true) : decision.settled.map { ResolveSyncConflictsResult.Conflict($0, winner: $0.winner) }
        }
        let done: (copies: [URL], later: String), state = decision.isInBook ? "A part of it is in the book already" : "Nothing was changed yet"
        switch decision.end {
        case .inSync(let copies): done = (copies, "")
        case .tookIn(let copies, let why): done = (copies, " It is sent to the other Macs once the book can sync again. " + why)
        case .asks(let next, let copies):
            var result = await undecided(next, asked, call, "What is in conflict has changed, or your choices raise another conflict.", copies: copies)
            result.take(decision)
            result.notice += copyWords
            return result
        case .waitsForUser:
            return await answer(asked, .deferred, conflicts, "The user has something open in this book. Your choices are kept, and are carried out once they have finished, unless they decide themselves or the "
                                + "conflicts change. \(state); list_books says when the book is in sync.")
        case .waitsForStorage(let why):
            return await answer(asked, .deferred, conflicts, "Your choices are kept, and are carried out once the book can sync again, unless the user decides or the conflicts change. \(state). " + why)
        case .failed(let error): throw try failure(error)
        case .over:
            try Task.checkCancellation()
            guard let status = await access.scheduler.status(of: access.id) else { throw AgentFailure.closed }
            throw AgentFailure(status.state)
        }
        call.hasDecided = true
        let number = conflicts.count == 1 ? "1 conflict" : "\(conflicts.count) conflicts"
        let notice = isMerge ? "Merged changes from both Macs and resolved \(number) (" + Self.places(conflicts) + ")." : "The two versions could not be merged structurally; pulled the remote version."
        var result = await answer(asked, isMerge ? .merged : .diverged, conflicts, notice + Self.words(done.copies) + copyWords + done.later, canMerge: isMerge ? nil : false, copies: done.copies)
        result.take(decision)
        // One that failed once the book had it does not say what it changed.
        if !done.later.isEmpty { result.changed = true }
        if result.changed == true { result.history = await history() }
        return result
    }

    /// Nothing is in conflict: a sync as the user asks for it.
    private func sync(_ asked: ResolveSyncConflictsArguments, _ call: Call) async throws -> ResolveSyncConflictsResult {
        let outcome: SyncOutcome
        do { outcome = try await access.scheduler.sync(access.id) } catch SyncEngineError.heldBack {
            return await answer(asked, .deferred, [], "Sync was deferred because the book is busy.")
        } catch { throw try failure(error) }
        let action: ResolveSyncConflictsResult.Action, notice: String
        switch outcome.result {
        case .diverged(let divergence): return await undecided(divergence, asked, call, "You were not shown these conflicts before, so nothing was decided.", copies: outcome.conflictCopies)
        case .inSync:
            switch (outcome.pulled.isEmpty, outcome.pushed.isEmpty) {
            case (true, true): (action, notice) = (.inSync, "The book is already in sync.")
            case (false, true): (action, notice) = (.fastForward, "Pulled changes from another Mac.")
            case (true, false): (action, notice) = (.push, "Pushed local changes to the remote.")
            case (false, false): (action, notice) = (.merged, "Merged non-conflicting changes from both Macs.")
            }
        default: throw AgentFailure(BookSyncState(outcome.result))
        }
        var result = await answer(asked, action, [], notice)
        (result.pushed, result.pulled, result.changed) = (outcome.pushed, outcome.pulled.last, !outcome.changed.isEmpty)
        if !outcome.changed.isEmpty { result.history = await history() }
        return result
    }

    // MARK: Answers

    private func answer(_ asked: ResolveSyncConflictsArguments, _ action: ResolveSyncConflictsResult.Action, _ conflicts: [ResolveSyncConflictsResult.Conflict], _ notice: String, canMerge: Bool? = nil,
                        copies: [URL] = []) async -> ResolveSyncConflictsResult {
        let revision = await revisionOf(session.current.snapshot)
        var result = ResolveSyncConflictsResult(project: handle, action: action, dryRun: asked.dryRun, revision: revision, conflicts: conflicts, notice: notice, canMerge: canMerge)
        if !asked.dryRun { result.changed = false }
        result.conflictCopy = copies.first?.path
        if let state = await standing() { result.more = ["sync": state.value] }
        return result
    }
    private func history() async -> AgentHistory {
        let history = await session.current.history
        return AgentHistory(undo: history.undo, redo: history.redo)
    }
    /// `asChosen`: with the choices made. The label of a conflict names the side that a merge takes by itself, so where another was chosen it is only the place.
    private static func listed(_ choices: ConflictChoices, asChosen: Bool = false) -> [ResolveSyncConflictsResult.Conflict] {
        choices.divergence.conflicts.map { conflict in
            let side = choices.sides[conflict.id] ?? conflict.winner
            var listed = ResolveSyncConflictsResult.Conflict(conflict, winner: side)
            if asChosen, side != conflict.winner { listed.label = conflict.location }
            return listed
        }
    }
    private static func places(_ conflicts: [ResolveSyncConflictsResult.Conflict]) -> String {
        conflicts.prefix(3).map(\.label).joined(separator: "; ") + (conflicts.count > 3 ? "; and \(conflicts.count - 3) more" : "")
    }
    private static func words(_ copies: [URL]) -> String { copies.isEmpty ? "" : " Saved a conflict copy at " + copies.map(\.path).joined(separator: ", ") + "." }
    /// `validateConflictChoices` of desktop/agent-sync.ts.
    private static func check(_ choices: AgentMap<AgentSyncSide>?, among conflicts: [MergeConflict]) throws {
        let known = conflicts.map(\.id), exact = Set(known.map { ExactString($0) }), unknown = (choices?.entries ?? []).map(\.key).filter { !exact.contains($0) }
        guard !unknown.isEmpty else { return }
        let available = known.isEmpty ? "There are currently no merge conflicts." : "Current conflicts: " + known.joined(separator: ", ") + "."
        throw AgentFailure("INVALID_TOOL_ARGUMENTS", "Unknown conflict ID " + unknown.map(\.text).joined(separator: ", ") + ". " + available,
                           ["unknownIds": AgentValue(.list(unknown.map { .text($0) })), "currentIds": AgentValue(.list(known.map { .text(ExactString($0)) }))])
    }

    /// `wrapError` of desktop/document-session.ts.
    private func failure(_ error: any Error) throws -> AgentFailure {
        switch error {
        case is CancellationError:
            try Task.checkCancellation()
            return AgentFailure("SYNC_UNAVAILABLE", "The sync storage of this Mac has just been changed. Call list_books, and try again.")
        case ConflictResolver.Refusal.userIsChoosing:
            return AgentFailure("EDIT_IN_PROGRESS", "The user is deciding about the conflicts of this book in ImageFlow. No changes were made. Call list_books later to see what came of it.")
        case ConflictResolver.Refusal.userHasChosen:
            return AgentFailure("EDIT_IN_PROGRESS", "The user has decided about the conflicts of this book, and ImageFlow is carrying that out. No changes were made. Call list_books later to see what came of it.")
        case ConflictResolver.Refusal.isRunning:
            return AgentFailure("EDIT_IN_PROGRESS", "The conflicts of this book are being resolved by another call. Wait for it to finish, then retry.")
        case SyncScheduleError.notOpen: return .closed
        case SyncEngineError.neverAtRest: return AgentFailure("REVISION_CONFLICT", "The book changed during sync. Inspect it again, and retry.")
        case let error as SyncStoreError where error.kind == .unavailable: return AgentFailure("SYNC_UNAVAILABLE", error.message)
        case SyncScheduleError.unavailable(let reason): return AgentFailure("SYNC_UNAVAILABLE", reason)
        default: return AgentFailure(BookSyncState(error))
        }
    }
}

extension AgentFailure {
    /// Why a book that stands like this cannot sync, or its conflicts be decided.
    init(_ state: BookSyncState) {
        switch state {
        case .off(.neverStarted), .off(.stopped): self.init("SYNC_NOT_CONFIGURED", "This book does not sync on this Mac.")
        case .off(.otherRemote), .off(.otherAccount): self.init("SYNC_ELSEWHERE", "This book last synced with another remote. Ask the user to resolve its sync setup in ImageFlow.")
        case .deleted: self.init("BOOK_DELETED", "This book was deleted from sync on another Mac.")
        case .needsUpdate: self.init("SYNC_NEEDS_UPDATE", "A newer version of ImageFlow synced this book. Ask the user to update ImageFlow.")
        case .remoteBehind: self.init("SYNC_ARRIVING", "The version this Mac last synced is not on the remote yet. The book was not changed. Try again once the remote has caught up.")
        case .storageFull: self.init("SYNC_STORAGE_FULL", "There is no room for this book’s changes in the sync storage. They are saved on this Mac.")
        case .unavailable(let reason): self.init("SYNC_UNAVAILABLE", reason)
        case .waitingForNetwork: self.init("SYNC_UNAVAILABLE", "This Mac is offline.")
        case .signInNeeded: self.init("SYNC_UNAVAILABLE", "The user has to sign in to iCloud in System Settings to sync.")
        case .question:
            self.init("SYNC_UNAVAILABLE", "ImageFlow has to know first whether this folder is the book it knows, or a copy. Ask the user to click “Which book is this?” in the status bar.")
        case .convertedElsewhere: self.init("SYNC_UNAVAILABLE", AgentSyncState.convertedElsewhere)
        case .waitingForUser: self.init("EDIT_IN_PROGRESS", "The user has something open in this book. Retry when they have finished.")
        case .stuck(let cause, _): self.init("SYNC_FAILED", "The last sync could not be finished, so the book may be partly updated. " + cause.localizedDescription)
        case .templateMissing: self.init("SYNC_FAILED", SyncEngineError.templateMissing.localizedDescription)
        case .failed(let reason): self.init("SYNC_FAILED", reason)
        // It has got there by other ways since.
        case .notYetKnown, .inSync, .diverged: self.init("REVISION_CONFLICT", "The book or its sync has changed meanwhile, and nothing was decided. Call resolve_sync_conflicts with dryRun: true to see how it stands.")
        }
    }
}
extension ConflictChoices {
    /// A side for each conflict by its name, as the user's sheet has it. Without the user no text or file of this Mac is given up without a copy, whatever `keepBackup` says.
    init(_ divergence: SyncDivergence, _ asked: ResolveSyncConflictsArguments) {
        self.init(divergence, everywhere: asked.defaultSide.side)
        for conflict in divergence.conflicts { if let side = asked.choices?[conflict.id] { choose(side.side, for: conflict.id) } }
        if let keeps = asked.keepBackup { keepsCopy = keeps || givesUpContent }
    }
}
extension ResolveSyncConflictsResult {
    fileprivate mutating func take(_ decision: ConflictResolver.Decision) {
        (pushed, pulled, changed) = (decision.pushed, decision.pulled.last, !decision.changed.isEmpty)
    }
}
