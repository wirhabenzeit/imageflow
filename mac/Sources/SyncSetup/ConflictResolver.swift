import Foundation
import ImageFlowBookCore
import ImageFlowSync
import ImageFlowSyncSchedule

/// What is to become of the versions of a divergence, as a user or an agent has decided it.
public enum ConflictAnswer: Sendable {
    /// They are joined.
    case merge(ConflictChoices)
    /// This Mac's version becomes a book of its own, and this one goes on with the version named; nil when there is only one.
    case keepBoth(goingOnWith: SyncDivergence.Version.ID?)
}

/// Carries out decisions about the divergences of one open book, and keeps a decision that cannot be carried out yet: the user has something open in the book, or the storage cannot be
/// reached. Whoever shows the book calls `goOn` when that may have changed.
///
/// A decision is about what the user has seen. When the book or the remote has changed by the time it can be carried out, choices still hold if both versions of all that is in question are
/// what they were. Keep Both is about whole versions, so it holds only for just these. Else nothing is decided, and the divergence as it is now comes back, to be asked about.
public actor ConflictResolver {
    public enum End: Sendable {
        /// `copies`: the versions that were kept beside the book.
        case inSync(copies: [URL])
        /// Something that the decision is not about.
        case asks(SyncDivergence, copies: [URL])
        /// The decision is kept until the user has finished what is open in the book.
        case waitsForUser
        /// The decision is kept until the storage answers again, and why it does not.
        case waitsForStorage(String)
        /// The book has taken the decision in, and why it is not sent yet. The next sync does the rest.
        case tookIn(copies: [URL], String)
        /// The decision could not be carried out, and is given up. The book is as it was.
        case failed(any Error)
        /// The book does not wait for a decision any more: it was closed, or how it stands is in its status.
        case over
    }
    public enum Decider: Sendable { case user, agent }
    /// Why an agent may not decide now. The user goes first, and no two decide at once.
    public enum Refusal: Error, Equatable, Sendable {
        /// The window asks the user just now.
        case userIsChoosing
        /// What the user has decided waits, or is being carried out.
        case userHasChosen
        /// The decision of an agent is being carried out.
        case isRunning
    }
    /// What came of a decision. `pulled`, `pushed` and `changed` are those of its syncs (`SyncOutcome`), as far as one ended.
    public struct Decision: Sendable {
        public fileprivate(set) var end: End
        public fileprivate(set) var pulled: [String] = [], pushed: [String] = [], changed: Set<String> = []
        /// The conflicts as they were settled (`SyncOutcome.settled`).
        public fileprivate(set) var settled: [MergeConflict] = []
        /// What was decided: this Mac's version makes room for another as a whole, or a text or file of it does.
        public fileprivate(set) var isKeepBoth = false, givesUpContent = false
        /// The book had synced by the time the decision could be carried out: the conflicts were resolved elsewhere, or by a sync that was cut off.
        public fileprivate(set) var wasSettled = false

        fileprivate init(end: End) { self.end = end }
        /// The versions that were kept beside the book.
        public var copies: [URL] {
            switch end {
            case .inSync(let copies), .asks(_, let copies), .tookIn(let copies, _): return copies
            case .waitsForUser, .waitsForStorage, .failed, .over: return []
            }
        }
        /// The decision has changed the book, or how it stands with the remote, whatever came after that.
        public var isInBook: Bool {
            switch end {
            case .inSync, .tookIn: return !wasSettled
            case .asks, .waitsForUser, .waitsForStorage, .failed, .over: return !pulled.isEmpty || !changed.isEmpty
            }
        }
    }
    private struct Pending {
        let by: Decider
        let answer: ConflictAnswer
        /// The one it was given for.
        let seen: SyncDivergence.ID
        var tries = 0, waitsForUser = false
        /// `BookSyncStatus.syncs` when the storage failed: only a sync that ended after that says anything new.
        var after = 0
    }
    private let scheduler: SyncScheduler, book: OpenBookID
    private var pending: Pending?, isRunning = false, userIsChoosing = false
    private var made = Decision(end: .over), copiesBefore: [URL] = []
    /// How often the storage may fail for a decision while the syncs in between go well.
    static let mostTries = 5

    public init(_ scheduler: SyncScheduler, _ book: OpenBookID) { (self.scheduler, self.book) = (scheduler, book) }

    /// A decision waits to be carried out, or is being.
    public var isPending: Bool { pending != nil }
    /// The user is about to be asked, until `answer` or `userChoseNothing`. A decision that still waits, theirs or an agent's, is forgotten: they decide anew. False while one is being
    /// carried out, which the user is not to be asked about.
    public func userChooses() -> Bool {
        guard !isRunning else { return false }
        (pending, userIsChoosing) = (nil, true)
        return true
    }
    public func userChoseNothing() { userIsChoosing = false }

    /// The user's answer. Takes the place of a decision that still waits.
    public func answer(_ answer: ConflictAnswer, to divergence: SyncDivergence) async -> End {
        userIsChoosing = false
        pending = Pending(by: .user, answer: answer, seen: divergence.id)
        return await carryOut(divergence)
    }
    /// The same for an agent, whose decision takes the place only of one of an agent. Nothing separates the question whether it may from the beginning.
    public func agentAnswers(_ answer: ConflictAnswer, to divergence: SyncDivergence) async throws -> Decision {
        try agentMayDecide()
        pending = Pending(by: .agent, answer: answer, seen: divergence.id)
        made.end = await carryOut(divergence)
        return made
    }
    public func agentMayDecide() throws {
        if userIsChoosing { throw Refusal.userIsChoosing }
        if pending?.by == .user { throw Refusal.userHasChosen }
        if isRunning { throw Refusal.isRunning }
    }
    /// Goes on with a decision that waits. nil when there is none, or it is to wait on. `userIsDone`: nothing is open in the book that a version would wait for.
    public func goOn(userIsDone: Bool) async -> End? { await goOnWithDecision(userIsDone: userIsDone)?.decision.end }
    /// The same, and whose decision it was.
    public func goOnWithDecision(userIsDone: Bool) async -> (decision: Decision, by: Decider)? {
        let by = pending?.by
        guard let by, let end = await goOnWaiting(userIsDone) else { return nil }
        made.end = end
        return (made, by)
    }
    private func goOnWaiting(_ userIsDone: Bool) async -> End? {
        guard let waiting = pending, !isRunning, let status = await scheduler.status(of: book), pending?.seen == waiting.seen, pending?.by == waiting.by, !isRunning else { return nil }
        switch status.state {
        case .diverged(let now):
            guard !status.isSyncing, waiting.waitsForUser ? userIsDone : status.syncs > waiting.after else { return nil }
            return await carryOut(now)
        // Joined already: on another Mac, or here in a sync that was cut off after it had sent the merge.
        case .inSync:
            guard !status.isSyncing else { return nil }
            pending = nil
            made = Decision(end: .over)
            made.wasSettled = true
            return .inSync(copies: status.conflictCopies)
        case .off, .deleted, .unavailable, .needsUpdate, .question, .convertedElsewhere, .stuck, .templateMissing:
            pending = nil
            made = Decision(end: .over)
            return .over
        // A sync that goes well says more.
        case .notYetKnown, .waitingForNetwork, .waitingForUser, .signInNeeded, .storageFull, .remoteBehind, .failed: return nil
        }
    }

    private func carryOut(_ first: SyncDivergence) async -> End {
        guard !isRunning else { return .over }
        isRunning = true
        defer { isRunning = false }
        made = Decision(end: .over)
        switch pending?.answer {
        case .merge(let choices)?: made.givesUpContent = choices.givesUpContent
        case .keepBoth?: made.isKeepBoth = true
        case nil: break
        }
        var now = first, copies: [URL] = []
        copiesBefore = await scheduler.status(of: book)?.conflictCopies ?? []
        // Each time round the book or the remote has changed since the divergence was found.
        for _ in 0..<4 {
            guard let pending else { return .over }
            let outcome: SyncOutcome
            do {
                switch pending.answer {
                case .merge(let choices):
                    guard choices.decides(now) else { return ask(now, copies) }
                    outcome = try await scheduler.resolve(book, now.id, choices: choices.merge(for: now), keepingCopy: choices.keepsCopy)
                case .keepBoth(let version):
                    guard now.id == pending.seen, now.versions.count < 2 || now.versions.contains(where: { $0.id == version }) else { return ask(now, copies) }
                    outcome = try await scheduler.keepBoth(book, now.id, goingOnWith: now.versions.count < 2 ? nil : version)
                }
            } catch { return await failed(error, now.id, copies) }
            made.pulled += outcome.pulled
            made.pushed += outcome.pushed
            made.changed.formUnion(outcome.changed)
            made.settled = outcome.settled
            for copy in outcome.conflictCopies where !copies.contains(copy) { copies.append(copy) }
            switch outcome.result {
            case .diverged(let next):
                // It was done: what is left is between the version the book has now and the others of the remote.
                if case .keepBoth = pending.answer, !outcome.pulled.isEmpty { return ask(next, copies) }
                // Nothing has changed: there is more to decide than was, or something else than what was seen.
                if next.id == now.id { return ask(next, copies) }
                now = next
            case .inSync:
                self.pending = nil
                return .inSync(copies: copies)
            case .deleted, .remoteBehind, .question, .convertedElsewhere, .stuck, .off:
                self.pending = nil
                return .over
            }
        }
        return ask(now, copies)
    }
    private func ask(_ now: SyncDivergence, _ copies: [URL]) -> End {
        pending = nil
        return .asks(now, copies: copies)
    }
    private func failed(_ error: any Error, _ divergence: SyncDivergence.ID, _ copies: [URL]) async -> End {
        let status = await scheduler.status(of: book)
        guard var pending else { return .over }
        if let status, status.decided == divergence {
            self.pending = nil
            // Those of now, as far as that can be told: one that was made before may serve again.
            let all = copies + status.conflictCopies.filter { !copies.contains($0) }, new = all.filter { !copiesBefore.contains($0) }
            return .tookIn(copies: new.isEmpty ? all : new, error.localizedDescription)
        }
        switch error {
        case SyncEngineError.heldBack:
            pending.waitsForUser = true
            self.pending = pending
            return .waitsForUser
        case is CancellationError, SyncScheduleError.notOpen:
            self.pending = nil
            return .over
        default: break
        }
        let mayPass: Bool
        switch (error as? SyncStoreError)?.kind {
        case .offline?, .unavailable?, .failed?: mayPass = true
        default: mayPass = error as? SyncEngineError == .neverAtRest
        }
        pending.tries += 1
        guard mayPass, pending.tries < Self.mostTries else {
            self.pending = nil
            return .failed(error)
        }
        (pending.waitsForUser, pending.after) = (false, status?.syncs ?? 0)
        self.pending = pending
        return .waitsForStorage(error.localizedDescription)
    }
}

extension ConflictResolver.Decision {
    /// What the book's window says of a decision of an agent, which nobody else tells the user of; nil while there is nothing to say.
    public var words: String? {
        let place = copies.isEmpty ? "" : " Kept beside the book: " + copies.map(\.lastPathComponent).joined(separator: ", ") + "."
        if wasSettled {
            if case .inSync = end { return "The conflicts of this book have been resolved." + place }
            return nil
        }
        if isInBook {
            let what: String
            if isKeepBoth { what = "An agent has replaced this book with the version of another Mac." } else {
                what = "An agent has resolved the conflicts of this book." + (givesUpContent ? " Texts or files of this Mac were replaced." : "")
            }
            if case .asks = end { return what + place + " There is more to decide." }
            return what + place
        }
        switch end {
        case .asks: return "What an agent chose for the conflicts was not carried out, as the book has changed since." + place
        case .failed(let error): return "What an agent chose for the conflicts could not be carried out. " + error.localizedDescription
        case .inSync, .tookIn, .waitsForUser, .waitsForStorage, .over: return nil
        }
    }
}
