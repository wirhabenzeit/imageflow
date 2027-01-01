import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCheck
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowPictures
import ImageFlowTemplateCompiler
import Synchronization

/// Who calls.
public struct AgentCaller: Sendable {
    public let name: String
    /// Of the connection: the same for all calls by it.
    public let session: String
    public init(name: String, session: String) { (self.name, self.session) = (name, session) }
}

/// What the tools have to ask the app about the window of a book.
public protocol AgentWindow: Sendable {
    /// Whether the user is in the middle of something.
    func state() async -> WindowState
    /// The sizes and captions of the photos' originals, for `replace_source`.
    func originals(of book: BookSnapshot) async -> RulesContext
    /// What the template declares as it is now. Waits while it is being read.
    func template() async -> AgentTemplate
    /// Of all photos of the book, by ID.
    func pictures() async -> [String: AgentPicture]
    /// What these files would be in the book, each as a source of this kind (`FileImport`). nil when the book is closed.
    func looking(at files: [String], as kind: FileSource.Kind, accept: [String], in book: BookSnapshot) async -> FileImport?
    /// What the template would declare with these files in place of its own or beside them, by their path in it, and where it is compiled then, for `drawing`. The book keeps its own.
    func template(with files: [String: Data]) async -> (template: AgentTemplate, bundle: URL?)
    /// What is wrong with the types of the template as it is now, or as it would be with these files.
    func types(with files: [String: Data]) async -> AgentTypes
    /// Whether the declarations that editors read in the template are this app's. nil when that cannot be said.
    func sdk() async -> AuthoringSDK.State?
    /// Makes the saved bundle of the template's packages anew. Whoever asks while that is under way gets the result of that one.
    func rebuildPackages() async throws -> PackageBuild
    /// Another number whenever the pages show something else besides the two files of the book: pictures, linked files, the template. nil where no book can be drawn.
    func looks() async -> Int?
    /// This book as its pages show it, in the state of the open book or in another. `fixture`: what marks it as a synthetic one, as JSON; it has the two photos of those.
    /// `template`: the compiled one to draw it with; nil for the book's own. Throws a `CheckDrawingFailure`.
    func drawing(of book: BookSnapshot, fixture: Data?, template: URL?) async throws -> any DrawnBook
}

