/// A JSON value that can be changed in place, with what JavaScript does where it shows in a file or a result:
/// - objects and arrays are references, because the rules tell boxes apart by identity (a box that moves between two
///   states of a spread is the same object, `LayoutPlan`), and the merge shares unchanged records with its input;
/// - an object lists integer-like keys ("0", "7", "2024") first, ascending, then the others as they were added;
/// - keys and strings compare by their bytes.
///
/// It is the working form of a parse, a layout switch and a merge, and never leaves the function that made it. What an
/// open book holds is `Value`, which cannot change.
public enum JSON {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array(JArray)
    case object(JObject)

    public static func record(_ pairs: [(String, JSON)] = []) -> JSON { .object(JObject(pairs)) }
    public static func list(_ items: [JSON] = []) -> JSON { .array(JArray(items)) }

    public var object: JObject? { if case .object(let o) = self { return o }; return nil }
    public var array: JArray? { if case .array(let a) = self { return a }; return nil }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }

    /// `structuredClone`.
    public func clone() -> JSON {
        switch self {
        case .object(let o): return .object(o.clone())
        case .array(let a): return .array(JArray(a.items.map { $0.clone() }))
        default: return self
        }
    }

    /// Equal content, whatever the order of the keys: what comparing canonical JSON (src/canonical-json.ts) comes to.
    /// `nil` stands for `undefined`.
    static func equal(_ a: JSON?, _ b: JSON?) -> Bool {
        switch (a, b) {
        case (nil, nil), (.null?, .null?): return true
        case (.bool(let x)?, .bool(let y)?): return x == y
        case (.number(let x)?, .number(let y)?): return x == y || (x.isNaN && y.isNaN)
        case (.string(let x)?, .string(let y)?): return sameBytes(x, y)
        case (.array(let x)?, .array(let y)?):
            return x === y || (x.items.count == y.items.count && zip(x.items, y.items).allSatisfy { equal($0, $1) })
        case (.object(let x)?, .object(let y)?):
            return x === y || (x.count == y.count && x.entries.allSatisfy { key, value in y.has(key) && equal(value, y[key]) })
        default: return false
        }
    }
}

public final class JArray {
    public var items: [JSON]
    public init(_ items: [JSON] = []) { self.items = items }
    public var strings: [String] { items.compactMap(\.string) }
}

public final class JObject {
    /// In JavaScript's order; the first `integerKeys` of them are integer-like.
    public private(set) var keys: [String] = []
    private var values: [ExactString: JSON] = [:]
    private var integerKeys = 0

    public init(_ pairs: [(String, JSON)] = []) { for (key, value) in pairs { self[key] = value } }

    public var count: Int { keys.count }
    public var isEmpty: Bool { keys.isEmpty }
    public func has(_ key: String) -> Bool { values[ExactString(key)] != nil }
    public var entries: [(key: String, value: JSON)] { keys.compactMap { key in values[ExactString(key)].map { (key, $0) } } }
    public var allValues: [JSON] { keys.compactMap { values[ExactString($0)] } }

    /// Setting nil removes the key, like `delete`.
    public subscript(key: String) -> JSON? {
        get { values[ExactString(key)] }
        set {
            guard let newValue else { remove(key); return }
            if values.updateValue(newValue, forKey: ExactString(key)) != nil { return }
            guard let number = integerKey(key) else { keys.append(key); return }
            keys.insert(key, at: place(of: number))
            integerKeys += 1
        }
    }
    /// Where an integer-like key belongs among the others. Records are mostly built in order, so the end is tried first.
    private func place(of number: UInt32) -> Int {
        func isBefore(_ at: Int) -> Bool { integerKey(keys[at]).map { $0 < number } ?? false }
        if integerKeys == 0 || isBefore(integerKeys - 1) { return integerKeys }
        var low = 0, high = integerKeys - 1
        while low < high {
            let middle = (low + high) / 2
            if isBefore(middle) { low = middle + 1 } else { high = middle }
        }
        return low
    }
    private func remove(_ key: String) {
        guard values.removeValue(forKey: ExactString(key)) != nil, let at = keys.firstIndex(where: { sameBytes($0, key) }) else { return }
        if at < integerKeys { integerKeys -= 1 }
        keys.remove(at: at)
    }

    public func object(_ key: String) -> JObject? { self[key]?.object }
    public func array(_ key: String) -> JArray? { self[key]?.array }
    public func string(_ key: String) -> String? { self[key]?.string }
    public func number(_ key: String) -> Double? { self[key]?.number }
    /// The record under `key`, made if there is none. The schema gives every state its `params`, `boxes` and `elements`.
    func child(_ key: String) -> JObject {
        if let found = object(key) { return found }
        let made = JObject()
        self[key] = .object(made)
        return made
    }

    public func clone() -> JObject {
        let copy = shallowCopy()
        copy.values = values.mapValues { $0.clone() }
        return copy
    }
    /// `{ ...object }`.
    func shallowCopy() -> JObject {
        let copy = JObject()
        copy.keys = keys; copy.values = values; copy.integerKeys = integerKeys
        return copy
    }
    /// `Object.assign(this, other)` of an emptied object.
    func replaceContents(with other: JObject) { keys = other.keys; values = other.values; integerKeys = other.integerKeys }

    /// For the parser, which knows all keys only at the end: a key that is repeated keeps its place and takes the last value.
    func append(_ key: String, _ value: JSON) { if values.updateValue(value, forKey: ExactString(key)) == nil { keys.append(key) } }
    func finishAppending() {
        let numbered = keys.compactMap { key in integerKey(key).map { (key, $0) } }.sorted { $0.1 < $1.1 }
        if numbered.isEmpty { return }
        keys = numbered.map(\.0) + keys.filter { integerKey($0) == nil }
        integerKeys = numbered.count
    }
}

/// The number of a key that JavaScript orders as an array index: "0", or digits without a leading zero, below 2^32 - 1.
func integerKey(_ key: String) -> UInt32? {
    var value: UInt64 = 0, digits = 0
    for byte in key.utf8 {
        guard byte >= 0x30 && byte <= 0x39, !(digits == 1 && value == 0) else { return nil }
        value = value * 10 + UInt64(byte - 0x30)
        digits += 1
        if value > 4_294_967_294 { return nil }
    }
    return digits == 0 ? nil : UInt32(value)
}
