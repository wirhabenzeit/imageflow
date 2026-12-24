import ImageFlowAgents
import ImageFlowBookCore

/// The tools a helper offers. A helper runs until its agent ends it, so it may be older or newer than the app: once connected it serves the tools as the app
/// describes them, else its own copy (docs/mcp.md, "Bridges and apps of different versions").
public struct ServedTools: Sendable {
    /// The name of the call that asks an app for its tools (`mcpCatalogCall`).
    static let catalogCall = "__imageflow_tool_catalog"

    /// As `tools/list` answers them.
    public private(set) var tools: [Record]
    private var formerNames: [String: String]
    /// An app from before it described its tools (1.0.0-beta.10) knows some by their former names only.
    private var isFormerApp = false

    public init(_ contract: AgentContract) {
        tools = Self.tools(of: contract)
        formerNames = contract.formerNames
    }
    private static func tools(of contract: AgentContract) -> [Record] { (contract.tools.value.list ?? []).compactMap(\.record) }

    /// What an app answered to `catalogCall`; nil when it does not know the call. Says whether the list is another one now.
    mutating func adopt(_ catalog: Record?) -> Bool {
        isFormerApp = catalog == nil
        guard let catalog, let listed = catalog["tools"]?.list else { return false }
        if let names = catalog["formerNames"]?.record {
            formerNames = Dictionary(names.entries.compactMap { entry in entry.value.text.map { (entry.key.text, $0.text) } }) { $1 }
        }
        let new = listed.compactMap(\.record).compactMap(Self.listed)
        let isSame = new.count == tools.count && zip(new, tools).allSatisfy { Self.isSame(.record($0), .record($1)) }
        tools = new
        return !isSame
    }

    public func has(_ name: String) -> Bool { tools.contains { $0["name"]?.text == ExactString(name) } }
    private func former(of name: String) -> String? { formerNames.first { $0.value == name }?.key }
    /// The tool a name means here: an app from a beta serves list_projects where the instructions say list_books.
    public func served(_ name: String) -> String {
        [name, formerNames[name], former(of: name)].compactMap { $0 }.first(where: has) ?? name
    }
    /// The name the app has for it.
    func nameForApp(_ name: String) -> String {
        let served = served(name)
        return isFormerApp ? former(of: served) ?? served : served
    }

    // MARK: The form in which an app describes its tools (`McpCatalogTool`)

    /// `withFormerNames`: for a bridge from a beta, which serves exactly the tools it is told and calls some by their former names.
    static func catalog(_ contract: AgentContract, withFormerNames: Bool) -> Value {
        func described(_ tool: Record) -> Record {
            var fields: [(String, Value)] = ["name", "title", "description"].map { ($0, tool[ExactString($0)] ?? .null) }
            fields.append(("readOnly", tool["annotations"]?.record?["readOnlyHint"] ?? .bool(false)))
            fields.append(("input", tool["inputSchema"] ?? .null))
            fields.append(("output", tool["outputSchema"] ?? .null))
            return Record(fields)
        }
        let names = contract.formerNames.sorted { $0.key < $1.key }
        var tools = tools(of: contract).map(described)
        if withFormerNames {
            for (former, current) in names {
                guard var tool = tools.first(where: { $0["name"]?.text == ExactString(current) }) else { continue }
                tool.set("name", LinkText.text(former))
                tool.set("description", LinkText.text("Former name of " + current + ", which does the same: call that instead."))
                tools.append(tool)
            }
        }
        let former = Record(names.map { ($0.key, LinkText.text($0.value)) })
        return .record(Record([("tools", .list(tools.map { .record($0) })), ("formerNames", .record(former))]))
    }
    private static func listed(_ tool: Record) -> Record? {
        guard let name = tool["name"], name.text != nil, let title = tool["title"], var input = tool["input"]?.record else { return nil }
        input.set("type", LinkText.text("object"))
        let isReadOnly = tool["readOnly"]?.isTrue ?? false
        let hints = Record([("title", title), ("readOnlyHint", .bool(isReadOnly)), ("destructiveHint", .bool(!isReadOnly)), ("idempotentHint", .bool(true)), ("openWorldHint", .bool(false))])
        var fields: [(String, Value)] = [("name", name), ("title", title), ("description", tool["description"] ?? LinkText.text("")), ("inputSchema", .record(input)), ("annotations", .record(hints))]
        if let output = tool["output"], output.record != nil { fields.append(("outputSchema", output)) }
        return Record(fields)
    }
    /// Apart from the order of keys, which differs between the two apps.
    private static func isSame(_ a: Value, _ b: Value) -> Bool {
        switch (a, b) {
        case (.record(let a), .record(let b)):
            return a.count == b.count && a.entries.allSatisfy { entry in b[entry.key].map { isSame(entry.value, $0) } ?? false }
        case (.list(let a), .list(let b)): return a.count == b.count && zip(a, b).allSatisfy(isSame)
        default: return a == b
        }
    }
}
