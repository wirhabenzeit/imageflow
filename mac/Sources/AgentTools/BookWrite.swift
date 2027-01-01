import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules
import ImageFlowEditing
import ImageFlowPictures

/// The request of a tool that changes a book. `AgentBook` sees each one through in the same way, and asks the request only for what is its own.
protocol BookWrite: Codable, Equatable, Sendable {
    associatedtype Answer: WriteAnswer
    static var tool: AgentTool { get }
    /// What the tool was called in the betas, whose requests may be in the history of a book.
    static var formerTool: String? { get }
    var expectedRevision: String { get }
    var idempotencyKey: String { get }
    var footprint: EditFootprint { get }
    /// What the user has answered the agent about a book in a format of ImageFlow 1.1.
    var conversion: ConversionAnswer? { get }
    /// What to do to `book`, which is the one the request was made for. Throws an `AgentFailure`; then nothing was changed.
    func prepare(_ book: BookSnapshot, _ place: WritePlace) async throws -> PreparedWrite<Answer>
    /// The request with every spread it names by the start of its ID named in full. Throws an `AgentFailure` for a start that several share.
    func completed(in book: BookSnapshot) throws -> Self
    /// The answer again, from what the history of saves has of it.
    func replay(_ save: SavedCheckpoints.Checkpoint, in book: BookSnapshot) -> Answer
}
extension BookWrite {
    static var formerTool: String? { nil }
    func completed(in book: BookSnapshot) throws -> Self { self }
}

/// What the answers of these tools have in common.
protocol WriteAnswer: AgentResult {
    var revision: String? { get set }
    var checkpointId: AgentNullable<String>? { get set }
    var requestFingerprint: String? { get set }
    var notice: String? { get set }
    var replayed: Bool { get set }
    static func of(_ state: AgentState, _ committed: AgentCommitted) -> Self
    mutating func tell(_ history: AgentHistory)
    /// Leaves out what only repeats that the whole book is affected.
    mutating func shorten(for book: BookSnapshot)
}
extension WriteAnswer {
    mutating func shorten(for book: BookSnapshot) {}
    mutating func tell(_ name: String, _ value: AgentValue) { more = AgentMap(more.entries.map { ($0.key.text, $0.value) } + [(name, value)]) }
}

/// The open book for a request that has to do more than an edit.
struct WritePlace: Sendable {
    let session: BookSession, window: any AgentWindow

    /// The book once `files` were put into its folder or taken out, if nothing else has changed since `before`.
    func book(after before: BookSnapshot, with files: [String]) async -> BookSnapshot? {
        let now = await session.current.snapshot
        return now.isSame(as: before, but: files) ? now : nil
    }
}

enum PreparedWrite<Answer: Sendable>: Sendable {
    case edit(PreparedEdit<Answer>)
    /// Nothing is to be changed. `isKept`: the same request again gets this answer.
    case done(Answer, isKept: Bool)
}

struct PreparedEdit<Answer: Sendable>: Sendable {
    let operations: [EditOperation]
    /// What Undo calls it, and what the history of saves does if that is something else.
    let label: String, savedAs: String?
    var context = RulesContext()
    /// The book the edit is of, with the files that were put into its folder for it.
    let book: BookSnapshot
    /// The sources it is about, for the history of saves; nil for an edit that has a report of its changes.
    let sources: [String]?
    let answer: @Sendable (EditReport) -> Answer
    /// Undoes what was prepared, as the edit was not made.
    var withdraw: @Sendable () async -> Void = {}
    /// What is left to do in the book's folder once the edit is saved. It may touch only files that the book does not list any more.
    var settle: (@Sendable () async -> Void)?
}

/// Something has changed the book while an edit was prepared, which was withdrawn.
struct Overtaken: Error {}

extension BookSnapshot {
    /// Without the texts, photos and files that the book does not list, which are left behind by Undo of an import, for Redo. Agents hear nothing of them.
    var listed: BookSnapshot {
        let paths = Set(FileSource.all(project: project, photos: photos).filter { !$0.isLinked }.map { $0.path.lowercased() })
        func isListed(_ path: String) -> Bool { !["texts/", "photos/", "files/"].contains(where: path.hasPrefix) || paths.contains(path.lowercased()) }
        return with(documents: documents.filter { isListed($0.key) }, resources: resources.filter { isListed($0.key) })
    }
    func isSame(as other: BookSnapshot, but files: [String]) -> Bool {
        documents.filter { !files.contains($0.key) } == other.documents.filter { !files.contains($0.key) }
            && resources.filter { !files.contains($0.key) } == other.resources.filter { !files.contains($0.key) }
    }
}

// MARK: apply_book_changes

extension ApplyBookChangesArguments: BookWrite {
    static var tool: AgentTool { .applyBookChanges }
    static var formerTool: String? { "apply_project_changes" }
    var footprint: EditFootprint { EditFootprint(operations.map(\.value)) }

    func completed(in book: BookSnapshot) throws -> Self {
        var request = self
        request.operations = try SpreadIDs(of: book).completing(operations)
        return request
    }
    func facts(_ book: BookSnapshot, _ window: any AgentWindow) async -> RulesContext {
        operations.contains { $0.value.record?["op"]?.text == "replace_source" } ? await window.originals(of: book) : RulesContext()
    }
    var conversion: ConversionAnswer? { convert.map { $0 == .inPlace ? .convert : .keepCopy } }
    var edit: [EditOperation] { operations.map { EditOperation($0.value.record ?? Record()) } }

    func prepare(_ book: BookSnapshot, _ place: WritePlace) async throws -> PreparedWrite<ApplyBookChangesResult> {
        .edit(PreparedEdit(operations: edit, label: label, savedAs: nil, context: await facts(book, place.window), book: book, sources: nil, answer: { ApplyBookChangesResult($0, isDryRun: false) }))
    }
    /// `ledgerReplay` of desktop/authoring-service.ts.
    func replay(_ save: SavedCheckpoints.Checkpoint, in book: BookSnapshot) -> ApplyBookChangesResult {
        let references = (save.mcp?["references"]?.record?.entries ?? []).compactMap { entry in entry.value.text.map { (entry.key.text, $0.text) } }
        return ApplyBookChangesResult(state: .ready, revision: nil, committed: .bool(true), dryRun: false, changes: save.texts("changes"), affectedSpreads: save.texts("affectedSpreads"),
                                      references: AgentMap(references), affectedCover: save.mcp?["affectedCover"]?.isTrue == true)
    }
}
extension ApplyBookChangesResult: WriteAnswer {
    static func of(_ state: AgentState, _ committed: AgentCommitted) -> Self { Self(state: state, revision: nil, committed: committed) }
    mutating func tell(_ history: AgentHistory) { self.history = history }
    mutating func shorten(for book: BookSnapshot) {
        guard let count = SpreadIDs(of: book).count(ifAllIn: affectedSpreads) else { return }
        (affectedSpreads, affectedSpreadCount) = (nil, count)
    }

    init(_ report: EditReport, isDryRun: Bool) {
        self.init(state: .ready, revision: nil, committed: .bool(!isDryRun), dryRun: isDryRun, changes: report.messages, affectedSpreads: report.affectedSpreads,
                  references: AgentMap(report.references.map { ($0.name, $0.spread) }), reflow: report.reflow)
        if !report.unchanged.isEmpty { unchanged = report.unchanged }
        (renumbered, affectedCover) = (report.renumbered, report.affectsCover)
    }
}
