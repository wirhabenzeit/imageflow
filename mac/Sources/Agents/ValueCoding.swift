import ImageFlowBookCore

// Codable on JSON values. Foundation's coders read and write bytes and lose the order of keys, which agents see in a
// result and which a batch of commands gives a new spread's boxes.

struct ValueDecoder: Decoder {
    let value: Value, codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    static func read<T: Decodable>(_ type: T.Type, _ value: Value, at path: [CodingKey]) throws -> T {
        let read: Any?
        switch (type, value) {
        case (is Bool.Type, .bool(let flag)): read = flag
        case (is Double.Type, .number(let number)): read = number
        case (is Int.Type, .number(let number)): read = Int(exactly: number)
        case (is String.Type, .text(let text)): read = text.text
        case (is Bool.Type, _), (is Double.Type, _), (is Int.Type, _), (is String.Type, _): read = nil
        // The other numbers would ask for themselves again without end; the contract has none.
        case (is any FixedWidthInteger.Type, _), (is Float.Type, _): read = nil
        default: return try T(from: ValueDecoder(value: value, codingPath: path))
        }
        guard let read = read as? T else { throw DecodingError.typeMismatch(type, .init(codingPath: path, debugDescription: "Another type of value")) }
        return read
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        guard let record = value.record else { throw DecodingError.typeMismatch(Record.self, .init(codingPath: codingPath, debugDescription: "No record")) }
        return KeyedDecodingContainer(Fields<Key>(record: record, codingPath: codingPath))
    }
    func unkeyedContainer() throws -> UnkeyedDecodingContainer {
        guard let items = value.list else { throw DecodingError.typeMismatch([Value].self, .init(codingPath: codingPath, debugDescription: "No list")) }
        return Items(items: items, codingPath: codingPath)
    }
    func singleValueContainer() -> SingleValueDecodingContainer { Single(value: value, codingPath: codingPath) }

    private struct Fields<Key: CodingKey>: KeyedDecodingContainerProtocol {
        let record: Record, codingPath: [CodingKey]
        var allKeys: [Key] { record.entries.compactMap { Key(stringValue: $0.key.text) } }
        func contains(_ key: Key) -> Bool { record[ExactString(key.stringValue)] != nil }
        private func found(_ key: Key) throws -> Value {
            guard let value = record[ExactString(key.stringValue)] else { throw DecodingError.keyNotFound(key, .init(codingPath: codingPath, debugDescription: "No such field")) }
            return value
        }
        func decodeNil(forKey key: Key) throws -> Bool { try found(key) == .null }
        func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T { try ValueDecoder.read(type, found(key), at: codingPath + [key]) }
        private func inner(_ key: Key) throws -> ValueDecoder { ValueDecoder(value: try found(key), codingPath: codingPath + [key]) }
        func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type, forKey key: Key) throws -> KeyedDecodingContainer<Inner> { try inner(key).container(keyedBy: type) }
        func nestedUnkeyedContainer(forKey key: Key) throws -> UnkeyedDecodingContainer { try inner(key).unkeyedContainer() }
        func superDecoder() throws -> Decoder { ValueDecoder(value: .record(record), codingPath: codingPath) }
        func superDecoder(forKey key: Key) throws -> Decoder { try inner(key) }
    }
    private struct Items: UnkeyedDecodingContainer {
        let items: [Value], codingPath: [CodingKey]
        var currentIndex = 0
        var count: Int? { items.count }
        var isAtEnd: Bool { currentIndex >= items.count }
        private mutating func next() throws -> ValueDecoder {
            let path = codingPath + [AgentKey(at: currentIndex)]
            guard !isAtEnd else { throw DecodingError.valueNotFound(Value.self, .init(codingPath: path, debugDescription: "The list has ended")) }
            defer { currentIndex += 1 }
            return ValueDecoder(value: items[currentIndex], codingPath: path)
        }
        mutating func decodeNil() throws -> Bool {
            guard !isAtEnd, items[currentIndex] == .null else { return false }
            currentIndex += 1
            return true
        }
        mutating func decode<T: Decodable>(_ type: T.Type) throws -> T { let item = try next(); return try ValueDecoder.read(type, item.value, at: item.codingPath) }
        mutating func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type) throws -> KeyedDecodingContainer<Inner> { try next().container(keyedBy: type) }
        mutating func nestedUnkeyedContainer() throws -> UnkeyedDecodingContainer { try next().unkeyedContainer() }
        mutating func superDecoder() throws -> Decoder { try next() }
    }
    private struct Single: SingleValueDecodingContainer {
        let value: Value, codingPath: [CodingKey]
        func decodeNil() -> Bool { value == .null }
        func decode<T: Decodable>(_ type: T.Type) throws -> T { try ValueDecoder.read(type, value, at: codingPath) }
    }
}

