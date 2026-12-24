import Foundation

/// Why a text is no JSON this library reads.
public struct JSONError: Error, Equatable, LocalizedError {
    public enum Reason: Equatable, Sendable {
        case invalid(String)
        /// Valid JSON that a Swift string cannot hold: half a character (`"\ud800"`). JavaScript would keep it.
        case halfCharacter
        case tooDeep

        var description: String {
            switch self {
            case .invalid(let what): return what
            case .halfCharacter: return "A text holds half a character"
            case .tooDeep: return "The values are nested too deeply"
            }
        }
    }
    public let reason: Reason
    /// The byte at which reading stopped.
    public let position: Int

    public var errorDescription: String? { "\(reason.description) at position \(position)" }
}

/// `JSON.parse`.
public struct JSONParser {
    /// Books nest about 12 levels; more only an unknown key can hold. What reads, checks, copies and merges a book calls
    /// itself for each level, and a thread of Swift's pool has 512 KB of stack: a debug build gets past 300 levels there.
    static let maximumDepth = 256

    private let bytes: UnsafeBufferPointer<UInt8>
    private var at = 0
    private let replacesHalfCharacters: Bool
    private init(_ bytes: UnsafeBufferPointer<UInt8>, _ replacesHalfCharacters: Bool) { self.bytes = bytes; self.replacesHalfCharacters = replacesHalfCharacters }

    /// `replacingHalfCharacters`: for a text that is shown and never written again, with U+FFFD for what a string cannot hold.
    public static func parse(_ bytes: [UInt8], replacingHalfCharacters: Bool = false) throws -> JSON {
        try bytes.withUnsafeBufferPointer { buffer in
            var parser = JSONParser(buffer, replacingHalfCharacters)
            parser.skipSpace()
            let value = try parser.value(depth: 0)
            parser.skipSpace()
            if parser.at != buffer.count { throw parser.invalid("Unexpected token") }
            return value
        }
    }
    public static func parse(_ data: Data) throws -> JSON { try parse(Array(data)) }
    public static func parse(_ text: String) throws -> JSON { try parse(Array(text.utf8)) }

    private var next: UInt8? { at < bytes.count ? bytes[at] : nil }
    private func invalid(_ what: String) -> JSONError { JSONError(reason: .invalid(at < bytes.count ? what : "Unexpected end of JSON input"), position: at) }
    private mutating func skipSpace() { while let b = next, b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { at += 1 } }
    private mutating func take(_ character: Unicode.Scalar) -> Bool {
        guard next == UInt8(ascii: character) else { return false }
        at += 1
        return true
    }

    private mutating func value(depth: Int) throws -> JSON {
        guard depth < Self.maximumDepth else { throw JSONError(reason: .tooDeep, position: at) }
        switch next {
        case UInt8(ascii: "{"): return .object(try object(depth: depth))
        case UInt8(ascii: "["): return .array(try array(depth: depth))
        case UInt8(ascii: "\""): return .string(try string())
        case UInt8(ascii: "t"): try word("true"); return .bool(true)
        case UInt8(ascii: "f"): try word("false"); return .bool(false)
        case UInt8(ascii: "n"): try word("null"); return .null
        default: return .number(try number())
        }
    }
    private mutating func object(depth: Int) throws -> JObject {
        at += 1
        let object = JObject()
        skipSpace()
        if take("}") { return object }
        repeat {
            skipSpace()
            guard next == UInt8(ascii: "\"") else { throw invalid("Expected a key") }
            let key = try string()
            skipSpace()
            guard take(":") else { throw invalid("Expected ':'") }
            skipSpace()
            object.append(key, try value(depth: depth + 1))
            skipSpace()
        } while take(",")
        guard take("}") else { throw invalid("Expected ',' or '}'") }
        object.finishAppending()
        return object
    }
    private mutating func array(depth: Int) throws -> JArray {
        at += 1
        let array = JArray()
        skipSpace()
        if take("]") { return array }
        repeat {
            skipSpace()
            array.items.append(try value(depth: depth + 1))
            skipSpace()
        } while take(",")
        guard take("]") else { throw invalid("Expected ',' or ']'") }
        return array
    }
    private mutating func word(_ word: String) throws {
        guard bytes[at...].starts(with: word.utf8) else { throw invalid("Unexpected token") }
        at += word.utf8.count
    }
    private mutating func digits() throws {
        guard let first = next, isDigit(first) else { throw invalid("Expected a digit") }
        while let b = next, isDigit(b) { at += 1 }
    }
    private mutating func number() throws -> Double {
        let start = at
        _ = take("-")
        if !take("0") { try digits() }
        if take(".") { try digits() }
        if take("e") || take("E") {
            if !take("+") { _ = take("-") }
            try digits()
        }
        guard let value = Double(String(decoding: bytes[start..<at], as: UTF8.self)) else { throw invalid("Bad number") }
        return value
    }

    private mutating func string() throws -> String {
        at += 1   // the opening quote
        let start = at
        var escaped: [UInt8]?   // from the first escape on, what has been read
        while let byte = next {
            switch byte {
            case UInt8(ascii: "\""):
                let text = escaped.map { validText($0) } ?? validText(bytes[start..<at])
                guard let text else { throw invalid("A text is not UTF-8") }
                at += 1
                return text
            case UInt8(ascii: "\\"):
                if escaped == nil { escaped = Array(bytes[start..<at]) }
                at += 1
                escaped?.append(contentsOf: try escape())
            case 0..<0x20: throw invalid("Bad control character in a text")
            default:
                escaped?.append(byte)
                at += 1
            }
        }
        throw invalid("Unterminated text")
    }
    private mutating func escape() throws -> [UInt8] {
        guard let letter = next else { throw invalid("Unterminated text") }
        at += 1
        switch letter {
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return [letter]
        case UInt8(ascii: "b"): return [0x08]
        case UInt8(ascii: "f"): return [0x0C]
        case UInt8(ascii: "n"): return [0x0A]
        case UInt8(ascii: "r"): return [0x0D]
        case UInt8(ascii: "t"): return [0x09]
        case UInt8(ascii: "u"):
            var code = try hexUnit()
            let end = at
            if (0xD800...0xDBFF).contains(code), take("\\"), take("u") {
                let low = try hexUnit()
                if (0xDC00...0xDFFF).contains(low) { code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00) }
            }
            guard let scalar = Unicode.Scalar(code) else {
                // What follows the half is read on its own.
                if replacesHalfCharacters { at = end; return Array("\u{FFFD}".utf8) }
                throw JSONError(reason: .halfCharacter, position: at)
            }
            return Array(String(scalar).utf8)
        default: throw invalid("Bad escaped character")
        }
    }
    private mutating func hexUnit() throws -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let byte = next, let digit = hexDigit(byte) else { throw invalid("Bad Unicode escape") }
            value = value * 16 + digit
            at += 1
        }
        return value
    }
}

func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
func isLetterOrDigit(_ byte: UInt8) -> Bool { isDigit(byte) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) }
func hexDigit(_ byte: UInt8) -> UInt32? {
    switch byte {
    case 0x30...0x39: return UInt32(byte - 0x30)
    case 0x41...0x46: return UInt32(byte - 0x41 + 10)
    case 0x61...0x66: return UInt32(byte - 0x61 + 10)
    default: return nil
    }
}
