import ImageFlowAgents
import ImageFlowBookCore
import ImageFlowEditing

/// A call that could not be done, as the contract has it: a code for the program, a sentence for the agent, and what else helps (docs/mcp.md, "Errors").
public struct AgentFailure: Error, Equatable {
    public let code: String, message: String
    /// Beside the two in `error`.
    public let details: AgentMap<AgentValue>
    public init(_ code: String, _ message: String, _ details: AgentMap<AgentValue> = [:]) { (self.code, self.message, self.details) = (code, message, details) }

    /// `authoringErrorResult` of desktop/authoring-errors.ts.
    public var result: AgentValue { AgentValue(.record(Self.record([("state", .text("error")), ("error", error)]))) }
    var error: Value { .record(Self.record(details.entries.map { ($0.key, $0.value.value) } + [("code", .text(ExactString(code))), ("message", .text(ExactString(message)))])) }
    static func record(_ fields: [(ExactString, Value)]) -> Record {
        var record = Record()
        for (key, value) in fields { record.set(key, value) }
        return record
    }

    public static let closed = AgentFailure("PROJECT_CLOSED", "This book is no longer open. Call list_books for current handles.")
    static let readOnly = AgentFailure("READ_ONLY", "This book is read-only. Use File → New Book… in ImageFlow to make an editable copy, then call list_books for its handle.")

    /// Why the rules or the session refused an edit. A stale revision and a template that cannot be read are the caller's to look into.
    init(_ refusal: EditRefusal) {
        if let command = refusal.command {
            let index = command.operationIndex.map { [("operationIndex", AgentValue(.number(Double($0))))] } ?? []
            self.init(command.code, command.message, AgentMap(index))
        } else if refusal.code == EditRefusal.closed { self = .closed } else {
            self.init("AUTHORING_FAILED", [refusal.message, refusal.suggestion ?? refusal.detail].compactMap { $0 }.joined(separator: " "))
        }
    }
}

/// What is wrong with a template that does not load, so that no edit can be judged.
public struct TemplateFault: Sendable {
    /// It does not even compile.
    public let isCompileError: Bool
    public let diagnostics: [AgentDiagnostic]
    public init(isCompileError: Bool, _ diagnostics: [AgentDiagnostic]) { (self.isCompileError, self.diagnostics) = (isCompileError, diagnostics) }

    /// `unplannable` of desktop/authoring-service.ts.
    var failure: AgentFailure {
        var reason = "."
        if let first = diagnostics.first(where: { $0.severity == .error }) {
            let line = first.message.prefix { !$0.isNewline }.prefix(300)
            reason = ": " + line + (line.hasSuffix(".") ? "" : ".")
        }
        let listed = diagnostics.prefix(20).compactMap { try? AgentValue(encoding: $0).value }
        return AgentFailure(isCompileError ? "TEMPLATE_COMPILE_ERROR" : "BOOK_CHECK_FAILED",
                            "The book's template does not load, so nothing was planned or saved" + reason + " Fix what check_book reports, then retry.",
                            ["diagnostics": AgentValue(.list(listed))])
    }
}
