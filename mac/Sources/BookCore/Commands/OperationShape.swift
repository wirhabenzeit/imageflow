// The form of the operations that a book carries out. Agents are told of it in `CommandSchemas.swift` of the agent contract. A batch is checked
// whole before any of it runs. The first problem counts, in zod's words, because agents read them.

/// Checks a value: what is wrong with it, or nil. A missing field is checked as nil.
struct Check: Sendable {
    let problem: @Sendable (JSON?) -> String?

    static let anything = Check { _ in nil }
    static let onlyTrue = Check { $0?.bool == true ? nil : "Invalid input: expected true" }
    static func oneOf(_ options: String...) -> Check {
        Check { value in
            if let text = value?.string, options.contains(where: { sameBytes($0, text) }) { return nil }
            return "Invalid option: expected one of " + options.map { "\"" + $0 + "\"" }.joined(separator: "|")
        }
    }
    /// The ID of a layout, a box, a parameter.
    static let id = Check { value in
        guard let text = value?.string else { return expected("string", value) }
        if !BookSchema.hasIdentifierForm(text) { return "Use letters, digits, underscores, or hyphens." }
        if BookSchema.isInheritedName(text) { return "This identifier is reserved." }
        return text.utf16.count > 256 ? "Identifiers must be at most 256 characters." : nil
    }
    /// The title of a book: a text that is more than white space.
    static let title = Check { value in
        guard let text = value?.string else { return expected("string", value) }
        return trimmed(text).isEmpty ? "Too small: expected string to have >=1 characters" : nil
    }
    static func number(_ range: ClosedRange<Double>) -> Check {
        Check { value in
            guard let number = value?.number else { return expected("number", value) }
            if number < range.lowerBound { return "Too small: expected number to be >=" + JSONText.number(range.lowerBound) }
            return number > range.upperBound ? "Too big: expected number to be <=" + JSONText.number(range.upperBound) : nil
        }
    }
    /// Values by ID, `z.record(id, …)`.
    static func records(of item: Check) -> Check {
        Check { value in
            guard let object = value?.object else { return expected("record", value) }
            for (key, value) in object.entries where !sameBytes(key, droppedKey) {
                if id.problem(.string(key)) != nil { return "Invalid key in record" }
                if let problem = item.problem(value) { return problem }
            }
            return nil
        }
    }
    static let parameterValues = records(of: parameterValue)
    /// A spread's ID, or "$" and the name an earlier operation of the batch gave a new spread.
    static let spread = Check { value in
        if id.problem(value) == nil { return nil }
        if let text = value?.string, text.begins(with: "$"), id.problem(.string(text.withoutFirstByte)) == nil { return nil }
        return "Use a spread ID or a string such as \"$chapter\" for a batch reference."
    }
    /// What a parameter can be set to: a scalar, or the items of a list as flat records.
    static let parameterValue = Check { value in
        func isScalar(_ value: JSON) -> Bool {
            switch value {
            case .string, .bool: return true
            case .number(let n): return n.isFinite
            default: return false
            }
        }
        guard let value else { return "Invalid input" }
        func isItem(_ item: JSON) -> Bool { item.object?.entries.allSatisfy { key, value in sameBytes(key, droppedKey) || isScalar(value) } ?? false }
        let isList = value.array?.items.allSatisfy(isItem) ?? false
        return isScalar(value) || isList ? nil : "Invalid input"
    }
    /// zod leaves this key out of a record it reads, whatever its value.
    static let droppedKey = "__proto__"
    /// The value as the TypeScript rules get it from the schema.
    static func readParameterValue(_ value: JSON) -> JSON {
        guard let items = value.array?.items else { return value }
        return .list(items.map { item in item.object.map { .record($0.entries.filter { !sameBytes($0.key, droppedKey) }) } ?? item })
    }
    static func nullable(_ check: Check) -> Check { Check { value in value?.isNull == true ? nil : check.problem(value) } }

    static func expected(_ type: String, _ value: JSON?) -> String {
        let received: String
        switch value {
        case nil: received = "undefined"
        case .null?: received = "null"
        case .bool?: received = "boolean"
        case .number?: received = "number"
        case .string?: received = "string"
        case .array?: received = "array"
        case .object?: received = "object"
        }
        return "Invalid input: expected " + type + ", received " + received
    }
}

