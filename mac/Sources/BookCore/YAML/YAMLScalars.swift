// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), schema/core.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// A value of the text with its place in it.
final class YAMLNode {
    enum Kind { case scalar(YAMLScalar), alias(String), map([(key: YAMLNode, value: YAMLNode?)]), seq([YAMLNode]) }
    var kind: Kind
    var anchor: String?
    /// Of a scalar: its text, and how it was written.
    var source: UTF16Text = [], style = YAMLStyle.plain
    var hasTag = false, hasComment = false
    /// Of a key: whether its text has comments or blank lines, or parts with a tag, which its name would show (`YAMLKeyText`).
    var hasExtras = false
    /// The tag of a value that is another object in JavaScript ("timestamp", "set"); `kind` is then only what it was read from.
    var object: String?
    /// Where what belongs to the value ends, comments included (`range[2]`).
    var nodeEnd = 0
    init(_ kind: Kind) { self.kind = kind }
}
enum YAMLStyle { case plain, singleQuoted, doubleQuoted, block }
/// A scalar as the core schema reads it. Two keys of a mapping are the same when these are equal.
enum YAMLScalar: Hashable { case null, bool(Bool), number(Double), string(UTF16Text) }

/// The tests of the core schema's scalars, used to read a plain scalar and to decide whether a string needs quotes.
enum YAMLCore {
    static func isNull(_ s: UTF16Text) -> Bool { s.isEmpty || ["~", "null", "Null", "NULL"].contains { s == units($0) } }
    static func bool(_ s: UTF16Text) -> Bool? {
        if ["true", "True", "TRUE"].contains(where: { s == units($0) }) { return true }
        if ["false", "False", "FALSE"].contains(where: { s == units($0) }) { return false }
        return nil
    }
    private static func digit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    static func isOct(_ s: UTF16Text) -> Bool { s.count > 2 && s[0] == 48 && s[1] == unit("o") && s[2...].allSatisfy { $0 >= 48 && $0 <= 55 } }
    static func isHex(_ s: UTF16Text) -> Bool { s.count > 2 && s[0] == 48 && s[1] == unit("x") && s[2...].allSatisfy { digit($0) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) } }
    private static func unsigned(_ s: UTF16Text) -> ArraySlice<UInt16> { s.first == unit("+") || s.first == unit("-") ? s[1...] : s[...] }
    static func isInt(_ s: UTF16Text) -> Bool { let r = unsigned(s); return !r.isEmpty && r.allSatisfy(digit) }
    static func special(_ s: UTF16Text) -> Double? {
        if [".nan", ".NaN", ".NAN"].contains(where: { s == units($0) }) { return .nan }
        let r = UTF16Text(unsigned(s))
        guard [".inf", ".Inf", ".INF"].contains(where: { r == units($0) }) else { return nil }
        return s.first == unit("-") ? -.infinity : .infinity
    }
    /// `[-+]?(\.[0-9]+|[0-9]+(\.[0-9]*)?)`, with an exponent or, without one, with a point.
    static func isFloat(_ s: UTF16Text) -> Bool {
        let r = UTF16Text(unsigned(s))
        var i = 0
        while i < r.count, digit(r[i]) { i += 1 }
        let whole = i
        var fraction = 0, point = false
        if i < r.count, r[i] == unit(".") { point = true; i += 1; while i < r.count, digit(r[i]) { i += 1; fraction += 1 } }
        guard whole > 0 || fraction > 0 else { return false }
        if i == r.count { return point }
        guard r[i] == unit("e") || r[i] == unit("E") else { return false }
        i += 1
        if i < r.count, r[i] == unit("+") || r[i] == unit("-") { i += 1 }
        let digits = i
        while i < r.count, digit(r[i]) { i += 1 }
        return i == r.count && i > digits
    }
    /// Whether a plain scalar with this text would be read as anything but a string.
    static func isNotString(_ s: UTF16Text) -> Bool { isNull(s) || bool(s) != nil || isOct(s) || isInt(s) || isHex(s) || special(s) != nil || isFloat(s) }

    static func number(_ s: UTF16Text) -> Double? {
        if isOct(s) {
            // As hexadecimal, which Swift rounds as JavaScript does, however long it is.
            var bits: [UInt16] = Array(repeating: 0, count: (s.count - 2) % 4)
            for digit in s[2...] { bits += [(digit >> 2) & 1, (digit >> 1) & 1, digit & 1] }
            var digits = "0x"
            for at in stride(from: 0, to: bits.count, by: 4) { digits += String(bits[at..<(at + 4)].reduce(0) { $0 << 1 | $1 }, radix: 16) }
            return Double(digits + "p0")
        }
        if isHex(s) { return Double(String(decoding: s, as: UTF16.self) + "p0") }
        if let v = special(s) { return v }
        guard isInt(s) || isFloat(s) else { return nil }
        // parseInt and parseFloat take forms strtod-like readers differ on: a bare point on either side, a plus.
        var text = String(decoding: s, as: UTF16.self)
        let negative = text.begins(with: "-")
        if negative || text.begins(with: "+") { text.removeFirst() }
        if text.begins(with: ".") { text = "0" + text }
        if let point = text.firstIndex(where: { $0 == "." }), let next = text[point...].dropFirst().first, next == "e" || next == "E" { text.insert("0", at: text.index(after: point)) }
        if text.ends(with: ".") { text += "0" }
        return Double(text).map { negative ? -$0 : $0 }
    }
}