struct ValueEncoder: Encoder {
    /// What an encoder was given so far.
    final class Box {
        var value: Value?, fields: [(String, Box)]?, items: [Box]?
        var resolved: Value {
            if let fields { return .record(Record(fields.map { ($0.0, $0.1.resolved) })) }
            return value ?? .list(items?.map(\.resolved) ?? [])
        }
        func add(_ key: String) -> Box { let box = Box(); fields?.append((key, box)); return box }
        func add() -> Box { let box = Box(); items?.append(box); return box }
    }
    let box: Box, codingPath: [CodingKey]
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    @discardableResult static func write(_ value: some Encodable, at path: [CodingKey], to box: Box = Box()) throws -> Box {
        switch value {
        case let flag as Bool: box.value = .bool(flag)
        case let number as Int: box.value = .number(Double(number))
        case let number as Double:
            guard number.isFinite else { throw EncodingError.invalidValue(number, .init(codingPath: path, debugDescription: "JSON has no such number")) }
            box.value = .number(number)
        case let text as String: box.value = .text(ExactString(text))
        case is any FixedWidthInteger, is Float: throw EncodingError.invalidValue(value, .init(codingPath: path, debugDescription: "The contract has no such number"))
        default: try value.encode(to: ValueEncoder(box: box, codingPath: path))
        }
        return box
    }

    func container<Key: CodingKey>(keyedBy type: Key.Type) -> KeyedEncodingContainer<Key> {
        box.fields = box.fields ?? []
        return KeyedEncodingContainer(Fields<Key>(box: box, codingPath: codingPath))
    }
    func unkeyedContainer() -> UnkeyedEncodingContainer {
        box.items = box.items ?? []
        return Items(box: box, codingPath: codingPath)
    }
    func singleValueContainer() -> SingleValueEncodingContainer { Single(box: box, codingPath: codingPath) }

    private struct Fields<Key: CodingKey>: KeyedEncodingContainerProtocol {
        let box: Box, codingPath: [CodingKey]
        private func inner(_ key: CodingKey) -> ValueEncoder { ValueEncoder(box: box.add(key.stringValue), codingPath: codingPath + [key]) }
        mutating func encodeNil(forKey key: Key) throws { box.add(key.stringValue).value = .null }
        mutating func encode<T: Encodable>(_ value: T, forKey key: Key) throws { try ValueEncoder.write(value, at: codingPath + [key], to: box.add(key.stringValue)) }
        mutating func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type, forKey key: Key) -> KeyedEncodingContainer<Inner> { inner(key).container(keyedBy: type) }
        mutating func nestedUnkeyedContainer(forKey key: Key) -> UnkeyedEncodingContainer { inner(key).unkeyedContainer() }
        mutating func superEncoder() -> Encoder { inner(AgentKey("super")) }
        mutating func superEncoder(forKey key: Key) -> Encoder { inner(key) }
    }
    private struct Items: UnkeyedEncodingContainer {
        let box: Box, codingPath: [CodingKey]
        var count: Int { box.items?.count ?? 0 }
        private func inner() -> ValueEncoder { ValueEncoder(box: box.add(), codingPath: codingPath + [AgentKey(at: count - 1)]) }
        mutating func encodeNil() throws { box.add().value = .null }
        mutating func encode<T: Encodable>(_ value: T) throws { let next = inner(); try ValueEncoder.write(value, at: next.codingPath, to: next.box) }
        mutating func nestedContainer<Inner: CodingKey>(keyedBy type: Inner.Type) -> KeyedEncodingContainer<Inner> { inner().container(keyedBy: type) }
        mutating func nestedUnkeyedContainer() -> UnkeyedEncodingContainer { inner().unkeyedContainer() }
        mutating func superEncoder() -> Encoder { inner() }
    }
    private struct Single: SingleValueEncodingContainer {
        let box: Box, codingPath: [CodingKey]
        mutating func encodeNil() throws { box.value = .null }
        mutating func encode<T: Encodable>(_ value: T) throws { try ValueEncoder.write(value, at: codingPath, to: box) }
    }
}

extension Record {
    /// Of a few fields: a key that comes twice takes the last value.
    init(_ fields: [(String, Value)]) { self.init(); for (key, value) in fields { set(ExactString(key), value) } }
}
