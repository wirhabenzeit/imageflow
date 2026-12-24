import Foundation
import ImageFlowBookCore

extension ArgumentRules {
    /// What a schema makes of a value: the value with its defaults, trimmed, and what is wrong with it.
    struct Outcome {
        var value: JSON?
        var issues: [ArgumentIssue] = []
        var isAborted: Bool { issues.contains { $0.effect != .goesOn } }
    }

    /// `safeParse`. nil stands for a value that was not given.
    func check(_ value: JSON?, against place: Place) -> Outcome {
        let schema = schemas[place]
        var outcome = read(value, schema)
        for check in schema.checks { run(check, of: schema, on: &outcome) }
        return outcome
    }

    private func read(_ value: JSON?, _ schema: Schema) -> Outcome {
        func refused(_ type: String) -> Outcome { Outcome(value: value, issues: [.expected(type, value, schema.message)]) }
        switch schema.kind {
        case .string: return value?.string == nil ? refused("string") : Outcome(value: value)
        case .number: return value?.number?.isFinite == true ? Outcome(value: value) : refused("number")
        case .boolean: return value?.bool == nil ? refused("boolean") : Outcome(value: value)
        case .oneOf(let options):
            if let value, options.contains(where: { isScalar(value) && Value(value) == $0 }) { return Outcome(value: value) }
            let names = options.map(ArgumentIssue.shown).joined(separator: "|")
            return Outcome(value: value, issues: [ArgumentIssue(message: schema.message ?? (options.count == 1 ? "Invalid input: expected " : "Invalid option: expected one of ") + names)])
        case .optional(let inner):
            guard value == nil else { return check(value, against: inner) }
            // Only a default takes the place of nothing.
            if case .defaulted = schemas[inner].kind { return check(nil, against: inner) }
            return Outcome(value: nil)
        case .nullable(let inner): return value?.isNull == true ? Outcome(value: value) : check(value, against: inner)
        case .defaulted(let inner, let standard): return value == nil ? Outcome(value: standard.json) : check(value, against: inner)
        case .array(let item): return array(value, schema, of: item)
        case .record(let key, let item): return record(value, schema, key: key, item: item)
        case .object(let fields): return object(value, schema, fields)
        case .union(let options): return union(value, schema, options)
        case .choice(let key, let options):
            guard let object = value?.object else { return refused("object") }
            if let name = object.string(key), let option = options.first(where: { ExactString($0.name) == ExactString(name) }) { return check(value, against: option.schema) }
            let names = options.map { "'" + $0.name + "'" }.joined(separator: " | ")
            return Outcome(value: value, issues: [ArgumentIssue(path: [.key(key)], message: schema.message ?? "Invalid discriminator value. Expected " + names)])
        }
    }
    private func isScalar(_ value: JSON) -> Bool { value.object == nil && value.array == nil }

    private func array(_ value: JSON?, _ schema: Schema, of item: Place) -> Outcome {
        guard let items = value?.array?.items else { return Outcome(value: value, issues: [.expected("array", value, schema.message)]) }
        // One that is too long is refused before its items are looked at.
        for case (.maxLength(let limit), let message) in schema.checks.prefix(while: \.isLength).map({ ($0.kind, $0.message) }) where items.count > limit {
            return Outcome(value: value, issues: [ArgumentIssue(message: message ?? schema.message ?? ArgumentIssue.size("big", "array", "<=", Double(limit), "items"), effect: .stops)])
        }
        var read: [JSON] = [], issues: [ArgumentIssue] = []
        for (index, value) in items.enumerated() {
            let outcome = check(value, against: item)
            issues += outcome.issues.map { $0.under(.index(index)) }
            read.append(outcome.value ?? .null)
        }
        return Outcome(value: .list(read), issues: issues)
    }

    private func record(_ value: JSON?, _ schema: Schema, key: Place, item: Place) -> Outcome {
        guard let object = value?.object else { return Outcome(value: value, issues: [.expected("record", value, schema.message)]) }
        let read = JObject()
        var issues: [ArgumentIssue] = []
        for (name, value) in object.entries where ExactString(name) != Self.leftOut {
            let named = check(.string(name), against: key)
            guard named.issues.isEmpty, let name = named.value?.string else {
                issues.append(ArgumentIssue(path: [.key(name)], message: schema.message ?? "Invalid key in record"))
                continue
            }
            let outcome = check(value, against: item)
            issues += outcome.issues.map { $0.under(.key(name)) }
            read[name] = outcome.value
        }
        return Outcome(value: .object(read), issues: issues)
    }
    /// Zod leaves this key out of a record it reads, whatever its value.
    private static let leftOut: ExactString = "__proto__"

