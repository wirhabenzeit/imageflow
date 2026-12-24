// src/parameters.ts: whether a value is allowed for a parameter, and what is wrong with a list.

extension Parameter {
    /// Whether the book takes this value.
    public func allows(_ value: Value) -> Bool { accepts(value.json) }
    /// What `maxLength` counts of a text, and that limit; nil without one.
    public func length(of text: String) -> (count: Int, limit: Int)? {
        guard case .string(let limit?, let isMarkdown) = kind else { return nil }
        return (isMarkdown ? visibleLength(ofFormatted: text) : text.utf16.count, limit)
    }
    /// The text of a value as a reader sees it, without the marks of inline Markdown.
    public func plainText(_ text: String) -> String {
        guard case .string(_, true) = kind else { return text }
        return visibleText(ofFormatted: text)
    }
    /// A new item of this list, with the defaults and an ID that none of `items` has; nil for another parameter.
    public func newItem(beside items: [Value]) -> Value? {
        guard case .list(let fields, _, _) = kind else { return nil }
        var item = Record()
        item.set("id", .text(ExactString(Self.newItemID(beside: items))))
        for (key, field) in fields.entries { item.set(ExactString(key), field.defaultValue) }
        return .record(item)
    }
    public static func newItemID(beside items: [Value]) -> String { ListItems(items.compactMap { $0.record?.object }, path: "").newID(.system) }

    /// `isParameterValue`
    func accepts(_ value: JSON) -> Bool {
        switch kind {
        case .boolean: return value.bool != nil
        case .number(let min, let max, let isInteger):
            guard let n = value.number, n.isFinite, !isInteger || n == n.rounded() else { return false }
            return n >= min ?? -.infinity && n <= max ?? .infinity
        case .string(let maxLength, let isMarkdown):
            guard let text = value.string else { return false }
            return maxLength.map { (isMarkdown ? visibleLength(ofFormatted: text) : text.utf16.count) <= $0 } ?? true
        case .options(let options): return value.string.map { text in options.contains { sameBytes($0, text) } } ?? false
        case .color: return value.string.map(isColor) ?? false
        case .date(let min, let max):
            guard let date = value.string, isDate(date) else { return false }
            if let min, !min.isEmpty, precedes(date, min) { return false }
            if let max, !max.isEmpty, precedes(max, date) { return false }
            return true
        case .file: return value.string.map { $0.isEmpty || BookSchema.isIdentifier($0) } ?? false
        case .list: return listProblems(in: value).isEmpty
        }
    }

    /// `listProblems`: what is wrong with the value of a list parameter, one message per problem, items counted from 1.
    func listProblems(in value: JSON) -> [String] {
        guard case .list(let fields, let min, let max) = kind, let items = value.array?.items else { return ["is not a list of items"] }
        var problems: [String] = []
        if let min, items.count < min { problems.append("has \(items.count) items; it needs at least \(min)") }
        if let max, items.count > max { problems.append("has \(items.count) items; it allows at most \(max)") }
        var seen = Set<ExactString>()
        for (index, item) in items.enumerated() {
            let name = "item \(index + 1)"
            guard let item = item.object else { problems.append(name + " is not an object"); continue }
            if let id = item.string("id"), BookSchema.isIdentifier(id) {
                if !seen.insert(ExactString(id)).inserted { problems.append(name + " repeats the id " + id) }
            } else { problems.append(name + " has no valid id") }
            for (key, value) in item.entries where !sameBytes(key, "id") {
                guard let field = fields[key] else { problems.append(name + " has a field " + key + " the list does not declare"); continue }
                if !field.accepts(value) { problems.append(name + " · " + field.label + " has a value the template does not allow") }
            }
        }
        return problems
    }
}

/// `#` and six hexadecimal digits.
func isColor(_ s: String) -> Bool { s.utf8.count == 7 && s.utf8.first == UInt8(ascii: "#") && s.utf8.dropFirst().allSatisfy { hexDigit($0) != nil } }

/// zod's `z.iso.date()`: YYYY-MM-DD, a day of the Gregorian calendar.
func isDate(_ s: String) -> Bool {
    let bytes = Array(s.utf8)
    guard bytes.count == 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-") else { return false }
    var digits = bytes
    digits.remove(at: 7)
    digits.remove(at: 4)
    guard digits.allSatisfy(isDigit) else { return false }
    let number = digits.reduce(0) { $0 * 10 + Int($1 - UInt8(ascii: "0")) }
    let year = number / 10_000, month = number / 100 % 100, day = number % 100
    let isLeap = year % 4 == 0 && year % 100 != 0 || year % 400 == 0
    let lengths = [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    return (1...12).contains(month) && day >= 1 && day <= lengths[month - 1]
}
