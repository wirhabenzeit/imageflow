import Foundation
import ImageFlowBook
import ImageFlowBookCore
import Synchronization

/// The one way to edit an open book: whoever wants a change, page or panel, asks here.
///
/// Edits are carried out one at a time, in the order in which `submit` was called, each to its end before the next begins. An
/// edit is committed in memory when it is answered; the session saves it by itself. Each `submit` is an edit, and once it is answered nothing is kept of it here: that a
/// page asks for the same edit twice is a matter of who talks to the page (`PageEditLog` of ImageFlowOpenBook).
///
/// Changes that do not come from here, such as another program's, reach the app by `BookSession.events`, and the follower with all others by
/// `follow`. An edit then simply meets a newer book.
///
/// **Closing** is the session's (`BookSession.close`, `prepareToClose`, `closeAll`), which first waits for the edits submitted before. One submitted later
/// waits for what becomes of the book: it is carried out if the book stays open, and else refused as `EditRefusal.closed`.
public final class EditQueue: Sendable {
    let session: BookSession
    let rules: SwiftBookRules

    private struct State {
        /// The newest edit, until it has its answer: a finished one would keep the books in its answer for as long as nobody edits.
        var last: Task<EditOutcome, Never>?
        /// How many have no answer yet.
        var waiting = 0
        /// The last books that edits met or left, the newest last (`StaleRule.applyBeside`). The session's history keeps their files anyway.
        var books: [BookSnapshot] = []
        var asksConversion: (@Sendable () async throws -> Bool)?
    }
    private let state = Mutex(State())
    /// Whether an edit is kept for the next one to wait for.
    var keepsLast: Bool { state.withLock { $0.last != nil } }
    /// How many edits that were submitted have no answer yet.
    var waiting: Int { state.withLock { $0.waiting } }
    var knownBooks: Int { state.withLock { $0.books.count } }
    func known(_ revision: BookRevision) -> BookSnapshot? { state.withLock { state in state.books.last { $0.revision == revision } } }
    /// Whether the first of these books is an older one than the second. False if one of them is not among those that can be compared.
    public func isKnown(_ revision: BookRevision, before later: BookRevision) -> Bool {
        state.withLock { state in
            guard let first = state.books.firstIndex(where: { $0.revision == revision }), let second = state.books.firstIndex(where: { $0.revision == later }) else { return false }
            return first < second
        }
    }
    private func remember(_ commit: BookCommit) {
        state.withLock { state in
            for book in [commit.before, commit.snapshot] where !state.books.contains(where: { $0.revision == book.revision }) { state.books.append(book) }
            if state.books.count > 16 { state.books.removeFirst(state.books.count - 16) }
        }
    }

    /// `rules` are those the session was opened with.
    public init(_ session: BookSession, rules: SwiftBookRules) {
        (self.session, self.rules) = (session, rules)
        session.waitBeforeClosing { [weak self] in await self?.editsSubmitted() }
        session.holdBackSync { [weak self] in (self?.waiting ?? 0) > 0 }
    }

    // MARK: Editing

    /// Puts an edit in the queue; its place is taken when this returns. The edit is carried out whether or not anyone waits for the answer.
    /// `terms`: for a sender who may change their mind until the edit is made.
    @discardableResult
    public func submit(_ request: EditRequest, terms: EditTerms = EditTerms()) -> EditAnswer {
        state.withLock { state in
            let task = Task { [before = state.last] in
                _ = await before?.value
                let outcome = await self.carryOut(request, terms)
                self.state.withLock { state in
                    state.waiting -= 1
                    // Each waits for the one before, so the last one is answered last.
                    if state.waiting == 0 { state.last = nil }
                }
                return outcome
            }
            state.waiting += 1
            state.last = task
            return EditAnswer(task)
        }
    }

    /// `submit`, and waits for the answer. An edit that a book of formats 1 to 7 refuses, as nobody has said yet whether it may be converted, asks that (`onConversion`), and is carried out after all
    /// if it may. No edit waits in the queue for the user meanwhile. `asks`: false for a sender who is not the user.
    ///
    /// It runs where its sender does, so that edits a sender makes one after the other take their places in that order: from threads of their own a value could win over the one that was set after it.
    public func request(_ request: EditRequest, terms: EditTerms = EditTerms(), asks: Bool = true, isolation: isolated (any Actor)? = #isolation) async -> EditOutcome {
        let outcome = await submit(request, terms: terms).value
        guard asks, case .refused(let refusal) = outcome, refusal.code == EditRefusal.conversionRequired, let ask = state.withLock({ $0.asksConversion }) else { return outcome }
        do { guard try await ask() else { return outcome } } catch { return .refused(EditRefusal(error)) }
        // It has changed nothing so far.
        return await submit(request, terms: terms).value
    }
    /// Asks the user whether the book may be converted, and has it done. Returns whether it can be edited now; throws why it cannot, if that is another reason than that nobody has answered.
    public func onConversion(_ ask: @escaping @Sendable () async throws -> Bool) { state.withLock { $0.asksConversion = ask } }

