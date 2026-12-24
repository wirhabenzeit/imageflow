import Foundation
import ImageFlowBookCore

/// The schemas of the tools' arguments, as scripts/generate-mcp-contract.mjs writes them from the TypeScript ones
/// (Resources/mcp-rules.json). What a construct means, and in which order its problems are found, is Zod's.
struct ArgumentRules {
    typealias Place = Int
    struct Schema {
        enum Kind {
            case string, number, boolean
            case oneOf([Value])
            case array(Place), record(key: Place, item: Place), optional(Place), nullable(Place), defaulted(Place, Value)
            case object([Field])
            case union([Place])
            /// One of several objects, told apart by the value of `key`.
            case choice(key: String, [(name: String, schema: Place)])
        }
        let kind: Kind, message: String?, checks: [Check]
    }
    struct Field {
        /// What an absent field comes to: a problem, nothing, or a default.
        enum Presence: String { case required, optional, defaulted }
        let name: String, presence: Presence, schema: Place
    }
    struct Check {
        enum Kind {
            case minLength(Int), maxLength(Int)
            case atLeast(Double), above(Double), atMost(Double), below(Double), integer
            case trim, startsWith(String), pattern(NSRegularExpression), maxUnits(Int), relativePath([String])
            case rule(WrittenRule)
        }
        let kind: Kind, message: String?
    }

    let schemas: [Schema], tools: [AgentTool: Place], formerNames: [String: AgentTool]

    struct Unreadable: Error { let what: String }

    init(_ file: Data) throws {
        func found<T>(_ value: T?, _ what: String) throws -> T { guard let value else { throw Unreadable(what: what) }; return value }
        let root = try found(try JSONParser.parse(file).object, "file")
        func place(_ json: JSON?) throws -> Place { try found(json?.number.flatMap { Int(exactly: $0) }, "place") }
        func check(_ json: JSON) throws -> Check {
            let check = try found(json.object, "check")
            func limit() throws -> Double { try found(check.number("limit"), "limit") }
            func count() throws -> Int { try found(Int(exactly: limit()), "limit") }
            let kind: Check.Kind
            switch check.string("check") {
            case "minLength": kind = .minLength(try count())
            case "maxLength": kind = .maxLength(try count())
            case "atLeast": kind = .atLeast(try limit())
            case "above": kind = .above(try limit())
            case "atMost": kind = .atMost(try limit())
            case "below": kind = .below(try limit())
            case "integer": kind = .integer
            case "trim": kind = .trim
            case "startsWith": kind = .startsWith(try found(check.string("prefix"), "prefix"))
            case "pattern": kind = .pattern(try NSRegularExpression(pattern: try found(check.string("pattern"), "pattern")))
            case "maxUnits": kind = .maxUnits(try count())
            case "relativePath": kind = .relativePath(try found(check.array("folders"), "folders").strings)
            case "rule": kind = .rule(try found(check.string("rule").flatMap(WrittenRule.init), "rule " + (check.string("rule") ?? "")))
            default: throw Unreadable(what: "check " + (check.string("check") ?? ""))
            }
            return Check(kind: kind, message: check.string("message"))
        }
        schemas = try found(root.array("schemas"), "schemas").items.map { json in
            let schema = try found(json.object, "schema")
            func options() throws -> [JSON] { try found(schema.array("options"), "options").items }
            let kind: Schema.Kind
            switch schema.string("type") {
            case "string": kind = .string
            case "number": kind = .number
            case "boolean": kind = .boolean
            case "oneOf": kind = .oneOf(try found(schema.array("values"), "values").items.map(Value.init))
            case "array": kind = .array(try place(schema["item"]))
            case "record": kind = .record(key: try place(schema["key"]), item: try place(schema["item"]))
            case "optional": kind = .optional(try place(schema["item"]))
            case "nullable": kind = .nullable(try place(schema["item"]))
            case "default": kind = .defaulted(try place(schema["item"]), Value(try found(schema["value"], "default")))
            case "union": kind = .union(try options().map(place))
            case "choice": kind = .choice(key: try found(schema.string("key"), "key"), try options().map { option in
                let pair = option.array?.items ?? []
                return (try found(pair.first?.string, "option"), try place(pair.last))
            })
            case "object": kind = .object(try found(schema.array("fields"), "fields").items.map { json in
                let field = json.array?.items ?? []
                guard field.count == 3, let name = field[0].string, let presence = field[1].string.flatMap(Field.Presence.init) else { throw Unreadable(what: "field") }
                return Field(name: name, presence: presence, schema: try place(field[2]))
            })
            default: throw Unreadable(what: "schema " + (schema.string("type") ?? ""))
            }
            return Schema(kind: kind, message: schema.string("message"), checks: try schema.array("checks")?.items.map(check) ?? [])
        }
        let places = try found(root.object("tools"), "tools"), former = try found(root.object("formerNames"), "formerNames")
        tools = try Dictionary(uniqueKeysWithValues: AgentTool.allCases.map { ($0, try place(places[$0.rawValue])) })
        formerNames = try Dictionary(uniqueKeysWithValues: former.entries.map { ($0.key, try found($0.value.string.flatMap(AgentTool.init), "former name")) })
    }

    /// The schema of a field of an object, through what may be left out around it.
    func field(_ name: String, of place: Place) -> Place? {
        guard case .object(let fields) = schemas[bare(place)].kind else { return nil }
        return fields.first { $0.name == name }.map { bare($0.schema) }
    }
    private func bare(_ place: Place) -> Place {
        switch schemas[place].kind {
        case .optional(let inner), .nullable(let inner), .defaulted(let inner, _): return bare(inner)
        default: return place
        }
    }
}
