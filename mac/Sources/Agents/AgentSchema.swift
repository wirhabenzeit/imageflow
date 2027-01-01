import Foundation
import ImageFlowBookCore

/// What a value of the contract may be: the vocabulary in which the tools are written (ToolSchemas.swift, CommandSchemas.swift, ResultSchemas.swift). Everything else
/// follows from it: how arguments are checked (`check`, ArgumentCheck.swift), the JSON Schemas agents are told (`SchemaText`), and the Swift types (ContractTypes.generated.swift).
final class AgentSchema: Sendable {
    enum Kind: Sendable {
        case string, number, boolean
        /// Exactly this value.
        case constant(Value)
        case oneOf([Value])
        case array(AgentSchema), record(key: AgentSchema, item: AgentSchema)
        /// `isOpen`: whether there may be fields that are not named here. Those of results are open, so that a later version can add some.
        case object(Fields, isOpen: Bool)
        /// Each option by the name it has in Swift.
        case union([(name: String, schema: AgentSchema)])
        /// The commands of a batch: objects told apart by their `op`. They stay JSON in Swift, which is what the document core reads.
        case command([(op: String, schema: AgentSchema)])
        case optional(AgentSchema), nullable(AgentSchema), defaulted(AgentSchema, Value)
        case described(AgentSchema, String)
    }
    struct Check: Sendable {
        enum Kind: Sendable {
            case minLength(Int), maxLength(Int)
            case atLeast(Double), above(Double), atMost(Double), integer
            case trim, startsWith(String), pattern(Pattern), maxUnits(Int), relativePath([String])
            case rule(WrittenRule)
        }
        let kind: Kind, message: String?
    }
    struct Field: Sendable {
        /// What an absent field comes to: a problem, nothing, or a default.
        enum Presence { case required, optional, defaulted }
        let name: String, schema: AgentSchema
        var presence: Presence { schema.presence }
    }
    /// The fields of an object in their order, which is also that of a result.
    struct Fields: Sendable, ExpressibleByDictionaryLiteral {
        let list: [Field]
        init(dictionaryLiteral fields: (String, AgentSchema)...) { list = fields.map { Field(name: $0.0, schema: $0.1) } }
        private init(_ list: [Field]) { self.list = list }
        static func + (a: Fields, b: Fields) -> Fields { Fields(a.list + b.list) }
        func only(_ names: String...) -> Fields { Fields(names.compactMap { name in list.first { $0.name == name } }) }
    }
    /// A pattern in the spelling of JSON Schema, which is JavaScript's.
    struct Pattern: Sendable {
        let source: String, format: String?, expression: NSRegularExpression
        /// `format`: a name JSON Schema has for it.
        init(_ source: String, format: String? = nil) {
            (self.source, self.format) = (source, format)
            // ICU's `$` also stands before a last line end, and its `\d` takes the digits of any script.
            let text = (source.hasSuffix("$") ? source.dropLast() + "\\z" : source[...]).replacingOccurrences(of: "\\d", with: "[0-9]")
            expression = try! NSRegularExpression(pattern: text)
        }
    }

    let kind: Kind, checks: [Check]
    /// Said of a value that does not fit, in place of what would be said.
    let message: String?
    /// The Swift type that all places with this schema share, without its `Agent`.
    let typeName: String?
    /// Whether a tool that uses this more than once is told it once, under `$defs`: worth it for what is long or used often.
    let isShared: Bool
    /// The schema this is one of with a check more that JSON Schema cannot tell: agents are told that one.
    private let origin: AgentSchema?
    var told: AgentSchema { origin ?? self }

    private init(_ kind: Kind, checks: [Check] = [], message: String? = nil, typeName: String? = nil, isShared: Bool = false, origin: AgentSchema? = nil) {
        (self.kind, self.checks, self.message, self.typeName, self.isShared, self.origin) = (kind, checks, message, typeName, isShared, origin)
    }

    /// Without what may be left out, null or said around it.
    var bare: AgentSchema {
        switch kind {
        case .optional(let inner), .nullable(let inner), .defaulted(let inner, _), .described(let inner, _): return inner.bare
        default: return self
        }
    }
    var presence: Field.Presence {
        switch kind {
        case .defaulted: return .defaulted
        case .optional(let inner): return inner.presence == .defaulted ? .defaulted : .optional
        case .nullable(let inner), .described(let inner, _): return inner.presence
        default: return .required
        }
    }
    var isNullable: Bool {
        switch kind {
        case .nullable: return true
        case .optional(let inner), .defaulted(let inner, _), .described(let inner, _): return inner.isNullable
        default: return false
        }
    }
    /// The schema of a field of an object, bare.
    func field(_ name: String) -> AgentSchema? {
        guard case .object(let fields, _) = bare.kind else { return nil }
        return fields.list.first { $0.name == name }?.schema.bare
    }
}