    private func carryOut(_ request: EditRequest, _ terms: EditTerms) async -> EditOutcome {
        do {
            guard let commit = try await commit(request, terms) else {
                let now = await session.current
                return .unchanged(now.snapshot.revision, now.history, messages: [])
            }
            remember(commit)
            if commit.paths.isEmpty { return .unchanged(commit.snapshot.revision, commit.history, messages: commit.report.unchanged) }
            let needsReload = await FollowerBook.needsReload(commit.paths, from: commit.before, to: commit.snapshot, rules)
            return .applied(AppliedEdit(follower: FollowerBook(commit.snapshot, commit.history, number: commit.number, needsReload: needsReload), report: commit.report, checkpoint: commit.checkpoint))
        } catch { return .refused(EditRefusal(error)) }
    }

    /// nil when there is nothing to undo or repeat. An edit chosen against an older book is judged here (`EditRequest.StaleRule`). The session gets the revision
    /// for which that was done, and compares it when it is the edit's turn there.
    private func commit(_ request: EditRequest, _ terms: EditTerms) async throws -> BookCommit? {
        var beside: BookRevision?
        while true {
            do {
                let revision: BookRevision
                if let beside { revision = beside } else { revision = try await self.revision(for: request) }
                switch request.edit {
                case .undo: return try await session.undo(basedOn: revision, context: request.context)
                case .redo: return try await session.redo(basedOn: revision, context: request.context)
                case .operations(let operations):
                    return try await session.apply(BookEdit(.operations(operations), label: request.label), basedOn: revision, context: request.context, terms: terms)
                case .text(let id, let contents):
                    return try await session.apply(BookEdit(.text(id, contents: contents), label: request.label), basedOn: revision, context: request.context, terms: terms)
                }
            } catch BookError.staleRevision where request.ifStale == .applyBeside {
                beside = try await self.revision(beside: request)
                if beside == nil { throw BookError.staleRevision }
            } catch BookError.staleRevision where request.ifStale != .refuse {
                // Something besides this queue changed the book just now. Once more, with the new one.
                continue
            } catch BookError.closed {
                // Nothing was changed. If the book stays open after all, as when the user does not quit, the edit counts.
                guard await session.takesEdits() else { throw BookError.closed }
            }
        }
    }
    /// The book the edit may be carried out on.
    private func revision(for request: EditRequest) async throws -> BookRevision {
        if request.ifStale == .refuse || request.ifStale == .applyBeside { return request.basedOn }
        let now = await session.current.snapshot
        if case .applyIf(let expectation) = request.ifStale, try await !expectation.isMet(in: rules.loaded(now)) { throw PlaceChanged() }
        if case .applyIfEmpty = request.ifStale, try await !rules.loaded(now).spreads.isEmpty { throw NotEmpty() }
        return now.revision
    }

    /// What these operations would do to the book as it is after the edits submitted so far, by the rules that would carry them out. Changes nothing. Throws an `EditRefusal`, or a `CancellationError` for a caller who gave up.
    public func plan(_ operations: [EditOperation], context: @Sendable (BookSnapshot) async -> RulesContext = { _ in RulesContext() }) async throws -> (report: EditReport, book: BookSnapshot) {
        await editsSubmitted()
        let now = await session.current.snapshot
        do {
            let change = try await rules.apply(BookEdit(.operations(operations)), to: now, context: context(now))
            return (change.report, now)
        } catch let error as CancellationError { throw error } catch { throw EditRefusal(error) }
    }

    /// `book` as it would be after these operations, which it does not get. Throws as `plan` does. `template`: what the template is taken to declare, instead of what it does.
    public func draft(_ operations: [EditOperation], of book: BookSnapshot, context: RulesContext, by template: DefaultFormatDeclarations? = nil) async throws -> (report: EditReport, book: BookSnapshot) {
        do {
            let rules = template.map { SwiftBookRules(template: $0) } ?? rules
            let change = try await rules.apply(BookEdit(.operations(operations)), to: book, context: context)
            return (change.report, book.applying(change))
        } catch let error as CancellationError { throw error } catch { throw EditRefusal(error) }
    }

    /// What New Spread adds behind this one, in the book after the edits submitted so far. nil if nothing fits there, or the spread is gone.
    public func newSpread(behind spread: String) async throws -> EditOperation? {
        await editsSubmitted()
        return try await rules.loaded(session.current.snapshot).newSpread(behind: ExactString(spread))
    }

