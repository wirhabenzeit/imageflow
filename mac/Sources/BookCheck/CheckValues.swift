import Foundation
import ImageFlowBookCore

/// What a check needs of JavaScript where it shows in an answer. The statuses of pages, templates and findings stay the JSON they are, so that what this version does not
/// know of them reaches the agent as well.
package extension Value {
    /// `!!value`.
    var isTruthy: Bool {
        switch self {
        case .null: return false
        case .bool(let flag): return flag
        case .number(let number): return number != 0 && !number.isNaN
        case .text(let text): return !text.text.isEmpty
        case .list, .record: return true
        }
    }
    var number: Double? { if case .number(let number) = self { return number }; return nil }
    var data: Data { Data(JSONText.compact(self)) }

    static func string(_ text: String) -> Value { .text(ExactString(text)) }
    static func count(_ number: Int) -> Value { .number(Double(number)) }
    /// `String(value)` of a scalar, as it stands within a sentence; "undefined" for none.
    static func written(_ value: Value?) -> String {
        guard let value else { return "undefined" }
        return value.text?.text ?? String(decoding: JSONText.compact(value), as: UTF8.self)
    }
}

package extension Record {
    /// Of fields in this order; the last of a key wins.
    static func of(_ fields: [(ExactString, Value)]) -> Record {
        var record = Record()
        for (key, value) in fields { record.set(key, value) }
        return record
    }
    func string(_ key: ExactString) -> String? { self[key]?.text?.text }
    func record(_ key: ExactString) -> Record { self[key]?.record ?? Record() }
    /// A count, such as a line.
    func whole(_ key: ExactString) -> Int? { self[key]?.number.flatMap(Int.init(exactly:)) }
    func list(_ key: ExactString) -> [Value] { self[key]?.list ?? [] }
    /// `record[key] || undefined`.
    func truthy(_ key: ExactString) -> Value? { self[key].flatMap { $0.isTruthy ? $0 : nil } }
    var keys: [ExactString] { entries.map(\.key) }

    /// `{ ...this, ...fields }` as JSON has it: a field without a value is gone.
    func with(_ fields: KeyValuePairs<ExactString, Value?>) -> Record {
        var copy = self
        for (key, value) in fields { if let value { copy.set(key, value) } else { copy = copy.removing([key]) } }
        return copy
    }
    func with(_ other: Record) -> Record {
        var copy = self
        for entry in other.entries { copy.set(entry.key, entry.value) }
        return copy
    }
    func without(_ keys: ExactString...) -> Record { filter { key, _ in !keys.contains(key) } }
    func filter(_ isKept: (ExactString, Value) -> Bool) -> Record { Record.of(entries.filter { isKept($0.key, $0.value) }.map { ($0.key, $0.value) }) }
}

package extension Sequence where Element: Hashable {
    /// `[...new Set(this)]`.
    var unique: [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// By bytes and UTF-16 units, as JavaScript looks at a text. What Swift takes for a character may hold more than the mark that is looked for.
package extension String {
    var endsWithStop: Bool { utf8.last == UInt8(ascii: ".") }
    /// `replace(/\.$/, '')`.
    var withoutStop: String { endsWithStop ? String(decoding: utf8.dropLast(), as: UTF8.self) : self }
    /// `replace(/\.+$/, '')`.
    var withoutStops: String { String(decoding: utf8.reversed().drop { $0 == UInt8(ascii: ".") }.reversed(), as: UTF8.self) }
    /// `replace(/\.?$/, '.')`.
    var withStop: String { endsWithStop ? self : self + "." }
    func starts(withBytesOf prefix: String) -> Bool { utf8.starts(with: prefix.utf8) }
    /// `slice(0, count)`; half a character at the end becomes U+FFFD.
    func firstUnits(_ count: Int) -> String { utf16.count <= count ? self : String(decoding: utf16.prefix(count), as: UTF16.self) }
}

/// "1 photo", "2 photos".
package func counted(_ number: Int, _ word: String) -> String { "\(number) \(word)" + (number == 1 ? "" : "s") }
