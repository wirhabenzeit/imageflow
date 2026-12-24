/// The immutable form of a JSON value, which an open book consists of. Copying a `Record` copies one pointer, and changing
/// a copy duplicates only the arrays on the path to the change.
public enum Value: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case text(ExactString)
    case list([Value])
    case record(Record)

    public init(_ json: JSON) {
        switch json {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .number(let n): self = .number(n == 0 ? 0 : n)   // -0 is written as 0
        case .string(let s): self = .text(ExactString(s))
        case .array(let a): self = .list(a.items.map(Value.init))
        case .object(let o): self = .record(Record(o))
        }
    }
    /// A new tree that can be changed in place.
    public var json: JSON {
        switch self {
        case .null: return .null
        case .bool(let b): return .bool(b)
        case .number(let n): return .number(n)
        case .text(let s): return .string(s.text)
        case .list(let items): return .list(items.map(\.json))
        case .record(let r): return .object(r.object)
        }
    }
    public var record: Record? { if case .record(let r) = self { return r }; return nil }
    public var text: ExactString? { if case .text(let s) = self { return s }; return nil }
    public var list: [Value]? { if case .list(let l) = self { return l }; return nil }
    public var isTrue: Bool { if case .bool(true) = self { return true }; return false }
}

/// An ordered record in one flat array, with the key order of a JavaScript object. Two records are equal when their keys
/// are in the same order too, so equal records are written as equal bytes.
///
/// Lookup is a scan: a box, a page or a parameter list has a handful of keys. The photo index has its own table.
public struct Record: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let key: ExactString
        public fileprivate(set) var value: Value
        func with(_ value: Value) -> Entry { Entry(key: key, value: value) }
    }
    public private(set) var entries: [Entry] = []

    public init() {}
    public init(_ object: JObject) { entries = object.entries.map { Entry(key: ExactString($0.key), value: Value($0.value)) } }
    /// Fields without a value are left out.
    public init(_ fields: KeyValuePairs<ExactString, Value?>) { for (key, value) in fields { if let value { set(key, value) } } }
    /// Of entries of other records. They have to be in the key order of a JavaScript object, and no key may come twice.
    init(ordered entries: [Entry]) { self.entries = entries }
    /// A new object that can be changed in place.
    public var object: JObject { JObject(entries.map { ($0.key.text, $0.value.json) }) }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public subscript(key: ExactString) -> Value? { entries.first { $0.key == key }?.value }

    public mutating func set(_ key: ExactString, _ value: Value) {
        if let at = entries.firstIndex(where: { $0.key == key }) { entries[at].value = value; return }
        let entry = Entry(key: key, value: value)
        guard let number = integerKey(key.text) else { entries.append(entry); return }
        entries.insert(entry, at: entries.firstIndex { integerKey($0.key.text).map { $0 > number } ?? true } ?? entries.count)
    }

    /// A copy with the value at `path` replaced; records missing on the way are created. Records off the path are shared.
    public func setting(_ path: some Collection<ExactString>, _ value: Value) -> Record {
        guard let key = path.first else { return self }
        let rest = path.dropFirst()
        var copy = self
        copy.set(key, rest.isEmpty ? value : .record((self[key]?.record ?? Record()).setting(Array(rest), value)))
        return copy
    }
    /// A copy without the value at `path`; the same if there is none.
    public func removing(_ path: some Collection<ExactString>) -> Record {
        guard let key = path.first, let value = self[key] else { return self }
        let rest = path.dropFirst()
        var copy = self
        if rest.isEmpty { copy.entries.removeAll { $0.key == key } } else if let inner = value.record { copy.set(key, .record(inner.removing(Array(rest)))) }
        return copy
    }
    public func value(at path: some Collection<ExactString>) -> Value? {
        guard let key = path.first, let value = self[key] else { return nil }
        let rest = path.dropFirst()
        return rest.isEmpty ? value : value.record?.value(at: Array(rest))
    }
}
