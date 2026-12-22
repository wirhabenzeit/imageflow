// Ported from `yaml` 2.9.1 (https://eemeli.org/yaml), schema/core.
// Copyright Eemeli Aro <eemeli@gmail.com>, ISC licence: the notice is in YAMLReader.swift.

/// A value of the text with its place in it.
final class YAMLNode {
    enum Kind { case scalar(YAMLScalar), alias(String), map([(key: YAMLNode, value: YAMLNode?)]), seq([YAMLNode]) }
    var kind: Kind
    var anchor: String?
    /// Where what belongs to the value ends, comments included (`range[2]`).
    var nodeEnd = 0
    init(_ kind: Kind) { self.kind = kind }
}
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

    static func number(_ s: UTF16Text) throws -> Double? {
        if isOct(s) {
            guard s.count <= 19 else { throw YAMLUnsupported() }
            return s[2...].reduce(0) { $0 * 8 + Double($1 - 48) }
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
        guard let v = Double(text) else { throw YAMLUnsupported() }
        return negative ? -v : v
    }
}