/// An open book for the agents: what they change and look up of it. One for as long as the book is open, since it remembers their requests.
///
/// An agent's change is an edit like the user's: it goes through the `EditQueue`, and is a step of Undo. It is refused if it was chosen against an older book, or while the user
/// is editing the same sheet. Before the agent is told that it is done, it is on disk and in the history of saves, so a request sent again, even after a crash, is never done twice.
public actor AgentBook {
    private let handle: String
    let session: BookSession, queue: EditQueue
    let window: any AgentWindow
    let reference: AgentReference
    private let patience: Duration

    /// `handle` is what agents call the book by. `patience`: how long a change waits for a window that is busy.
    public init(_ handle: String, _ session: BookSession, _ queue: EditQueue, _ window: any AgentWindow, _ reference: AgentReference, patience: Duration = .seconds(30)) {
        (self.handle, self.session, self.queue, self.window, self.reference, self.patience) = (handle, session, queue, window, reference, patience)
    }

    // MARK: Revisions

    /// The last books whose revision an agent was told, to say what has changed since.
    private var told: [(revision: String, book: BookSnapshot)] = []

    /// What agents call this state of the book.
    public func revision(of book: BookSnapshot) -> String {
        if let known = told.last(where: { $0.book.revision == book.revision }) { return known.revision }
        let book = book.listed, revision = book.contents
        told.append((revision, book))
        if told.count > 8 { told.removeFirst() }
        return revision
    }
    /// Refuses a change that was chosen against another book: `revisionConflict` of desktop/authoring-service.ts.
    func expect(_ expected: String, _ book: BookSnapshot) throws {
        let old = told.last { $0.revision == expected }?.book, book = book.listed, current = revision(of: book)
        guard current != expected else { return }
        var changed: [String] = []
        if let old {
            let documents = Set(old.documents.keys).union(book.documents.keys).filter { old.documents[$0] != book.documents[$0] }
            let files = Set(old.resources.keys).union(book.resources.keys).filter { old.resources[$0] != book.resources[$0] }
            changed = documents.union(files).sorted()
        }
        var named = changed.prefix(5).joined(separator: ", ")
        if changed.count > 5 { named += " and \(changed.count - 5) more" }
        var details: [(String, AgentValue)] = [("currentRevision", AgentValue(.text(ExactString(current))))]
        if !changed.isEmpty { details.append(("changed", AgentValue(.list(changed.prefix(50).map { .text(ExactString($0)) })))) }
        throw AgentFailure("REVISION_CONFLICT", (changed.isEmpty ? "Inputs changed." : "Changed since that revision: \(named).") + " Inspect or check the book again before editing.", AgentMap(details))
    }

    /// Beside `writable`, which is about the folder: the format of the book, and why it cannot be edited as it is, if so. For `list_books` and the summary of `inspect_book`, where `format` is the
    /// print format.
    public func format() async -> [(String, AgentValue)] {
        let number: [(String, AgentValue)] = [("bookFormat", AgentValue(.number(Double(await session.bookFormat))))]
        guard let question = try? await session.bookToConvert(), !question.isAccepted else { return number }
        return number + [("editable", AgentValue(.bool(false))), ("notEditable", AgentValue(.text(question.isDeclined ? "CONVERSION_DECLINED" : "CONVERSION_REQUIRED")))]
    }

    // MARK: Reading

    var reported = ReportedFindings()
    /// Of the last check of the whole book (`AgentBook+Check.swift`).
    var baseline: Baseline?
    /// Whoever checks the book has the turn.
    let checks = Turns()
    private static let readingAttempts = 4

    /// What `make` makes of the book as it is now. Nothing waits for it: an edit that is made meanwhile is simply not in it. Only the template's files are not part of the
    /// session's snapshot, so if they change before the answer is there, it is made again.
    func read<Answer: Sendable>(_ make: @Sendable (BookReading) async throws -> Answer) async throws -> Answer {
        for attempt in 0..<Self.readingAttempts {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(150 * attempt)) }
            // The agent may have changed the template a moment ago.
            await session.checkOutside()
            let state = await session.current, template = await window.template()
            try Task.checkCancellation()
            guard await isTemplate(of: state.snapshot) else { continue }
            let answer = try await make(try await Self.reading(state, revision(of: state.snapshot), template))
            await session.checkOutside()
            if await isTemplate(of: state.snapshot) { return answer }
        }
        throw AgentFailure("SOURCE_CHANGED", "Template files changed while inspecting. Retry for current context.")
    }
    /// Not on the actor, where it would hold up an edit.
    private nonisolated static func reading(_ state: BookState, _ revision: String, _ template: AgentTemplate) async throws -> BookReading {
        do { return try BookReading(state, revision: revision, template) } catch let error as DocumentError { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
    }
    /// Whether the template still has the files it had in `book`.
    private func isTemplate(of book: BookSnapshot) async -> Bool {
        let isTemplate = { (path: String) in path.hasPrefix("template/") }
        return await session.current.snapshot.resources.filter { isTemplate($0.key) } == book.resources.filter { isTemplate($0.key) }
    }

    /// `sync`: what tells how the book syncs, for its summary.
    public func inspect(_ asked: InspectBookArguments, by client: AgentCaller, sync: AgentSync? = nil) async throws -> InspectBookResult {
        var result: InspectBookResult
        if asked.view == .elements { result = try await elements(asked) } else {
            result = try await read { [window, session] reading in
                let pictures = asked.view == .sources ? await window.pictures() : [:], locations = await session.sourceLocations
                return try BookInspector(asked: asked, reading: await self.drawn(reading, for: asked.project), pictures: pictures, locations: locations).result()
            }
        }
        if asked.view == .summary, case .editing(let editor) = await window.state() {
            result.activeEditor = .init(label: editor.label, spread: editor.spread, page: editor.page.flatMap(AgentPageSide.init), field: editor.field)
        }
        if asked.view == .summary { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + (await format())) }
        let syncState = asked.view == .summary ? await sync?.state() : nil
        if let state = syncState?.value { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + [("sync", state)]) }
        let findings = result.diagnostics, news = try reported.news(in: findings, for: client.session)
        result.diagnostics = news.listed
        if let unchanged = news.unchanged { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + [("diagnosticsUnchanged", unchanged)]) }
        try reported.remember(findings, for: client.session)
        if let syncState { await sync?.wasShown(syncState, to: client) }
        return result
    }

    public func context(_ asked: GetAuthoringContextArguments, by client: AgentCaller) async throws -> GetAuthoringContextResult {
        let context = AuthoringContext(asked: asked, reference: reference)
        if context.isAboutReference { return try context.result(root: await session.current.snapshot.folder.path) }
        var result = try await read { try context.result(await self.drawn($0, for: asked.project)) }
        if result.templateFiles != nil, let sdk = await window.sdk() { result.more = AgentMap(result.more.entries.map { ($0.key.text, $0.value) } + [("sdk", AuthoringContext.sdk(sdk))]) }
        try reported.remember(result.diagnostics ?? [], for: client.session)
        return result
    }

    // MARK: list_book_checkpoints

    public func checkpoints(_ asked: ListBookCheckpointsArguments) async throws -> ListBookCheckpointsResult {
        let history: SavedHistory
        do { history = try await session.savedHistory() } catch BookError.closed { throw AgentFailure.closed } catch { throw AgentFailure("AUTHORING_FAILED", error.localizedDescription) }
        return try SavedCheckpoints(history).list(asked)
    }

    // MARK: The tools that change the book

    /// Requests that were carried out, by their key.
    private var receipts: [String: Receipt] = [:]
    private struct Receipt {
        let request: any BookWrite
        var result: any WriteAnswer
        /// Of a change that is in the open book and could not be saved yet: what it came to if it is.
        var pending: Made?
    }
    private struct Made { let edit: AppliedEdit, result: any WriteAnswer, settle: (@Sendable () async -> Void)? }
    static let maximumReceipts = 1000

    /// The change before, which has its answer first.
    private var last = OneByOne()

    public func apply(_ request: ApplyBookChangesArguments, by client: AgentCaller) async throws -> ApplyBookChangesResult {
        guard request.dryRun else { return try await change(request, client) }
        let wish = Wish(), work = Task { try await plan(request, wish) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { wish.end() }
    }
    public func importSources(_ request: ImportSourcesArguments, by client: AgentCaller) async throws -> ImportSourcesResult { try await change(request, client) }
    public func renameSource(_ request: RenameSourceArguments, by client: AgentCaller) async throws -> RenameSourceResult { try await change(request, client) }

    /// Throws an `AgentFailure`, or a `CancellationError` when the calling task was cancelled before the change was made. One that was made is seen through whether or not
    /// anybody waits: it is saved, recorded, and its answer kept for the same request sent again.
    private func change<Request: BookWrite>(_ request: Request, _ client: AgentCaller) async throws -> Request.Answer {
        let wish = Wish(), work = last.attempt { try await self.carryOut(request, client, wish) }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { wish.end() }
    }

    private func carryOut<Request: BookWrite>(_ request: Request, _ client: AgentCaller, _ wish: Wish) async throws -> Request.Answer {
        try wish.check()
        guard await session.current.snapshot.bookID != nil else { throw AgentFailure.readOnly }
        // A change that the user discarded was never made, so the request is a new one: most likely it was chosen against another book than there is now.
        // The receipt stays: Undo brings the change back.
        if let receipt = receipts[request.idempotencyKey], !(await isDiscarded(receipt)) {
            guard receipt.request as? Request == request, var result = receipt.result as? Request.Answer else {
                throw AgentFailure("IDEMPOTENCY_CONFLICT", "This key was already used for a different request.")
            }
            do {
                if let made = receipt.pending { result = try await saved(made, of: request) }
                result.replayed = true
                return result
            } catch is Discarded {}
        }
        let arguments = try AgentValue(encoding: request).value
        let record = RequestRecord(Request.tool, key: request.idempotencyKey, arguments, client)
        // Before the revision, which the request itself changed if it was carried out.
        if let earlier = try await savedRequest(request.idempotencyKey) {
            let tool = earlier.mcp?["tool"]?.text?.text ?? ""
            let isKnown = tool == record.tool.rawValue || tool == Request.formerTool
            guard isKnown, earlier.mcp?["requestFingerprint"]?.text?.text == RequestRecord.fingerprint(tool, arguments) else {
                throw AgentFailure("IDEMPOTENCY_CONFLICT", "This key was already used for a different request in this book.", ["checkpointId": AgentValue(.text(ExactString(earlier.id)))])
            }
            return await replay(request, earlier)
        }
        guard receipts.count < Self.maximumReceipts else {
            throw AgentFailure("SESSION_LIMIT", "This book has taken 1000 write requests since it was opened. Close and reopen it for a new handle.")
        }
        return try await commit(request, record, wish)
    }

    private func savedRequest(_ key: String) async throws -> SavedCheckpoints.Checkpoint? {
        do { return SavedCheckpoints(try await session.savedHistory()).last(with: key) } catch BookError.closed { throw AgentFailure.closed } catch {
            // Without the history a request that is sent again could be carried out twice.
            throw AgentFailure("HISTORY_UNAVAILABLE", "Could not read the book history in its ImageFlow app data folder (\(error.localizedDescription)). No changes were made. "
                               + "Make the folder and its ledger.jsonl readable and writable, then retry.")
        }
    }
    /// The answer to a request that was carried out before the book was opened: `ledgerReplay` of desktop/authoring-service.ts.
    private func replay<Request: BookWrite>(_ request: Request, _ save: SavedCheckpoints.Checkpoint) async -> Request.Answer {
        let now = await session.current
        var result = request.replay(save, in: now.snapshot)
        result.notice = "This request was already committed at \(save.time) and was not applied again. The book may have changed since; inspect it before the next edit."
            + (save.mcp?["truncated"]?.isTrue == true ? " The recorded change list was shortened." : "")
        (result.checkpointId, result.requestFingerprint, result.replayed) = (.value(save.id), save.mcp?["requestFingerprint"]?.text?.text, true)
        return complete(result, now.snapshot, now.history)
    }
    /// With what every answer has: the book, the revision it is of, and its history.
    private func complete<Answer: WriteAnswer>(_ answer: Answer, _ book: BookSnapshot, _ history: BookHistoryState?) -> Answer {
        var answer = answer
        answer.revision = revision(of: book)
        answer.shorten(for: book)
        answer.tell("project", AgentValue(.text(ExactString(handle))))
        if let history { answer.tell(AgentHistory(undo: history.undo, redo: history.redo)) }
        return answer
    }

    /// What a round of `commit` ended with other than the edit.
    private enum Obstacle: Error { case busy(String) }

    private func commit<Request: BookWrite>(_ request: Request, _ record: RequestRecord, _ wish: Wish) async throws -> Request.Answer {
        let window = self.window
        /// Waited for outside the queue: what the window is busy with may be an edit of its own that waits there.
        @Sendable func ask(_ footprint: EditFootprint) async throws {
            switch await window.state() {
            case .free: return
            case .busy(let what): throw Obstacle.busy(what)
            case .editing(let editor): if !editor.allows(footprint) { throw editor.failure }
            }
        }
        let end = ContinuousClock.now + patience
        while true {
            try wish.check()
            let now = await session.current
            try expect(request.expectedRevision, now.snapshot)
            // An edit that cannot be saved is no use to the agent, who is only told of saved ones.
            if let problem = now.durability.problem {
                throw AgentFailure("AUTHORING_FAILED", "The book cannot be saved now, so no changes were made. " + [problem.localizedDescription, problem.recoverySuggestion].compactMap { $0 }.joined(separator: " "))
            }
            let judged = Judged(), completed = try request.completed(in: now.snapshot), footprint = completed.footprint
            do {
                try await ask(footprint)
                if let question = try await session.bookToConvert(), !question.isAccepted {
                    try await convert(question, request)
                    // The book as it is now.
                    continue
                }
                let edit: PreparedEdit<Request.Answer>
                switch try await completed.prepare(now.snapshot, WritePlace(session: session, window: window)) {
                case .done(let answer, isKept: false): return complete(answer, now.snapshot, nil)
                case .done(let answer, isKept: true): return unchanged(answer, now.snapshot, now.history, request, record)
                case .edit(let prepared): edit = prepared
                }
                let terms = EditTerms(origin: { report in
                    judged.report = report
                    // The user may have opened an editor while the edit waited for its turn.
                    do { try await ask(footprint) } catch {
                        judged.obstacle = error
                        throw error
                    }
                    return .agent(record: record.saved(report, sources: edit.sources), label: edit.savedAs)
                }, mayCommit: { try wish.check() })
                switch await queue.request(EditRequest(basedOn: edit.book.revision, edit: .operations(edit.operations), label: edit.label, context: edit.context), terms: terms, asks: false) {
                case .applied(let applied):
                    do { return try await done(applied, edit.answer(judged.report), edit.settle, request, record) } catch is Discarded { continue }
                case .unchanged(_, let history, _):
                    await edit.withdraw()
                    return unchanged(edit.answer(judged.report), now.snapshot, history, request, record)
                case .refused(let refusal):
                    await edit.withdraw()
                    try wish.check()
                    if let obstacle = judged.obstacle { throw obstacle }
                    // The book has changed since, which the next round looks into.
                    if refusal.code == EditRefusal.stale || refusal.code == EditRefusal.conversionRequired { continue }
                    try await explain(refusal)
                }
            } catch Obstacle.busy(let what) {
                try await pause(for: what, until: end)
            } catch is Overtaken { continue }
        }
    }
    /// A book in a format of ImageFlow 1.1 is converted only as its user has said, here through the agent. Throws unless that was done.
    private func convert(_ question: BookToConvert, _ request: some BookWrite) async throws {
        guard !question.isDeclined else {
            throw AgentFailure("CONVERSION_DECLINED", "The user chose not to have this book edited: it stays in the format of ImageFlow 1.1 (book format \(question.format)). No changes were made. Only the user can change that, with File → Convert Book… in ImageFlow.")
        }
        guard let answer = request.conversion else {
            throw AgentFailure("CONVERSION_REQUIRED", "This book is in a format of ImageFlow 1.1 (book format \(question.format)). Editing it saves it in format \(question.writes), which ImageFlow 1.1 can no longer open or sync. "
                                   + "Ask the user, then repeat the call with convert: \"in-place\" or convert: \"keep-copy\".",
                               ["format": AgentValue(.number(Double(question.format))), "writes": AgentValue(.number(Double(question.writes))),
                                "options": AgentValue(.list([.text("in-place"), .text("keep-copy")])), "copy": AgentValue(.text(ExactString(question.copy.path)))])
        }
        do { try await session.convert(answer) } catch BookError.closed { throw AgentFailure.closed } catch {
            throw AgentFailure("AUTHORING_FAILED", "The book could not be converted, so no changes were made. " + error.localizedDescription)
        }
        // The request was made for the same book, so its revision is that of the converted one, also if it is sent again.
        told.append((request.expectedRevision, await session.current.snapshot.listed))
    }
    private func unchanged<Request: BookWrite>(_ answer: Request.Answer, _ book: BookSnapshot, _ history: BookHistoryState, _ request: Request, _ record: RequestRecord) -> Request.Answer {
        var result = complete(answer, book, history)
        (result.checkpointId, result.requestFingerprint) = (.null, record.fingerprint)
        receipts[request.idempotencyKey] = Receipt(request: request, result: result)
        return result
    }
    /// Throws the reason for the agent. A template that is not known to be at fault is still being read.
    private func explain(_ refusal: EditRefusal) async throws -> Never {
        guard refusal.code == EditRefusal.template else { throw AgentFailure(refusal) }
        if case .fault(let fault) = await window.template() { throw fault.failure }
        throw Obstacle.busy("reading the template")
    }
    /// Before the next round. Throws when there is no time for one.
    private func pause(for what: String, until end: ContinuousClock.Instant) async throws {
        guard ContinuousClock.now < end else {
            throw AgentFailure("EDIT_IN_PROGRESS", "ImageFlow is still busy with \(what) after \(patience.components.seconds) s. Retry when it finishes. No changes were made.",
                               ["busy": AgentValue(.text(ExactString(what)))])
        }
        try? await Task.sleep(for: min(patience / 4, .milliseconds(250)))
    }

    /// The user took the version on disk while the change was not saved, so it is in no book.
    private struct Discarded: Error {}
    private func isDiscarded(_ receipt: Receipt) async -> Bool {
        guard let checkpoint = receipt.pending?.edit.checkpoint else { return false }
        return await session.fate(of: checkpoint) == .discarded
    }

    /// The change is in the open book. From here on nothing stops it but the user.
    private func done<Request: BookWrite>(_ edit: AppliedEdit, _ answer: Request.Answer, _ settle: (@Sendable () async -> Void)?, _ request: Request, _ record: RequestRecord) async throws -> Request.Answer {
        var result = complete(answer, edit.book, edit.history)
        (result.checkpointId, result.requestFingerprint) = (edit.checkpoint.map { .value($0) } ?? .null, record.fingerprint)
        return try await saved(Made(edit: edit, result: result, settle: settle), of: request)
    }
    /// Has the change saved, and keeps the answer. Throws `Discarded`.
    private func saved<Request: BookWrite>(_ made: Made, of request: Request) async throws -> Request.Answer {
        var result = made.result as! Request.Answer
        var problem: Error?
        // Below the 180 s after which the call is given up.
        do { try await queue.saveNow(within: 60) } catch { problem = error }
        var fate = BookSession.EditFate.recorded
        if let checkpoint = made.edit.checkpoint { fate = await session.fate(of: checkpoint) }
        if case .discarded = fate {
            receipts[request.idempotencyKey] = Receipt(request: request, result: made.result, pending: made)
            throw Discarded()
        }
        if let error = problem {
            let message = "The change was made in ImageFlow but is not saved yet: \(error.localizedDescription) ImageFlow keeps trying. Send the same request with the same idempotencyKey to find out whether it is saved."
            var pending = Request.Answer.of(.error, .pending)
            (pending.checkpointId, pending.requestFingerprint) = (result.checkpointId, result.requestFingerprint)
            pending.tell("project", AgentValue(.text(ExactString(handle))))
            pending.tell("error", AgentValue(AgentFailure("SAVE_RECOVERY_REQUIRED", message).error))
            receipts[request.idempotencyKey] = Receipt(request: request, result: pending, pending: made)
            return pending
        }
        await made.settle?()
        if case .waiting = fate {
            result.notice = "The change is saved, but could not be written into the book's history yet. ImageFlow tries again with the next save."
        }
        receipts[request.idempotencyKey] = Receipt(request: request, result: result)
        return result
    }

    /// `dryRun`. It is of the book as it is now, and says so if that is not the one the agent knows.
    private func plan(_ request: ApplyBookChangesArguments, _ wish: Wish) async throws -> ApplyBookChangesResult {
        guard await session.current.snapshot.bookID != nil else { throw AgentFailure.readOnly }
        let end = ContinuousClock.now + patience
        while true {
            try wish.check()
            do {
                let completed = try request.completed(in: await session.current.snapshot)
                let (report, book) = try await queue.plan(completed.edit) { [window] in await completed.facts($0, window) }
                try wish.check()
                var result = complete(ApplyBookChangesResult(report, isDryRun: true), book, nil)
                if try await session.bookToConvert() != nil { result.tell("wouldConvert", AgentValue(.bool(true))) }
                if let current = result.revision, current != request.expectedRevision {
                    (result.revisionMoved, result.notice) = Self.moved(from: request.expectedRevision, to: current)
                }
                return result
            } catch let refusal as EditRefusal {
                do { try await explain(refusal) } catch Obstacle.busy(let what) { try await pause(for: what, until: end) }
            }
        }
    }
}

/// Whether the caller still wants the change.
private final class Wish: Sendable {
    private let isOver = Mutex(false)
    func end() { isOver.withLock { $0 = true } }
    func check() throws { if isOver.withLock({ $0 }) { throw CancellationError() } }
}

/// What came of an edit on its way through the queue.
private final class Judged: Sendable {
    private let known = Mutex<(report: EditReport, obstacle: Error?)>((EditReport(), nil))
    var report: EditReport { get { known.withLock { $0.report } } set { known.withLock { $0.report = newValue } } }
    var obstacle: Error? { get { known.withLock { $0.obstacle } } set { known.withLock { $0.obstacle = newValue } } }
}
