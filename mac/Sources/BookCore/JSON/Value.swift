/// The immutable form of a JSON value, which an open book consists of. Copying a `Record` copies one pointer, and changing
/// a copy duplicates only the arrays on the path to the change.
public enum Value: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case text(ExactString)
    case list([Value])
    case record(Record)

    init(_ json: JSON) {
        switch json {
        case .null: self = .null
        case .bool(let b): self = .bool(b)
        case .number(let n): self = .number(n == 0 ? 0 : n)   // -0 is written as 0
        case .string(let s): self = .string(s)
        case .array(let a): self = .list(a.items.map(Value.init))
        case .object(let o): self = .record(Record(o))
        }
    }
    /// A new tree that can be changed in place.
    var json: JSON {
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
/// Lookup is a scan in a small one, as a box, a page or a parameter list is. One of many keys, such as the photo index, has a table of them.
public struct Record: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let key: ExactString
        public fileprivate(set) var value: Value
        func with(_ value: Value) -> Entry { Entry(key: key, value: value) }
    }
    public private(set) var entries: [Entry] = []
    /// Where each key is, once there are more than `scanned`.
    private var places: [ExactString: Int]?
    private static let scanned = 24

    public init() {}
    init(_ object: JObject) { self.init(ordered: object.entries.map { Entry(key: ExactString($0.key), value: Value($0.value)) }) }
    /// Fields without a value are left out.
    public init(_ fields: KeyValuePairs<ExactString, Value?>) { for (key, value) in fields { if let value { set(key, value) } } }
    /// Of entries of other records. They have to be in the key order of a JavaScript object, and no key may come twice.
    init(ordered entries: [Entry]) { self.entries = entries; findPlaces() }
    /// The same for entries whose keys are those of `other`, in its order.
    init(ordered entries: [Entry], placedAs other: Record) { (self.entries, places) = (entries, other.places) }
    public static func == (a: Record, b: Record) -> Bool { a.entries == b.entries }
    /// A new object that can be changed in place.
    var object: JObject { JObject(entries.map { ($0.key.text, $0.value.json) }) }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    /// Setting nil removes the key.
    public subscript(key: ExactString) -> Value? {
        get { place(of: key).map { entries[$0].value } }
        set { if let newValue { set(key, newValue) } else { remove(key) } }
    }
    func place(of key: ExactString) -> Int? { if let places { places[key] } else { entries.firstIndex { $0.key == key } } }
    private mutating func findPlaces() {
        places = entries.count > Self.scanned ? Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.key, $0) }) : nil
    }

    public mutating func set(_ key: ExactString, _ value: Value) {
        if let at = place(of: key) { entries[at].value = value; return }
        let entry = Entry(key: key, value: value)
        // The numbers are in front, in their order. Records are mostly built in order too, so the end is tried first.
        if let number = integerKey(key.text), let last = entries.last, integerKey(last.key.text).map({ $0 > number }) ?? true {
            entries.insert(entry, at: entries.firstIndex { integerKey($0.key.text).map { $0 > number } ?? true } ?? entries.count)
            return findPlaces()
        }
        entries.append(entry)
        if places == nil { findPlaces() } else { places?[key] = entries.count - 1 }
    }
    private mutating func remove(_ key: ExactString) {
        guard let at = place(of: key) else { return }
        entries.remove(at: at)
        findPlaces()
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
        if rest.isEmpty { copy.remove(key) } else if let inner = value.record { copy.set(key, .record(inner.removing(Array(rest)))) }
        return copy
    }
    public func value(at path: some Collection<ExactString>) -> Value? {
        guard let key = path.first, let value = self[key] else { return nil }
        let rest = path.dropFirst()
        return rest.isEmpty ? value : value.record?.value(at: Array(rest))
    }
}
