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
    private struct Pending {
        let answer: ConflictAnswer
        /// The one it was given for.
        let seen: SyncDivergence.ID
        var tries = 0, waitsForUser = false
        /// `BookSyncStatus.syncs` when the storage failed: only a sync that ended after that says anything new.
        var after = 0
    }
    private let scheduler: SyncScheduler, book: OpenBookID
    private var pending: Pending?, isRunning = false
    /// How often the storage may fail for a decision while the syncs in between go well.
    static let mostTries = 5

    public init(_ scheduler: SyncScheduler, _ book: OpenBookID) { (self.scheduler, self.book) = (scheduler, book) }

    /// A decision waits to be carried out, or is being.
    public var isPending: Bool { pending != nil }
    /// The user has changed their mind.
    public func forget() { pending = nil }

    /// Takes the place of a decision that still waits.
    public func answer(_ answer: ConflictAnswer, to divergence: SyncDivergence) async -> End {
        pending = Pending(answer: answer, seen: divergence.id)
        return await carryOut(divergence)
    }
    /// Goes on with a decision that waits. nil when there is none, or it is to wait on. `userIsDone`: nothing is open in the book that a version would wait for.
    public func goOn(userIsDone: Bool) async -> End? {
        guard let waiting = pending, !isRunning, let status = await scheduler.status(of: book), pending?.seen == waiting.seen, !isRunning else { return nil }
        switch status.state {
        case .diverged(let now):
            guard !status.isSyncing, waiting.waitsForUser ? userIsDone : status.syncs > waiting.after else { return nil }
            return await carryOut(now)
        // Joined already: on another Mac, or here in a sync that was cut off after it had sent the merge.
        case .inSync:
            guard !status.isSyncing else { return nil }
            pending = nil
            return .inSync(copies: status.conflictCopies)
        case .off, .deleted, .unavailable, .needsUpdate, .question, .stuck, .templateMissing:
            pending = nil
            return .over
        // A sync that goes well says more.
        case .notYetKnown, .waitingForNetwork, .waitingForUser, .signInNeeded, .storageFull, .remoteBehind, .failed: return nil
        }
    }

    private func carryOut(_ first: SyncDivergence) async -> End {
        guard !isRunning else { return .over }
        isRunning = true
        defer { isRunning = false }
        var now = first, copies: [URL] = []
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
            case .deleted, .remoteBehind, .question, .stuck, .off:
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
            return .tookIn(copies: copies + status.conflictCopies.filter { !copies.contains($0) }, error.localizedDescription)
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
