import Foundation

// Reading JSON, and finding one's way in it, without `JSON`, which is the working form of this module alone.

extension Value {
    /// `JSON.parse`. `replacingHalfCharacters`: for a text that is shown and never written again, with U+FFFD for what a string cannot hold. Throws a `JSONError`.
    public init(parsing bytes: [UInt8], replacingHalfCharacters: Bool = false) throws { self.init(try JSONParser.parse(bytes, replacingHalfCharacters: replacingHalfCharacters)) }
    public init(parsing data: Data) throws { try self.init(parsing: [UInt8](data)) }
    public init(parsing text: String) throws { try self.init(parsing: Array(text.utf8)) }

    public static func string(_ text: String) -> Value { .text(ExactString(text)) }
    public static func record(_ fields: [(String, Value)]) -> Value { .record(Record(fields)) }
    public static func strings(_ texts: some Sequence<String>) -> Value { .list(texts.map(string)) }

    public var string: String? { text?.text }
    /// The texts of a list; empty for anything else.
    public var strings: [String] { list?.compactMap(\.string) ?? [] }
    public var isNull: Bool { self == .null }
    public var number: Double? { if case .number(let number) = self { return number }; return nil }
    public var bool: Bool? { if case .bool(let flag) = self { return flag }; return nil }
}

extension Record {
    /// Of fields in this order; the last of a key wins.
    public init(_ fields: [(ExactString, Value)]) { self.init(); for (key, value) in fields { set(key, value) } }
    public init(_ fields: [(String, Value)]) { self.init(); for (key, value) in fields { set(ExactString(key), value) } }
    /// Of a file or a message that holds one; nil for anything else.
    public init?(parsing bytes: [UInt8]) { guard let record = try? Value(parsing: bytes).record else { return nil }; self = record }
    public init?(parsing data: Data) { self.init(parsing: [UInt8](data)) }
    public init?(parsing text: String) { self.init(parsing: Array(text.utf8)) }

    public var keys: [ExactString] { entries.map(\.key) }
    /// By the name of a folder, a package or a photo, which others keep as plain text.
    public subscript(key: String) -> Value? {
        get { self[ExactString(key)] }
        set { self[ExactString(key)] = newValue }
    }
    public func has(_ key: String) -> Bool { has(ExactString(key)) }
    /// The entries with their names as plain text.
    public var fields: [(key: String, value: Value)] { entries.map { ($0.key.text, $0.value) } }
    public var values: [Value] { entries.map(\.value) }
    public func filter(_ isKept: (ExactString, Value) -> Bool) -> Record { Record(ordered: entries.filter { isKept($0.key, $0.value) }) }

    public func has(_ key: ExactString) -> Bool { self[key] != nil }
    public func string(_ key: ExactString) -> String? { self[key]?.string }
    public func string(_ key: String) -> String? { self[key]?.string }
    public func number(_ key: ExactString) -> Double? { self[key]?.number }
    public func list(_ key: ExactString) -> [Value] { self[key]?.list ?? [] }
}
