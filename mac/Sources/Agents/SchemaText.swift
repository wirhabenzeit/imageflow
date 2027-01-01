import ImageFlowBookCore

/// A schema as JSON Schema, as `tools/list` tells it. Nothing depends on how a validator of a client names things, so the spellings are those that clients have been served since
/// 1.0: a union is `anyOf`, a type is one text and never a list, and no keyword is there that JSON Schema does not know.
struct SchemaText {
    private var uses: [ObjectIdentifier: Int] = [:], names: [ObjectIdentifier: String] = [:], definitions: [AgentSchema] = []

    /// The schema of the arguments or the result of a tool: an object, as MCP requires.
    static func root(_ schema: AgentSchema, isInput: Bool) -> Value {
        var text = SchemaText()
        text.count(schema)
        var root = text.fields(of: schema)
        // A definition can use another one that nothing before it did.
        var written: [(String, Value)] = [], at = 0
        while at < text.definitions.count {
            let definition = text.definitions[at]
            written.append((text.names[ObjectIdentifier(definition)]!, .record(Record(text.fields(of: definition, isDefinition: true)))))
            at += 1
        }
        root.insert(("$schema", .text("https://json-schema.org/draft/2020-12/schema")), at: isInput ? 1 : 0)
        if !written.isEmpty { root.append(("$defs", .record(Record(written)))) }
        return .record(Record(root))
    }

    /// How often each shared schema is used. What is inside one counts once, as it is written once.
    private mutating func count(_ schema: AgentSchema) {
        let schema = schema.told
        if schema.isShared {
            uses[ObjectIdentifier(schema), default: 0] += 1
            if uses[ObjectIdentifier(schema)]! > 1 { return }
        }
        switch schema.kind {
        case .string, .number, .boolean, .constant, .oneOf: break
        case .array(let inner), .optional(let inner), .nullable(let inner), .defaulted(let inner, _), .described(let inner, _): count(inner)
        case .record(let key, let item): count(key); count(item)
        case .object(let fields, _): for field in fields.list { count(field.schema) }
        case .union(let options): for option in options { count(option.schema) }
        case .command(let options): for option in options { count(option.schema) }
        }
    }

    private mutating func value(_ schema: AgentSchema) -> Value { .record(Record(fields(of: schema))) }

    private mutating func fields(of schema: AgentSchema, isDefinition: Bool = false) -> [(String, Value)] {
        let schema = schema.told, id = ObjectIdentifier(schema)
        if !isDefinition, uses[id] ?? 0 > 1 {
            let name = names[id] ?? "__schema" + String(definitions.count)
            if names[id] == nil { names[id] = name; definitions.append(schema) }
            return [("$ref", .text(ExactString("#/$defs/" + name)))]
        }
        switch schema.kind {
        case .string: return [("type", .text("string"))] + limits(of: schema)
        case .number: return [("type", .text(schema.isInteger ? "integer" : "number"))] + limits(of: schema)
        case .boolean: return [("type", .text("boolean"))]
        case .constant(let value): return [("type", Self.type(of: value)), ("const", value)]
        case .oneOf(let values): return [("type", Self.type(of: values[0])), ("enum", .list(values))]
        case .array(let item): return limits(of: schema) + [("type", .text("array")), ("items", value(item))]
        case .record(let key, let item): return [("type", .text("object")), ("propertyNames", value(key)), ("additionalProperties", value(item))]
        case .object(let fields, let isOpen):
            let properties = fields.list.map { ($0.name, value($0.schema)) }
            let required = fields.list.filter { $0.presence == .required }.map { Value.text(ExactString($0.name)) }
            return [("type", .text("object")), ("properties", .record(Record(properties)))] + (required.isEmpty ? [] : [("required", .list(required))]) + [("additionalProperties", isOpen ? .record(Record()) : .bool(false))]
        case .union(let options): return [("anyOf", .list(options.map { value($0.schema) }))]
        case .command(let options): return [("anyOf", .list(options.map { value($0.schema) }))]
        case .optional(let inner): return fields(of: inner)
        case .nullable(let inner): return [("anyOf", .list([value(inner), .record(Record([("type", .text("null"))]))]))]
        case .defaulted(let inner, let standard): return adding("default", standard, to: fields(of: inner))
        case .described(let inner, let text): return adding("description", .text(ExactString(text)), to: fields(of: inner))
        }
    }
    /// What is said beside a reference stands before it.
    private func adding(_ key: String, _ value: Value, to fields: [(String, Value)]) -> [(String, Value)] {
        fields.last?.0 == "$ref" ? fields.dropLast() + [(key, value)] + fields.suffix(1) : fields + [(key, value)]
    }
    private static func type(of value: Value) -> Value {
        switch value {
        case .bool: return .text("boolean")
        case .number: return .text("number")
        default: return .text("string")
        }
    }

    private func limits(of schema: AgentSchema) -> [(String, Value)] {
        let isArray = if case .array = schema.kind { true } else { false }
        var found: [(String, Value)] = []
        // The whole numbers that JavaScript tells apart.
        let largest = 9_007_199_254_740_991.0
        if schema.isInteger {
            if !schema.checks.contains(where: { if case .atLeast = $0.kind { true } else if case .above = $0.kind { true } else { false } }) { found.append(("minimum", .number(-largest))) }
        }
        for check in schema.checks {
            switch check.kind {
            case .minLength(let limit): found.append((isArray ? "minItems" : "minLength", .number(Double(limit))))
            case .maxLength(let limit): found.append((isArray ? "maxItems" : "maxLength", .number(Double(limit))))
            case .atLeast(let limit): found.append(("minimum", .number(limit)))
            case .above(let limit): found.append(("exclusiveMinimum", .number(limit)))
            case .atMost(let limit): found.append(("maximum", .number(limit)))
            case .pattern(let pattern):
                if let format = pattern.format { found.append(("format", .text(ExactString(format)))) }
                found.append(("pattern", .text(ExactString(pattern.source))))
            case .startsWith(let prefix): found.append(("pattern", .text(ExactString("^\\" + prefix + ".*"))))
            case .integer, .trim, .maxUnits, .relativePath, .rule: break
            }
        }
        if schema.isInteger, !schema.checks.contains(where: { if case .atMost = $0.kind { true } else { false } }) { found.append(("maximum", .number(largest))) }
        return found
    }
}

extension AgentSchema {
    var isInteger: Bool { checks.contains { if case .integer = $0.kind { true } else { false } } }
}
