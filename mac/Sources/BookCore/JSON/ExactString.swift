import Foundation

/// A string that is equal to another when their bytes are, as with JavaScript's `===`. Swift's `String ==` takes "é" and
/// "e\u{301}" for equal, which would let one of two IDs of a book stand for the other.
///
/// Everything read from a book is compared as this type. It has no `==` with `String`, so that a comparison by canonical
/// equivalence cannot be written by accident; a literal is an `ExactString` already.
public struct ExactString: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let text: String
    public init(_ text: String) { self.text = text }
    public init(stringLiteral value: StaticString) { text = value.description }
    public var description: String { text }
    public static func == (a: ExactString, b: ExactString) -> Bool { sameBytes(a.text, b.text) }
    public func hash(into hasher: inout Hasher) {
        var text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}

func sameBytes(_ a: String, _ b: String) -> Bool {
    var a = a, b = b
    return a.withUTF8 { x in b.withUTF8 { y in x.elementsEqual(y) } }
}
/// JavaScript's `a < b` on strings: by UTF-16 code units.
func precedes(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }

extension String {
    /// `startsWith`, by bytes.
    func begins(with prefix: String) -> Bool { utf8.starts(with: prefix.utf8) }
    /// `endsWith`, by bytes.
    func ends(with suffix: String) -> Bool { utf8.reversed().starts(with: suffix.utf8.reversed()) }
    /// `slice(1)` of a text that begins with an ASCII character.
    var withoutFirstByte: String { String(Substring(utf8.dropFirst())) }
}

/// What `String.prototype.trim` and `\s` take for white space: spaces and line ends.
let jsSpaces: Set<UInt32> = Set([0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF] + Array(0x2000...0x200A))
/// `String.prototype.trim`.
func trimmed(_ s: String) -> String {
    var scalars = Substring(s).unicodeScalars[...]
    while let first = scalars.first, jsSpaces.contains(first.value) { scalars.removeFirst() }
    while let last = scalars.last, jsSpaces.contains(last.value) { scalars.removeLast() }
    return String(scalars)
}

/// The text, or nil if the bytes are not UTF-8.
func validText(_ bytes: some Collection<UInt8>) -> String? {
    // `String(validating:as:)` needs macOS 15 and the app runs on 13. Decoding repairs what is wrong, so it changes the bytes.
    let text = String(decoding: bytes, as: UTF8.self)
    return text.utf8.elementsEqual(bytes) ? text : nil
}
