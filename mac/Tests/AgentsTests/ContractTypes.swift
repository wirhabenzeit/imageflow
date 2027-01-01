import ImageFlowBookCore
@testable import ImageFlowAgents

/// Writes Sources/Agents/ContractTypes.generated.swift: the Swift types of every tool's arguments and results, from their schemas.
struct ContractTypes {
    private var shared: [(name: String, schema: AgentSchema)] = []

    static func text(of tools: [ToolSchema]) -> String {
        var types = ContractTypes()
        for tool in tools { types.find(tool.arguments) }
        for tool in tools { types.find(tool.result) }
        return types.text(tools)
    }

    /// The types with a name of their own, in the order they are first used.
    private mutating func find(_ schema: AgentSchema) {
        let schema = schema.bare
        if let name = schema.typeName {
            if shared.contains(where: { $0.name == name }) { return }
            shared.append((name, schema))
        }
        switch schema.kind {
        case .array(let item), .record(_, let item): find(item)
        case .object(let fields, _): for field in fields.list { find(field.schema) }
        case .union(let options): for option in options { find(option.schema) }
        default: break
        }
    }

    private func text(_ tools: [ToolSchema]) -> String {
        let names = tools.map { (name: $0.name, label: Self.camel($0.name), type: Self.typeName($0.name)) }
        func cases(_ line: (_ label: String, _ type: String) -> String) -> String { names.map { line($0.label, $0.type) }.joined(separator: "\n") }
        var blocks = ["""
            // Generated from the schemas in ToolSchemas.swift and ResultSchemas.swift. Do not edit: change them and run
            // `npm run generate:agent-contract`.
            """, """
            /// The tools agents call, by the names they are listed with.
            public enum AgentTool: String, CaseIterable, Sendable {
            \(names.map { "    case " + $0.label + " = " + Self.literal($0.name) }.joined(separator: "\n"))
            }
            """, """
            /// A call whose arguments were checked.
            public enum AgentCall: Equatable, Sendable {
            \(cases { "    case " + $0 + "(" + $1 + "Arguments)" })

                init(_ tool: AgentTool, _ arguments: AgentValue) throws {
                    switch tool {
            \(cases { "        case ." + $0 + ": self = ." + $0 + "(try arguments.decoded(as: " + $1 + "Arguments.self))" })
                    }
                }
                public var tool: AgentTool {
                    switch self {
            \(cases { label, _ in "        case ." + label + ": return ." + label })
                    }
                }
            }
            """]
        blocks += shared.map { declaration("Agent" + $0.name, $0.schema, "").joined(separator: "\n") }
        for (tool, name) in zip(tools, names) {
            blocks.append(object(name.type + "Arguments", tool.arguments, "").joined(separator: "\n"))
            blocks.append(object(name.type + "Result", tool.result, "", "AgentResult").joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    // MARK: Names

    private static let reserved: Set = ["as", "break", "case", "catch", "class", "continue", "default", "defer", "do", "else", "enum", "extension", "false", "for", "func", "guard", "if", "import", "in", "init",
                                        "inout", "internal", "is", "let", "nil", "operator", "private", "protocol", "public", "repeat", "return", "self", "static", "struct", "subscript", "super", "switch",
                                        "throw", "throws", "true", "try", "typealias", "var", "where", "while"]
    private static func quoted(_ name: String) -> String { reserved.contains(name) ? "`" + name + "`" : name }
    private static func camel(_ name: String) -> String {
        let words = name.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return words.dropFirst().reduce(words.first.map(String.init) ?? "") { $0 + capitalized(String($1)) }
    }
    private static func capitalized(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }
    private static func typeName(_ name: String) -> String { capitalized(camel(name)) }
    private static func singular(_ name: String) -> String { name.hasSuffix("s") ? String(name.dropLast()) : name }
    private static func literal(_ text: String) -> String { AgentValue(.text(ExactString(text))).text }
    private static func list(_ names: [String]) -> String { "[" + names.map(literal).joined(separator: ", ") + "]" }

    // MARK: Types

    /// The type of a value. One that is used only here is added to `nested`.
    private func type(of schema: AgentSchema, _ name: String, _ nested: inout [(String, AgentSchema)]) -> String {
        let schema = schema.bare
        if let name = schema.typeName { return "Agent" + name }
        func own() -> String { let type = Self.typeName(name); nested.append((type, schema)); return type }
        func inner(_ item: AgentSchema) -> String { type(of: item, Self.singular(name), &nested) + (item.isNullable ? "?" : "") }
        switch schema.kind {
        case .string: return "String"
        case .boolean: return "Bool"
        case .number: return schema.isInteger ? "Int" : "Double"
        case .array(let item): return "[" + inner(item) + "]"
        case .record(_, let item): return "AgentMap<" + inner(item) + ">"
        case .oneOf: return own()
        case .object(let fields, _): return fields.list.isEmpty ? "AgentMap<AgentValue>" : own()
        case .union(let options):
            // Of plain values, which are told apart by what they are.
            if options.allSatisfy({ $0.name.isEmpty }) { return options.allSatisfy { if case .string = $0.schema.bare.kind { true } else { false } } ? "String" : "AgentValue" }
            return own()
        case .command: return "AgentValue"
        case .constant, .optional, .nullable, .defaulted, .described: preconditionFailure("No type for " + name)
        }
    }
    private func declaration(_ name: String, _ schema: AgentSchema, _ indent: String) -> [String] {
        switch schema.kind {
        case .oneOf(let values):
            let cases = values.compactMap(\.text?.text).map { Self.quoted(Self.camel($0)) + (Self.camel($0) == $0 ? "" : " = " + Self.literal($0)) }
            return [indent + "public enum " + name + ": String, Codable, CaseIterable, Sendable { case " + cases.joined(separator: ", ") + " }"]
        case .union(let options): return union(name, options, indent)
        default: return object(name, schema, indent)
        }
    }

    private func union(_ name: String, _ options: [(name: String, schema: AgentSchema)], _ indent: String) -> [String] {
        var nested: [(String, AgentSchema)] = [], cases: [(label: String, type: String?, value: String)] = [], tests: [String] = []
        let type = name.hasPrefix("Agent") ? name.dropFirst(5) : name[...], field = type.prefix(1).lowercased() + type.dropFirst()
        for (label, schema) in options {
            if case .constant(let value) = schema.bare.kind, let text = value.text?.text {
                cases.append((label, nil, Self.literal(text)))
                tests.append("if value == .text(" + Self.literal(text) + ") { self = ." + label + "; return }")
                continue
            }
            let type = switch schema.bare.kind {
            case .array: self.type(of: schema, field, &nested)
            default: self.type(of: schema, label, &nested)
            }
            let test = switch schema.bare.kind {
            case .boolean: "case .bool = value"
            case .array: "case .list = value"
            default: type + ".form.fits(value)"
            }
            cases.append((label, type, ""))
            tests.append("if " + test + " { self = ." + label + "(try " + type + "(from: decoder)); return }")
        }
        var lines = [indent + "public enum " + name + ": Codable, Equatable, Sendable {"]
        for (type, schema) in nested { lines += declaration(type, schema, indent + "    ") }
        lines += cases.map { indent + "    case " + Self.quoted($0.label) + ($0.type.map { "(" + $0 + ")" } ?? "") }
        lines += ["    public init(from decoder: Decoder) throws {", "        let value = try AgentValue(from: decoder).value"].map { indent + $0 }
        lines += tests.map { indent + "        " + $0 }
        lines += ["        throw AgentShapeError(" + Self.literal(field) + ")", "    }", "    public func encode(to encoder: Encoder) throws {", "        switch self {"].map { indent + $0 }
        lines += cases.map { indent + "        case ." + $0.label + ($0.type == nil ? ": try " + $0.value + ".encode(to: encoder)" : "(let value): try value.encode(to: encoder)") }
        return lines + ["        }", "    }", "}"].map { indent + $0 }
    }

    private struct Stored {
        enum Form { case constant(Value), flag, optional, required }
        let key: String, form: Form, type: String
        var isOptional: Bool { if case .optional = form { true } else { false } }
        var isFlag: Bool { if case .flag = form { true } else { false } }
        var constant: Value? { if case .constant(let value) = form { value } else { nil } }
        /// How it is read and written.
        var access: String { isFlag ? "flag" : isOptional ? "optional" : "required" }
    }
    private func object(_ name: String, _ schema: AgentSchema, _ indent: String, _ conformances: String = "Codable, Equatable, Sendable") -> [String] {
        guard case .object(let fields, let isOpen) = schema.bare.kind else { preconditionFailure(name + " is no object") }
        var nested: [(String, AgentSchema)] = []
        let all = fields.list.map { field in
            let isOptional = field.presence == .optional, isNullable = field.schema.isNullable
            if case .constant(let value) = field.schema.bare.kind {
                if !isOptional { return Stored(key: field.name, form: .constant(value), type: "") }
                // Only ever true or absent.
                precondition(value.isTrue, name + "." + field.name)
                return Stored(key: field.name, form: .flag, type: "Bool")
            }
            let type = type(of: field.schema, field.name, &nested)
            return Stored(key: field.name, form: isOptional ? .optional : .required, type: isNullable && isOptional ? "AgentNullable<" + type + ">?" : isNullable || isOptional ? type + "?" : type)
        }
        let stored = all.filter { $0.constant == nil }, constants = all.filter { $0.constant != nil }
        var lines = ["public struct " + name + ": " + conformances + " {"]
        for (type, schema) in nested { lines += declaration(type, schema, "    ") }
        lines += stored.map { "    public var " + Self.quoted($0.key) + ": " + $0.type }
        if isOpen { lines += ["    /// What a later version adds, or docs/mcp.md alone describes.", "    public var more: AgentMap<AgentValue>"] }
        let parameters = stored.filter { !$0.isOptional && !$0.isFlag }.map { $0.key + ": " + $0.type } + stored.filter(\.isOptional).map { $0.key + ": " + $0.type + " = nil" }
            + stored.filter(\.isFlag).map { $0.key + ": Bool = false" } + (isOpen ? ["more: AgentMap<AgentValue> = [:]"] : [])
        lines.append("    public init(" + parameters.joined(separator: ", ") + ") {")
        lines += stored.map { "        self." + $0.key + " = " + Self.quoted($0.key) } + (isOpen ? ["        self.more = more"] : []) + ["    }"]
        let required = fields.list.filter { $0.presence != .optional }.map(\.name)
        let told = constants.map { constant in
            Self.literal(constant.key) + ": " + (constant.constant!.text.map { ".text(" + Self.literal($0.text) + ")" } ?? ".bool(" + String(constant.constant!.isTrue) + ")")
        }
        lines.append("    static let form = AgentForm(required: " + Self.list(required) + ", known: " + Self.list(all.map(\.key)) + ", isOpen: " + String(isOpen)
            + (told.isEmpty ? "" : ", constants: [" + told.joined(separator: ", ") + "]") + ")")
        lines += ["    public init(from decoder: Decoder) throws {", "        " + (stored.isEmpty && !isOpen ? "_ = " : "let fields = ") + "try AgentReader(decoder, Self.form)"]
        lines += stored.map { "        self." + $0.key + " = try fields." + $0.access + "(" + Self.literal($0.key) + ")" } + (isOpen ? ["        more = try fields.rest()"] : []) + ["    }"]
        let isEmpty = all.isEmpty && !isOpen
        lines += ["    public func encode(to encoder: Encoder) throws {", "        " + (isEmpty ? "let" : "var") + " fields = AgentWriter(encoder)"]
        lines += all.map { field in
            let value = field.constant.map { $0.text.map { Self.literal($0.text) } ?? String($0.isTrue) } ?? Self.quoted(field.key)
            return "        try fields." + field.access + "(" + Self.literal(field.key) + ", " + value + ")"
        }
        lines += (isOpen ? ["        try fields.rest(more)"] : []) + (isEmpty ? ["        _ = fields"] : []) + ["    }", "}"]
        return lines.map { indent + $0 }
    }
}
