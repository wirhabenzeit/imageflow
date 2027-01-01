import Foundation
import ImageFlowBookCore

/// The tools ImageFlow offers agents over MCP: what a server answers to `initialize` and `tools/list`, and which calls
/// it takes. They are written in ToolSchemas.swift.
public struct AgentContract: Sendable {
    private let schemas: [ToolSchema]
    /// The `tools` of `tools/list`, whole.
    public let tools: AgentValue

    private static let listed = AgentValue(.list(ToolSchema.all.map(\.listed)))
    public init() { (schemas, tools) = (ToolSchema.all, Self.listed) }
    /// For tests: a contract of fewer tools, as an older version had.
    init(tools: [ToolSchema]) { (schemas, self.tools) = (tools, AgentValue(.list(tools.map(\.listed)))) }

    /// The `instructions` of `initialize`.
    public let instructions = "ImageFlow edits photo books that are open in the ImageFlow app. Call list_books for a book handle, then get_authoring_context; "
        + "its topics list the template API reference, and docs: [\"authoring-workflow\"] explains the order of work. Edit template files with "
        + "workspace tools, save book data with apply_book_changes, and verify every edit with check_book. "
        + "At most \(callsPerClient) calls run at once per connection; a further call returns CONNECTION_BUSY, so send checks and previews in batches of \(callsPerClient) or fewer."
    /// How many calls of one agent run at once.
    public static let callsPerClient = 4
    /// Names two tools had in the betas, before tools were named for books, and the ones they have now. A call by one is still taken; only the current names are listed.
    public let formerNames = ["list_projects": "list_books", "apply_project_changes": "apply_book_changes"]

    /// A call by the tool's name, or one it had in a beta, with the arguments as the client sent them, nil if it sent
    /// none. Throws an `ArgumentError` whose message says what to change. Defaults are filled in.
    public func call(_ name: String, _ arguments: JSON?) throws -> AgentCall {
        let (tool, arguments) = try check(name, arguments)
        return try AgentCall(tool, arguments)
    }
    func check(_ name: String, _ arguments: JSON?) throws -> (AgentTool, AgentValue) {
        let name = formerNames[name] ?? name
        guard let schema = schemas.first(where: { ExactString($0.name) == ExactString(name) }), let tool = AgentTool(rawValue: schema.name) else {
            throw ArgumentError(message: "Unknown ImageFlow tool " + name + ".")
        }
        let outcome = schema.arguments.check(arguments)
        guard outcome.issues.isEmpty, let value = outcome.value else {
            throw ArgumentError(message: ArgumentMessages(schema: schema.arguments, arguments: arguments).text(outcome.issues))
        }
        return (tool, AgentValue(Value(value)))
    }
}

/// Why a call was refused before it reached a tool, in the words agents get.
public struct ArgumentError: Error, Equatable, LocalizedError {
    public let code = "INVALID_TOOL_ARGUMENTS"
    public let message: String
    public var errorDescription: String? { message }
}
