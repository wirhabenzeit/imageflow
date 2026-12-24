/// A dictionary with the order in which its keys were added, compared by bytes: a template's layouts, boxes, parameters.
public struct OrderedMap<Value> {
    public private(set) var keys: [String] = []
    private var values: [ExactString: Value] = [:]
    public init() {}

    public var isEmpty: Bool { keys.isEmpty }
    public func has(_ key: String) -> Bool { values[ExactString(key)] != nil }
    public var entries: [(key: String, value: Value)] { keys.compactMap { key in values[ExactString(key)].map { (key, $0) } } }
    public subscript(key: String) -> Value? {
        get { values[ExactString(key)] }
        set {
            if let newValue { if values.updateValue(newValue, forKey: ExactString(key)) == nil { keys.append(key) } }
            else if values.removeValue(forKey: ExactString(key)) != nil { keys.removeAll { sameBytes($0, key) } }
        }
    }
    func filter(_ isIncluded: (Value) -> Bool) -> OrderedMap {
        var kept = OrderedMap()
        for (key, value) in entries where isIncluded(value) { kept[key] = value }
        return kept
    }
}
extension OrderedMap: Sendable where Value: Sendable {}
/// Equal with the same keys in the same order.
extension OrderedMap: Equatable where Value: Equatable {}
