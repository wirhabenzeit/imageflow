import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// The one way to edit an open book: whoever wants a change, page or panel, asks here.
///
/// Edits are carried out one at a time, in the order in which `submit` was called, each to its end before the next begins. An
/// edit is committed in memory when it is answered; the session saves it by itself.
///
/// Changes that do not come from here, such as another program's, reach the app by `BookSession.events`. An edit then simply meets a newer book.
public final class EditQueue: @unchecked Sendable {
    private let session: BookSession
    private let rules: SwiftBookRules

    /// Each committed edit once, in order, also when the request was repeated or nobody waited for the answer. This, and not the answers,
    /// is what the follower is fed from: answers reach their callers in any order. For one listener; one that is behind may leave out books, but
    /// not the reloads they needed (`FollowerBook.insteadOf`). Edits wait for it in memory. Ends with the queue.
    public let applied: AsyncStream<AppliedEdit>
    private let report: AsyncStream<AppliedEdit>.Continuation

    private let lock = NSLock()
    /// All below only with `lock`.
    private var last: Task<EditOutcome, Never>?
    private var answers: [OperationID: Task<EditOutcome, Never>] = [:]
    /// Those that have their answer, in order.
    private var answered: [OperationID] = []
    /// Requests whose answers, with the bytes in them, were given up.
    private var forgotten: Set<OperationID> = []
    private let maximumAnswers: Int

    /// `rules` are those the session was opened with. `maximumAnswers`: how many are kept for repeated requests. The session's history keeps
    /// the files of about as many states anyway.
    public init(_ session: BookSession, rules: SwiftBookRules, maximumAnswers: Int = 100) {
        (self.session, self.rules, self.maximumAnswers) = (session, rules, maximumAnswers)
        (applied, report) = AsyncStream<AppliedEdit>.makeStream()
    }
    deinit { report.finish() }

    // MARK: Editing

    /// Puts an edit in the queue; its place is taken when this returns. The edit is carried out whether or not anyone waits for the answer.
    /// A request whose id came before gets the answer of the first, and changes nothing.
    @discardableResult
    public func submit(_ request: EditRequest) -> Task<EditOutcome, Never> {
        lock.withLock {
            let id = request.operationID
            if let known = answers[id] { return known }
            if forgotten.contains(id) {
                return Task { .refused(EditRefusal(EditRefusal.answered, "ImageFlow has already dealt with this change.")) }
            }
            let task = Task { [last] in
                _ = await last?.value
                let outcome = await self.carryOut(request)
                self.finish(id)
                return outcome
            }
            (answers[id], last) = (task, task)
            return task
        }
    }

    public func request(_ request: EditRequest) async -> EditOutcome { await submit(request).value }

    private func finish(_ id: OperationID) {
        lock.withLock {
            answered.append(id)
            guard answered.count > maximumAnswers else { return }
            let oldest = answered.removeFirst()
            answers[oldest] = nil
            forgotten.insert(oldest)
        }
    }

    private func carryOut(_ request: EditRequest) async -> EditOutcome {
        do {
            guard let commit = try await commit(request) else {
                let now = await session.current
                return .unchanged(now.snapshot.revision, now.history)
            }
            let history = await session.current.history
            if commit.paths.isEmpty { return .unchanged(commit.snapshot.revision, history) }
            let edit = AppliedEdit(follower: FollowerBook(commit.snapshot, needsReload: await needsReload(commit)), history: history)
            report.yield(edit)
            return .applied(edit)
        } catch { return .refused(EditRefusal(error)) }
    }

    /// nil when there is nothing to undo or repeat.
    private func commit(_ request: EditRequest) async throws -> BookCommit? {
        while true {
            let revision = try await revision(for: request)
            switch request.edit {
            case .undo: return try await session.undo(context: request.context)
            case .redo: return try await session.redo(context: request.context)
            case .operations(let operations):
                do {
                    return try await session.apply(EditRequest.commands(operations, label: request.label), basedOn: revision, context: request.context)
                } catch BookError.staleRevision {
                    // Something besides this queue changed the book just now: its rule decides again.
                    continue
                }
            }
        }
    }

    /// The book an edit is applied to, or a refusal: the place where an edit chosen against an older book is judged.
    private func revision(for request: EditRequest) async throws -> BookRevision {
        let now = await session.current.snapshot.revision
        if request.basedOn != now, case .refuse = request.ifStale { throw BookError.staleRevision }
        return now
    }

    /// If the rules cannot say what changed, everything is read again. The edit is committed all the same.
    private func needsReload(_ commit: BookCommit) async -> Bool {
        guard let (old, new) = try? await rules.books(commit.before, commit.snapshot) else { return true }
        return FollowerBook.needsReload(commit.paths, from: old, to: new)
    }

    // MARK: The book as it is

    /// The book for a service that has not followed it so far, or after a change that did not come from this queue: always with a reload.
    public func current() async -> FollowerBook { FollowerBook(await session.current.snapshot, needsReload: true) }

    /// Saves, with every edit that was in the queue before, and returns when the disk has them: before an export or a book check, which read
    /// the folder. An edit that follows may be saved with them or not; `BookSaved.revision` is what the disk has. Throws as
    /// `BookSession.save` does; `limit` is the time for the save, after the edits.
    @discardableResult
    public func saveNow(within limit: TimeInterval? = nil) async throws -> BookSaved {
        let before = lock.withLock { last }
        _ = await before?.value
        return try await session.save(within: limit)
    }
}