    /// What an empty book can start with; nil if it has spreads.
    public func firstSpreads() async throws -> FirstSpreads? {
        await editsSubmitted()
        let book = try await rules.loaded(session.current.snapshot)
        guard book.spreads.isEmpty else { return nil }
        return FirstSpreads(opening: book.openingSpreads, layouts: book.firstLayouts.compactMap { layout in
            book.firstSpread(layout.id).map { .init(label: layout.label, operation: $0) }
        })
    }

    /// What a layout change set aside on a sheet, and of which book that is; nil if the sheet is gone.
    public func keptContent(of sheet: String) async throws -> (content: KeptContent, revision: BookRevision)? {
        let now = await session.current.snapshot
        return try await rules.loaded(now).keptContent(of: ExactString(sheet)).map { ($0, now.revision) }
    }

    /// The book as it is now, with what the template declares, for what a panel shows of it.
    public func book() async throws -> (book: LiveBook, snapshot: BookSnapshot) {
        let now = await session.current.snapshot
        return (try await rules.loaded(now), now)
    }

    /// What the list of sheets shows of the book as it is now, and which book that is.
    public func sheets() async throws -> (list: SheetList, facts: BookFacts, number: Int, revision: BookRevision) {
        let now = await session.current
        let book = try await rules.shown(now.snapshot)
        return (book.sheetList, book.facts, now.number, now.snapshot.revision)
    }

    /// The photos, texts and files of the book as it is now, and where it uses them.
    public func sources() async throws -> (sources: BookSources, book: BookSnapshot) {
        let now = await session.current.snapshot
        return (try await rules.sources(now), now)
    }

    private func editsSubmitted() async {
        let before: Task<EditOutcome, Never>? = state.withLock { $0.last }
        _ = await before?.value
    }

    // MARK: The book as it is

    /// All the follower has to be sent, in order: edits, Undo, what another program changed, a decided conflict. Answers to edits reach their callers in
    /// any order, so it is not fed from those.
    ///
    /// Each call is a listener of its own; they come and go. It begins with the book as it is, with a reload. One that is behind gets the
    /// latest book only, which needs a reload if one it missed did.
    public func follow() -> FollowerBooks { FollowerBooks(session.updates, rules) }

    /// The book as it is now, always with a reload.
    public func current() async -> FollowerBook {
        let now = await session.current
        return FollowerBook(now.snapshot, now.history, number: now.number, needsReload: true)
    }

    /// Saves, with every edit that was in the queue before, and returns when the disk has them: before an export or a book check, which read
    /// the folder. An edit that follows may be saved with them or not; `BookSaved.revision` is what the disk has. Throws as
    /// `BookSession.save` does; `limit` is the time for the save, after the edits. While the book is prepared to close, edits submitted since wait, and this with them.
    @discardableResult
    public func saveNow(within limit: TimeInterval? = nil) async throws -> BookSaved {
        await editsSubmitted()
        return try await session.save(within: limit)
    }
}

/// The ways to start a book that has no spread.
public struct FirstSpreads: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let label: String, operation: EditOperation
    }
    /// The spreads the template declares for a new book, as one batch.
    public let opening: [EditOperation]
    /// Or one empty spread, with any layout that can be the first.
    public let layouts: [Choice]
}

/// The answer to an edit, for everybody who waits for it. Nobody can take the edit back here.
public struct EditAnswer: Sendable {
    private let task: Task<EditOutcome, Never>
    fileprivate init(_ task: Task<EditOutcome, Never>) { self.task = task }

    public var value: EditOutcome { get async { await task.value } }
}

/// One listener of `EditQueue.follow`, for `for await`, or call by call.
public final class FollowerBooks: AsyncSequence, AsyncIteratorProtocol, Sendable {
    public typealias Element = FollowerBook
    private let updates: BookUpdates
    let rules: SwiftBookRules
    init(_ updates: BookUpdates, _ rules: SwiftBookRules) { (self.updates, self.rules) = (updates, rules) }

    /// Waits for a book the listener has not had. nil when the book is closed, and when the waiting task is cancelled; then another task can go on
    /// with the same listener and misses nothing.
    public func next() async -> FollowerBook? {
        guard let update = await updates.next() else { return nil }
        var needsReload = update.steps == nil
        for step in update.steps ?? [] where !needsReload {
            needsReload = await FollowerBook.needsReload(step.paths, from: step.before, to: step.after, rules)
        }
        return FollowerBook(update.snapshot, update.history, number: update.number, needsReload: needsReload, passed: update.steps?.dropLast().map(\.after))
    }
    public func makeAsyncIterator() -> FollowerBooks { self }
}