/// An object with these fields and no others, `z.strictObject`.
struct OperationShape: Sendable {
    struct Field: Sendable { let name: String, check: Check, isOptional: Bool }
    let fields: [Field]
    /// What is wrong between fields that are fine by themselves.
    let rule: @Sendable (JObject) -> String?

    init(_ fields: [Field], rule: @escaping @Sendable (JObject) -> String? = { _ in nil }) { self.fields = fields; self.rule = rule }

    static func required(_ name: String, _ check: Check) -> Field { Field(name: name, check: check, isOptional: false) }
    static func optional(_ name: String, _ check: Check) -> Field { Field(name: name, check: check, isOptional: true) }

    var check: Check {
        Check { value in
            guard let object = value?.object else { return Check.expected("object", value) }
            for field in fields {
                if field.isOptional && !object.has(field.name) { continue }
                if let problem = field.check.problem(object[field.name]) { return problem }
            }
            let unknown = object.keys.filter { key in !fields.contains { sameBytes($0.name, key) } }
            if !unknown.isEmpty { return (unknown.count == 1 ? "Unrecognized key: " : "Unrecognized keys: ") + unknown.map { "\"" + $0 + "\"" }.joined(separator: ", ") }
            return rule(object)
        }
    }

    /// What part of a photo a box shows.
    static let centreFields = [required("centerX", .number(0...1)), required("centerY", .number(0...1))]
    static let placementFields = centreFields + [required("zoom", .number(1...20))]

    // MARK: Addresses

    /// `spread` with an optional `page`, or `cover: true`.
    static let addressFields = [optional("spread", .spread), optional("page", .oneOf("left", "right")), optional("cover", .onlyTrue)]
    static func addressProblem(_ object: JObject) -> String? {
        let isValid = object.has("cover") ? !object.has("spread") && !object.has("page") : object.has("spread")
        return isValid ? nil : "Choose a spread (with an optional page) or cover: true."
    }
    /// A box by its state and ID.
    static let box = OperationShape(addressFields + [required("box", .id)], rule: addressProblem)
}

/// The fields of one operation, whose form was checked. What a command still finds missing or of another type is a
/// mistake in its shape, and is refused like any malformed operation.
struct OperationFields {
    private let object: JObject
    init(_ object: JObject) { self.object = object }

    func has(_ key: String) -> Bool { object.has(key) }
    func value(_ key: String) throws -> JSON { try found(object[key], key) }
    func text(_ key: String) throws -> String { try found(object.string(key), key) }
    func optionalText(_ key: String) -> String? { object.string(key) }
    func fields(_ key: String) throws -> OperationFields { OperationFields(try found(object.object(key), key)) }
    /// The records under `key` as the TypeScript rules get them from the schema, each read by `read`; none if it was left out.
    func records(_ key: String, _ read: (JObject) -> JObject) -> JObject { entries(key) { value in value.object.map { .object(read($0)) } ?? value } }
    /// Values by the ID of their parameter.
    func parameterValues(_ key: String) -> JObject { entries(key, Check.readParameterValue) }
    private func entries(_ key: String, _ read: (JSON) -> JSON) -> JObject {
        let given = object.object(key)?.entries ?? []
        return JObject(given.filter { !sameBytes($0.key, Check.droppedKey) }.map { ($0.key, read($0.value)) })
    }
    /// The state these fields address.
    func state() throws -> StateAddress {
        object.has("cover") ? .cover : .spread(try text("spread"), page: object.string("page").flatMap(PageSide.init))
    }
    private func found<T>(_ value: T?, _ key: String) throws -> T {
        guard let value else { throw CommandError(invalid: "The field " + key + " is missing or has another type.") }
        return value
    }
}

/// The state a command works on: the cover, a spread, or one page of a spread shown as pages.
enum StateAddress: Equatable {
    case cover
    /// By ID or batch reference.
    case spread(String, page: PageSide?)
    var page: PageSide? { if case .spread(_, let page) = self { return page }; return nil }
}
