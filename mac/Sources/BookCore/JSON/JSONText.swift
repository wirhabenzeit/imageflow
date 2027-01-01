import Foundation

/// How the files of a book are written: UTF-8, two spaces for each level, an empty list or record as `[]` or `{}`, the keys in the order in which the book has them, and a line feed
/// at the end. Numbers and texts have one spelling each, that of ECMAScript's `JSON.stringify`. So the same book is the same bytes, whichever version of the app wrote it
/// (docs/development/native/document-core.md, "The files of a book").
public enum JSONText {
    /// A whole file.
    public static func file(_ record: Record) -> [UInt8] {
        var out: [UInt8] = []
        write(record, indent: 0, to: &out)
        out.append(0x0A)
        return out
    }
    static func file(_ object: JObject) -> [UInt8] { file(Record(object)) }

    /// `JSON.stringify(value)`: no white space.
    public static func compact(_ value: Value) -> [UInt8] {
        var out: [UInt8] = []
        writeCompact(value, to: &out)
        return out
    }

    // MARK: Pieces of a file

    private static let spaces = [UInt8](repeating: 0x20, count: 64)
    static func newLine(_ indent: Int, to out: inout [UInt8]) {
        out.append(0x0A)
        if indent <= spaces.count { out.append(contentsOf: spaces[..<indent]) } else { out.append(contentsOf: repeatElement(0x20, count: indent)) }
    }

    /// `indent` is that of the line the value begins on.
    static func write(_ value: Value, indent: Int, to out: inout [UInt8]) {
        switch value {
        case .list(let items) where !items.isEmpty:
            out.append(UInt8(ascii: "["))
            for (n, item) in items.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                newLine(indent + 2, to: &out)
                write(item, indent: indent + 2, to: &out)
            }
            newLine(indent, to: &out)
            out.append(UInt8(ascii: "]"))
        case .record(let record): write(record, indent: indent, to: &out)
        default: writeCompact(value, to: &out)
        }
    }
    static func write(_ record: Record, indent: Int, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "{"))
        for (n, entry) in record.entries.enumerated() {
            if n > 0 { out.append(UInt8(ascii: ",")) }
            newLine(indent + 2, to: &out)
            writeText(entry.key.text, to: &out)
            out.append(contentsOf: ": ".utf8)
            write(entry.value, indent: indent + 2, to: &out)
        }
        if !record.isEmpty { newLine(indent, to: &out) }
        out.append(UInt8(ascii: "}"))
    }
    static func writeCompact(_ value: Value, to out: inout [UInt8]) {
        switch value {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .number(let n): out.append(contentsOf: number(n).utf8)
        case .text(let s): writeText(s.text, to: &out)
        case .list(let items):
            out.append(UInt8(ascii: "["))
            for (n, item) in items.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                writeCompact(item, to: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .record(let record):
            out.append(UInt8(ascii: "{"))
            for (n, entry) in record.entries.enumerated() {
                if n > 0 { out.append(UInt8(ascii: ",")) }
                writeText(entry.key.text, to: &out)
                out.append(UInt8(ascii: ":"))
                writeCompact(entry.value, to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)
    static func writeText(_ text: String, to out: inout [UInt8]) {
        out.append(UInt8(ascii: "\""))
        var text = text
        text.withUTF8 { bytes in
            var plain = 0   // where the bytes begin that are copied as they are
            for (at, byte) in bytes.enumerated() where byte < 0x20 || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") {
                out.append(contentsOf: bytes[plain..<at])
                plain = at + 1
                out.append(UInt8(ascii: "\\"))
                switch byte {
                case 0x08: out.append(UInt8(ascii: "b"))
                case 0x09: out.append(UInt8(ascii: "t"))
                case 0x0A: out.append(UInt8(ascii: "n"))
                case 0x0C: out.append(UInt8(ascii: "f"))
                case 0x0D: out.append(UInt8(ascii: "r"))
                case 0..<0x20: out.append(contentsOf: [UInt8(ascii: "u"), 0x30, 0x30, hexDigits[Int(byte >> 4)], hexDigits[Int(byte & 15)]])
                default: out.append(byte)
                }
            }
            out.append(contentsOf: bytes[plain...])
        }
        out.append(UInt8(ascii: "\""))
    }

    /// ECMAScript's `Number::toString`. `JSON.stringify` writes a number that is not finite as `null`, and -0 as `0`.
    public static func number(_ value: Double) -> String {
        if !value.isFinite { return "null" }
        if value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
        // Swift prints the shortest digits that read back as the same number, as ECMAScript asks; only their form differs.
        // `digits` are those of 0.digits * 10^point.
        let parts = "\(abs(value))".split(separator: "e")
        let decimal = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        let whole = decimal[0], fraction = decimal.count > 1 ? decimal[1] : ""
        let leading = (whole + fraction).prefix { $0 == "0" }.count
        let point = whole.count - leading + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
        var digits = String((whole + fraction).dropFirst(leading))
        while digits.count > 1 && digits.last == "0" { digits.removeLast() }

        let sign = value < 0 ? "-" : "", count = digits.count
        if count <= point && point <= 21 { return sign + digits + String(repeating: "0", count: point - count) }
        if 0 < point && point <= 21 { return sign + digits.prefix(point) + "." + digits.dropFirst(point) }
        if -6 < point && point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
        let exponent = point - 1
        return sign + digits.prefix(1) + (count > 1 ? "." + digits.dropFirst() : "") + "e" + (exponent < 0 ? "-" : "+") + String(abs(exponent))
    }
}
