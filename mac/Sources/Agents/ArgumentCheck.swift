import Foundation
import ImageFlowBookCore

// What a construct means, in which order its problems are found and what is said of them is what Zod did in the Electron app: agents have been told these words since 1.0.
extension AgentSchema {
    /// What a schema makes of a value: the value with its defaults, trimmed, and what is wrong with it.
    struct Outcome {
        var value: JSON?
        var issues: [ArgumentIssue] = []
        var isAborted: Bool { issues.contains { $0.effect != .goesOn } }
    }

    /// `safeParse`. nil stands for a value that was not given.
    func check(_ value: JSON?) -> Outcome {
        var outcome = read(value)
        for check in checks { run(check, on: &outcome) }
        return outcome
    }

    private func read(_ value: JSON?) -> Outcome {
        func refused(_ type: String) -> Outcome { Outcome(value: value, issues: [.expected(type, value, message)]) }
        switch kind {
        case .string: return value?.string == nil ? refused("string") : Outcome(value: value)
        case .number: return value?.number?.isFinite == true ? Outcome(value: value) : refused("number")
        case .boolean: return value?.bool == nil ? refused("boolean") : Outcome(value: value)
        case .constant(let wanted): return oneOf(value, [wanted])
        case .oneOf(let options): return oneOf(value, options)
        case .described(let inner, _): return inner.check(value)
        case .optional(let inner):
            guard value == nil else { return inner.check(value) }
            // Only a default takes the place of nothing.
            return inner.presence == .defaulted ? inner.check(nil) : Outcome(value: nil)
        case .nullable(let inner): return value?.isNull == true ? Outcome(value: value) : inner.check(value)
        case .defaulted(let inner, let standard): return value == nil ? Outcome(value: standard.json) : inner.check(value)
        case .array(let item): return array(value, of: item)
        case .record(let key, let item): return record(value, key: key, item: item)
        case .object(let fields, _): return object(value, fields.list)
        case .union(let options): return union(value, options.map(\.schema))
        case .command(let options):
            guard let object = value?.object else { return refused("object") }
            if let op = object.string("op"), let option = options.first(where: { ExactString($0.op) == ExactString(op) }) { return option.schema.check(value) }
            let names = options.map { "'" + $0.op + "'" }.joined(separator: " | ")
            return Outcome(value: value, issues: [ArgumentIssue(path: [.key("op")], message: message ?? "Invalid discriminator value. Expected " + names)])
        }
    }
    private func oneOf(_ value: JSON?, _ options: [Value]) -> Outcome {
        if let value, options.contains(where: { isScalar(value) && Value(value) == $0 }) { return Outcome(value: value) }
        let names = options.map(ArgumentIssue.shown).joined(separator: "|")
        return Outcome(value: value, issues: [ArgumentIssue(message: message ?? (options.count == 1 ? "Invalid input: expected " : "Invalid option: expected one of ") + names)])
    }
    private func isScalar(_ value: JSON) -> Bool { value.object == nil && value.array == nil }

    private func array(_ value: JSON?, of item: AgentSchema) -> Outcome {
        guard let items = value?.array?.items else { return Outcome(value: value, issues: [.expected("array", value, message)]) }
        // One that is too long is refused before its items are looked at.
        for case (.maxLength(let limit), let message) in checks.prefix(while: \.isLength).map({ ($0.kind, $0.message) }) where items.count > limit {
            return Outcome(value: value, issues: [ArgumentIssue(message: message ?? self.message ?? ArgumentIssue.size("big", "array", "<=", Double(limit), "items"), effect: .stops)])
        }
        var read: [JSON] = [], issues: [ArgumentIssue] = []
        for (index, value) in items.enumerated() {
            let outcome = item.check(value)
            issues += outcome.issues.map { $0.under(.index(index)) }
            read.append(outcome.value ?? .null)
        }
        return Outcome(value: .list(read), issues: issues)
    }

    private func record(_ value: JSON?, key: AgentSchema, item: AgentSchema) -> Outcome {
        guard let object = value?.object else { return Outcome(value: value, issues: [.expected("record", value, message)]) }
        let read = JObject()
        var issues: [ArgumentIssue] = []
        for (name, value) in object.entries where ExactString(name) != Self.leftOut {
            let named = key.check(.string(name))
            guard named.issues.isEmpty, let name = named.value?.string else {
                issues.append(ArgumentIssue(path: [.key(name)], message: message ?? "Invalid key in record"))
                continue
            }
            let outcome = item.check(value)
            issues += outcome.issues.map { $0.under(.key(name)) }
            read[name] = outcome.value
        }
        return Outcome(value: .object(read), issues: issues)
    }
    /// Zod leaves this key out of a record it reads, whatever its value.
    private static let leftOut: ExactString = "__proto__"

