import Foundation
import ImageFlowBookCore

/// The tools ImageFlow offers agents over MCP: what a server answers to `initialize` and `tools/list`, and which calls
/// it takes. src/mcp-contract.ts is the source; scripts/generate-mcp-contract.mjs writes the files this reads.
public struct AgentContract: Sendable {
    /// The `instructions` of `initialize`.
    public let instructions: String
    /// The `tools` of `tools/list`, whole, as the Electron app lists them.
    public let tools: AgentValue
    /// Names tools had in a beta, which are still taken, and the ones they have now.
    public var formerNames: [String: String] { rules.formerNames.mapValues(\.rawValue) }
    private let rules: ArgumentRules

    /// `folder` has the two files of Resources/.
    public init(resources folder: URL) throws {
        try self.init(catalog: Data(contentsOf: folder.appendingPathComponent("mcp-catalog.json")), rules: Data(contentsOf: folder.appendingPathComponent("mcp-rules.json")))
    }
    init(catalog: Data, rules: Data) throws {
        guard let root = try JSONParser.parse(catalog).object, let instructions = root.string("instructions"), let tools = root["tools"] else { throw ArgumentRules.Unreadable(what: "catalog") }
        self.instructions = instructions
        self.tools = AgentValue(Value(tools))
        self.rules = try ArgumentRules(rules)
    }

    /// A call by the tool's name, or one it had in a beta, with the arguments as the client sent them, nil if it sent
    /// none. Throws an `ArgumentError` whose message says what to change. Defaults are filled in.
    public func call(_ name: String, _ arguments: JSON?) throws -> AgentCall {
        let (tool, arguments) = try check(name, arguments)
        return try AgentCall(tool, arguments)
    }
    func check(_ name: String, _ arguments: JSON?) throws -> (AgentTool, AgentValue) {
        guard let tool = AgentTool.allCases.first(where: { ExactString($0.rawValue) == ExactString(name) }) ?? rules.formerNames[name], let place = rules.tools[tool] else {
            throw ArgumentError(message: "Unknown ImageFlow tool " + name + ".")
        }
        let outcome = rules.check(arguments, against: place)
        guard outcome.issues.isEmpty, let value = outcome.value else {
            throw ArgumentError(message: ArgumentMessages(rules: rules, tool: tool, arguments: arguments).text(outcome.issues))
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