// MARK: Writing one

extension AgentSchema {
    static let string = AgentSchema(.string), number = AgentSchema(.number), boolean = AgentSchema(.boolean)
    static let integer = number.checked(.integer)
    /// A field that is true or absent.
    static let onlyTrue = constant(.bool(true))
    static func constant(_ value: Value) -> AgentSchema { AgentSchema(.constant(value)) }
    static func constant(_ text: String) -> AgentSchema { constant(.text(ExactString(text))) }
    static func oneOf(_ values: String...) -> AgentSchema { oneOf(values) }
    static func oneOf(_ values: [String]) -> AgentSchema { AgentSchema(.oneOf(values.map { .text(ExactString($0)) })) }
    static let turns = AgentSchema(.oneOf([0, 90, 180, 270].map { .number($0) }))
    static func array(_ item: AgentSchema) -> AgentSchema { AgentSchema(.array(item)) }
    static func record(_ item: AgentSchema, key: AgentSchema = .string) -> AgentSchema { AgentSchema(.record(key: key, item: item)) }
    /// An object of arguments: a field it does not name is refused.
    static func object(_ fields: Fields) -> AgentSchema { AgentSchema(.object(fields, isOpen: false)) }
    /// An object of a result.
    static func open(_ fields: Fields) -> AgentSchema { AgentSchema(.object(fields, isOpen: true)) }
    /// Values of a few plain types, which have no names: in Swift they stay JSON, or are a `String` if they all are texts.
    static func either(_ options: AgentSchema..., message: String? = nil) -> AgentSchema { AgentSchema(.union(options.map { ("", $0) }), message: message) }
    static func commands(_ options: KeyValuePairs<String, AgentSchema>) -> AgentSchema { AgentSchema(.command(options.map { ($0.key, $0.value) })) }
    static func union(_ options: KeyValuePairs<String, AgentSchema>) -> AgentSchema { AgentSchema(.union(options.map { ($0.key, $0.value) })) }

    var optional: AgentSchema { AgentSchema(.optional(self)) }
    var nullable: AgentSchema { AgentSchema(.nullable(self)) }
    func standard(_ value: Value) -> AgentSchema { AgentSchema(.defaulted(self, value)) }
    /// What agents are told it means.
    func says(_ text: String) -> AgentSchema { AgentSchema(.described(self, text)) }
    /// Checks run in the order they are added.
    func checked(_ check: Check.Kind, _ message: String? = nil) -> AgentSchema {
        AgentSchema(kind, checks: checks + [Check(kind: check, message: message)], message: self.message, typeName: typeName, isShared: isShared, origin: check.isTold ? nil : told)
    }
    func length(_ range: ClosedRange<Int>) -> AgentSchema { checked(.minLength(range.lowerBound)).checked(.maxLength(range.upperBound)) }
    func length(_ range: PartialRangeThrough<Int>) -> AgentSchema { checked(.maxLength(range.upperBound)) }
    func length(_ range: PartialRangeFrom<Int>) -> AgentSchema { checked(.minLength(range.lowerBound)) }
    func within(_ range: ClosedRange<Double>) -> AgentSchema { checked(.atLeast(range.lowerBound)).checked(.atMost(range.upperBound)) }
    func within(_ range: PartialRangeFrom<Double>) -> AgentSchema { checked(.atLeast(range.lowerBound)) }
    func matching(_ pattern: String, _ message: String? = nil) -> AgentSchema { checked(.pattern(Pattern(pattern)), message ?? "Invalid string: must match pattern /" + pattern + "/") }
    static let uuid = string.checked(.pattern(Pattern("^([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff)$", format: "uuid")), "Invalid UUID")
    func rule(_ rule: WrittenRule, _ message: String? = nil) -> AgentSchema { checked(.rule(rule), message) }
    func type(_ name: String) -> AgentSchema { AgentSchema(kind, checks: checks, message: message, typeName: name, isShared: isShared) }
    var shared: AgentSchema { AgentSchema(kind, checks: checks, message: message, typeName: typeName, isShared: true) }
}

extension AgentSchema.Check.Kind {
    /// Whether JSON Schema has a keyword for it.
    var isTold: Bool {
        switch self {
        case .trim, .maxUnits, .relativePath, .rule: false
        default: true
        }
    }
}