    private func object(_ value: JSON?, _ fields: [Field]) -> Outcome {
        guard let object = value?.object else { return Outcome(value: value, issues: [.expected("object", value, message)]) }
        let read = JObject()
        var issues: [ArgumentIssue] = []
        for field in fields {
            let given = object[field.name]
            if given == nil && field.presence == .optional { continue }
            let outcome = field.schema.check(given)
            issues += outcome.issues.map { $0.under(.key(field.name)) }
            read[field.name] = outcome.value
        }
        let known = Set(fields.map { ExactString($0.name) }), unknown = object.keys.filter { !known.contains(ExactString($0)) }
        if !unknown.isEmpty {
            let names = unknown.map { "\"" + $0 + "\"" }.joined(separator: ", ")
            issues.append(ArgumentIssue(message: message ?? "Unrecognized key" + (unknown.count > 1 ? "s" : "") + ": " + names, effect: .goesOn, unknownKeys: unknown))
        }
        return Outcome(value: .object(read), issues: issues)
    }

    private func union(_ value: JSON?, _ options: [AgentSchema]) -> Outcome {
        var outcomes: [Outcome] = []
        for option in options {
            let outcome = option.check(value)
            if outcome.issues.isEmpty { return outcome }
            outcomes.append(outcome)
        }
        // The one option whose type fits is taken for the one that was meant.
        let meant = outcomes.filter { !$0.isAborted }
        return meant.count == 1 ? meant[0] : Outcome(value: value, issues: [ArgumentIssue(message: message ?? "Invalid input")])
    }

    // MARK: Checks

    private func run(_ check: Check, on outcome: inout Outcome) {
        // A length is looked at even where the type is wrong, if the value has one.
        if check.isLength ? outcome.issues.contains(where: { $0.effect == .stops }) : outcome.isAborted { return }
        guard let value = outcome.value else { return }
        func fail(_ message: @autoclosure () -> String, effect: ArgumentIssue.Effect = .goesOn) {
            outcome.issues.append(ArgumentIssue(message: check.message ?? self.message ?? message(), effect: effect))
        }
        switch check.kind {
        case .minLength(let limit):
            if let size = Self.length(value), size.count < limit { fail(ArgumentIssue.size("small", size.origin, ">=", Double(limit), size.unit)) }
        case .maxLength(let limit):
            if let size = Self.length(value), size.count > limit { fail(ArgumentIssue.size("big", size.origin, "<=", Double(limit), size.unit)) }
        case .atLeast(let limit): if let number = value.number, number < limit { fail(ArgumentIssue.size("small", "number", ">=", limit)) }
        case .above(let limit): if let number = value.number, number <= limit { fail(ArgumentIssue.size("small", "number", ">", limit)) }
        case .atMost(let limit): if let number = value.number, number > limit { fail(ArgumentIssue.size("big", "number", "<=", limit)) }
        case .integer:
            guard let number = value.number else { return }
            if number != number.rounded() { outcome.issues.append(.expected("int", value, check.message ?? self.message, effect: .stops)) }
            else if number > Self.largestInteger { fail(ArgumentIssue.size("big", "int", "<=", Self.largestInteger)) }
            else if number < -Self.largestInteger { fail(ArgumentIssue.size("small", "int", ">=", -Self.largestInteger)) }
        case .trim: outcome.value = value.string.map { .string(WrittenRule.trimmed($0)) }
        case .startsWith(let prefix): if let text = value.string, !text.utf8.starts(with: prefix.utf8) { fail("Invalid string: must start with \"" + prefix + "\"") }
        case .pattern(let pattern):
            if let text = value.string, pattern.expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) == nil { fail("Invalid input") }
        case .maxUnits(let limit): if let text = value.string, text.utf16.count > limit { fail("Invalid input") }
        case .relativePath(let folders): if let text = value.string, !WrittenRule.isRelativePath(text, in: folders) { fail("Invalid input") }
        case .rule(let rule): outcome.issues += rule.issues(value, check.message ?? self.message ?? "Invalid input")
        }
    }
    /// `Number.MAX_SAFE_INTEGER`
    private static let largestInteger = 9_007_199_254_740_991.0
    private static func length(_ value: JSON) -> (count: Int, origin: String, unit: String)? {
        if let text = value.string { return (text.unicodeScalars.count, "string", "characters") }
        return value.array.map { ($0.items.count, "array", "items") }
    }
}

extension AgentSchema.Check {
    var isLength: Bool {
        switch kind {
        case .minLength, .maxLength: return true
        default: return false
        }
    }
}