    private func object(_ value: JSON?, _ schema: Schema, _ fields: [Field]) -> Outcome {
        guard let object = value?.object else { return Outcome(value: value, issues: [.expected("object", value, schema.message)]) }
        let read = JObject()
        var issues: [ArgumentIssue] = []
        for field in fields {
            let given = object[field.name]
            if given == nil && field.presence == .optional { continue }
            let outcome = check(given, against: field.schema)
            issues += outcome.issues.map { $0.under(.key(field.name)) }
            read[field.name] = outcome.value
        }
        let known = Set(fields.map { ExactString($0.name) }), unknown = object.keys.filter { !known.contains(ExactString($0)) }
        if !unknown.isEmpty {
            let names = unknown.map { "\"" + $0 + "\"" }.joined(separator: ", ")
            issues.append(ArgumentIssue(message: schema.message ?? "Unrecognized key" + (unknown.count > 1 ? "s" : "") + ": " + names, effect: .goesOn, unknownKeys: unknown))
        }
        return Outcome(value: .object(read), issues: issues)
    }

    private func union(_ value: JSON?, _ schema: Schema, _ options: [Place]) -> Outcome {
        var outcomes: [Outcome] = []
        for option in options {
            let outcome = check(value, against: option)
            if outcome.issues.isEmpty { return outcome }
            outcomes.append(outcome)
        }
        // The one option whose type fits is taken for the one that was meant.
        let meant = outcomes.filter { !$0.isAborted }
        return meant.count == 1 ? meant[0] : Outcome(value: value, issues: [ArgumentIssue(message: schema.message ?? "Invalid input")])
    }

    // MARK: Checks

    private func run(_ check: Check, of schema: Schema, on outcome: inout Outcome) {
        // A length is looked at even where the type is wrong, if the value has one.
        if check.isLength ? outcome.issues.contains(where: { $0.effect == .stops }) : outcome.isAborted { return }
        guard let value = outcome.value else { return }
        func fail(_ message: @autoclosure () -> String, effect: ArgumentIssue.Effect = .goesOn) {
            outcome.issues.append(ArgumentIssue(message: check.message ?? schema.message ?? message(), effect: effect))
        }
        switch check.kind {
        case .minLength(let limit):
            if let size = Self.length(value), size.count < limit { fail(ArgumentIssue.size("small", size.origin, ">=", Double(limit), size.unit)) }
        case .maxLength(let limit):
            if let size = Self.length(value), size.count > limit { fail(ArgumentIssue.size("big", size.origin, "<=", Double(limit), size.unit)) }
        case .atLeast(let limit): if let number = value.number, number < limit { fail(ArgumentIssue.size("small", "number", ">=", limit)) }
        case .above(let limit): if let number = value.number, number <= limit { fail(ArgumentIssue.size("small", "number", ">", limit)) }
        case .atMost(let limit): if let number = value.number, number > limit { fail(ArgumentIssue.size("big", "number", "<=", limit)) }
        case .below(let limit): if let number = value.number, number >= limit { fail(ArgumentIssue.size("big", "number", "<", limit)) }
        case .integer:
            guard let number = value.number else { return }
            if number != number.rounded() { outcome.issues.append(.expected("int", value, check.message ?? schema.message, effect: .stops)) }
            else if number > Self.largestInteger { fail(ArgumentIssue.size("big", "int", "<=", Self.largestInteger)) }
            else if number < -Self.largestInteger { fail(ArgumentIssue.size("small", "int", ">=", -Self.largestInteger)) }
        case .trim: outcome.value = value.string.map { .string(WrittenRule.trimmed($0)) }
        case .startsWith(let prefix): if let text = value.string, !text.utf8.starts(with: prefix.utf8) { fail("Invalid string: must start with \"" + prefix + "\"") }
        case .pattern(let pattern):
            if let text = value.string, pattern.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil { fail("Invalid input") }
        case .maxUnits(let limit): if let text = value.string, text.utf16.count > limit { fail("Invalid input") }
        case .relativePath(let folders): if let text = value.string, !WrittenRule.isRelativePath(text, in: folders) { fail("Invalid input") }
        case .rule(let rule): outcome.issues += rule.issues(value, check.message ?? schema.message ?? "Invalid input")
        }
    }
    /// `Number.MAX_SAFE_INTEGER`
    private static let largestInteger = 9_007_199_254_740_991.0
    private static func length(_ value: JSON) -> (count: Int, origin: String, unit: String)? {
        if let text = value.string { return (text.unicodeScalars.count, "string", "characters") }
        return value.array.map { ($0.items.count, "array", "items") }
    }
}

extension ArgumentRules.Check {
    var isLength: Bool {
        switch kind {
        case .minLength, .maxLength: return true
        default: return false
        }
    }
}
