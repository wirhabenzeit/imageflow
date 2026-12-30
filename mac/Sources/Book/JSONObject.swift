import Foundation

/// The members of a JSON object, found in its bytes without reading them as text.
///
/// The store keeps documents as bytes and needs little of what is in them. `JSONSerialization` would refuse files that
/// JavaScript reads and writes, such as one with half a surrogate pair (`"\ud83d"`) in a title, and writing its result
/// back would change the rest of the file. This accepts what `JSON.parse` accepts.
package struct JSONObject {
    struct Member {
        let key: String
        /// Where the key's quotation mark is, and the value, in `bytes`.
        let start: Int
        let value: Range<Int>
    }
    private let bytes: [UInt8]
    /// Of the object itself, not of those inside it.
    let members: [Member]

    /// nil when it is not JSON, or not an object.
    package init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard let members = Self.scan(bytes) else { return nil }
        (self.bytes, self.members) = (bytes, members)
    }

    /// Of members with the same name the last counts, as in JavaScript.
    private func value(_ key: String) -> Range<Int>? { members.last { $0.key == key }?.value }

    package func has(_ key: String) -> Bool { value(key) != nil }
    func isArray(_ key: String) -> Bool { value(key).map { bytes[$0.lowerBound] == UInt8(ascii: "[") } ?? false }
    func isFalse(_ key: String) -> Bool { value(key).map { bytes[$0].elementsEqual("false".utf8) } ?? false }
    func isTrue(_ key: String) -> Bool { value(key).map { bytes[$0].elementsEqual("true".utf8) } ?? false }
    package func string(_ key: String) -> String? {
        value(key).flatMap { bytes[$0.lowerBound] == UInt8(ascii: "\"") ? Self.text(bytes[$0]) : nil }
    }
    package func integer(_ key: String) -> Int? {
        value(key).flatMap { Double(String(decoding: bytes[$0], as: UTF8.self)) }.flatMap { Int(exactly: $0) }
    }
    package func number(_ key: String) -> Double? { value(key).flatMap { Double(String(decoding: bytes[$0], as: UTF8.self)) } }
    package func object(_ key: String) -> JSONObject? { value(key).flatMap { JSONObject(Data(bytes[$0])) } }

    /// Every member, as its bytes are.
    package var values: [String: Data] { Dictionary(members.map { ($0.key, Data(bytes[$0.value])) }) { $1 } }

    /// The same in the order of the file, each name once.
    var ordered: [(key: String, value: Data)] {
        let values = values
        var seen: Set<String> = []
        return members.compactMap { seen.insert($0.key).inserted ? ($0.key, values[$0.key]!) : nil }
    }

    /// The file without these members, every other one as its bytes are.
    func without(_ keys: [String]) -> Data {
        Data("{".utf8) + Data(ordered.filter { !keys.contains($0.key) }.map { Self.quoted($0.key) + Data(":".utf8) + $0.value }.joined(separator: Data(",".utf8))) + Data("}".utf8)
    }

    /// A string as JSON.
    static func quoted(_ text: String) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return try! encoder.encode(text)
    }

    /// JSON spaced as `JSON.stringify(value, null, 2)` spaces it. Nothing else in it changes, not even how a number is written.
    static func indented(_ json: Data) -> Data {
        let bytes = [UInt8](json)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count * 3 / 2)
        var depth = 0, at = 0
        func breakLine() { out.append(0x0a); out += repeatElement(0x20, count: depth * 2) }
        while at < bytes.count {
            let byte = bytes[at]
            at += 1
            switch byte {
            case _ where isSpace(byte): break
            case UInt8(ascii: "\""):
                let start = at - 1
                while at < bytes.count, bytes[at] != UInt8(ascii: "\"") { at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1 }
                at = min(at + 1, bytes.count)
                out += bytes[start..<at]
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                out.append(byte)
                while at < bytes.count, isSpace(bytes[at]) { at += 1 }
                if at < bytes.count, bytes[at] == byte + 2 { out.append(bytes[at]); at += 1 } else { depth += 1; breakLine() }
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1; breakLine(); out.append(byte)
            case UInt8(ascii: ","): out.append(byte); breakLine()
            case UInt8(ascii: ":"): out += [byte, 0x20]
            default: out.append(byte)
            }
        }
        return Data(out)
    }

    /// The file with the string member `key` set. A new one goes after `after`, spaced as that member is.
    func setting(_ key: String, to text: String, after: String) -> Data {
        let quoted = Array("\"\(text)\"".utf8)
        if let value = value(key) { return Data(bytes[..<value.lowerBound] + quoted + bytes[value.upperBound...]) }
        guard let index = members.lastIndex(where: { $0.key == after }) ?? members.indices.first else {
            let open = bytes.firstIndex(of: UInt8(ascii: "{"))! + 1
            var out = [UInt8](bytes[..<open])
            out += Array("\"\(key)\":".utf8)
            out += quoted
            out += bytes[open...]
            return Data(out)
        }
        let member = members[index]
        var gap = member.start
        while gap > 0, Self.isSpace(bytes[gap - 1]) { gap -= 1 }
        var colon = member.value.lowerBound
        while Self.isSpace(bytes[colon - 1]) { colon -= 1 }
        // Built in steps: one long sum of slices and arrays is more than the type checker of the Swift on the hosted Macs gets through.
        var out = [UInt8](bytes[..<member.value.upperBound])
        out.append(UInt8(ascii: ","))
        out += bytes[gap..<member.start]
        out += Array("\"\(key)\":".utf8)
        out += bytes[colon..<member.value.lowerBound]
        out += quoted
        out += bytes[member.value.upperBound...]
        return Data(out)
    }

    // MARK: - Scanning

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0a || byte == 0x0d || byte == 0x09 }

    /// Without recursion: a file of nothing but brackets must not end the app.
    private static func scan(_ all: [UInt8]) -> [Member]? {
        all.withUnsafeBufferPointer { bytes -> [Member]? in
            var at = 0
            var members: [Member] = []
            /// The brackets that are open, true for `{`.
            var open: [Bool] = []
            var key: (text: String, start: Int) = ("", 0)
            var valueStart = 0

            func skipSpace() { while at < bytes.count, isSpace(bytes[at]) { at += 1 } }
            func take(_ byte: Unicode.Scalar) -> Bool {
                guard at < bytes.count, bytes[at] == UInt8(ascii: byte) else { return false }
                at += 1
                return true
            }
            func string() -> Bool {
                guard take("\"") else { return false }
                while at < bytes.count {
                    let byte = bytes[at]
                    at += 1
                    if byte == UInt8(ascii: "\"") { return true }
                    if byte < 0x20 { return false }
                    guard byte == UInt8(ascii: "\\") else { continue }
                    guard at < bytes.count else { return false }
                    let escaped = bytes[at]
                    at += 1
                    if escaped == UInt8(ascii: "u") {
                        guard at + 4 <= bytes.count, (at..<at + 4).allSatisfy({ isxdigit(Int32(bytes[$0])) != 0 }) else { return false }
                        at += 4
                    } else if !"\"\\/bfnrt".utf8.contains(escaped) { return false }
                }
                return false
            }
            func digits() -> Bool {
                let start = at
                while at < bytes.count, bytes[at] >= 0x30, bytes[at] <= 0x39 { at += 1 }
                return at > start
            }
            func number() -> Bool {
                _ = take("-")
                if !take("0") { guard digits() else { return false } }
                if take(".") { guard digits() else { return false } }
                if take("e") || take("E") {
                    if !take("+") { _ = take("-") }
                    guard digits() else { return false }
                }
                return true
            }
            func name() -> Bool {
                skipSpace()
                let start = at
                guard string() else { return false }
                if open.count == 1 { key = (text(bytes[start..<at]), start) }
                skipSpace()
                return take(":")
            }

            skipSpace()
            guard at < bytes.count, bytes[at] == UInt8(ascii: "{") else { return nil }
            while true {
                skipSpace()
                guard at < bytes.count else { return nil }
                if open.count == 1 { valueStart = at }
                var ended = true
                switch bytes[at] {
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    let object = bytes[at] == UInt8(ascii: "{")
                    at += 1
                    open.append(object)
                    skipSpace()
                    if take(object ? "}" : "]") { open.removeLast() } else {
                        if object { guard name() else { return nil } }
                        ended = false
                    }
                case UInt8(ascii: "\""): guard string() else { return nil }
                case UInt8(ascii: "t"), UInt8(ascii: "f"), UInt8(ascii: "n"):
                    guard let word = ["true", "false", "null"].first(where: { bytes[at...].starts(with: $0.utf8) }) else { return nil }
                    at += word.utf8.count
                default: guard number() else { return nil }
                }
                // After a value: the end of what it is in, as often as that ends too, or the next one.
                while ended {
                    if open.isEmpty {
                        skipSpace()
                        return at == bytes.count ? members : nil
                    }
                    if open.count == 1 { members.append(Member(key: key.text, start: key.start, value: valueStart..<at)) }
                    skipSpace()
                    if take(",") {
                        if open.last! { guard name() else { return nil } }
                        ended = false
                    } else {
                        guard take(open.last! ? "}" : "]") else { return nil }
                        open.removeLast()
                    }
                }
            }
        }
    }

    /// The text of a JSON string, quotation marks included. Half a surrogate pair becomes U+FFFD.
    private static func text<Bytes: Collection>(_ quoted: Bytes) -> String where Bytes.Element == UInt8 {
        let bytes = Array(quoted.dropFirst().dropLast())
        guard bytes.contains(UInt8(ascii: "\\")) else { return String(decoding: bytes, as: UTF8.self) }
        var units: [UInt16] = []
        var plain: [UInt8] = []
        var at = 0
        func flush() { units += Array(String(decoding: plain, as: UTF8.self).utf16); plain = [] }
        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "\\") else { plain.append(bytes[at]); at += 1; continue }
            flush()
            switch bytes[at + 1] {
            case UInt8(ascii: "u"):
                units.append(UInt16(String(decoding: bytes[(at + 2)..<(at + 6)], as: UTF8.self), radix: 16)!)
                at += 4
            case UInt8(ascii: "b"): units.append(8)
            case UInt8(ascii: "f"): units.append(12)
            case UInt8(ascii: "n"): units.append(10)
            case UInt8(ascii: "r"): units.append(13)
            case UInt8(ascii: "t"): units.append(9)
            case let other: units.append(UInt16(other))
            }
            at += 2
        }
        flush()
        return String(decoding: units, as: UTF16.self)
    }
}
