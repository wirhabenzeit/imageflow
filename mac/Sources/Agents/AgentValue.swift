import ImageFlowBookCore

/// A JSON value inside an argument or a result whose content the contract leaves open. Records keep the order of their keys.
public struct AgentValue: Codable, Equatable, Sendable {
    public var value: Value
    public init(_ value: Value) { self.value = value }

    public init(from decoder: Decoder) throws {
        if let own = decoder as? ValueDecoder { value = own.value; return }
        // Another decoder, such as Foundation's, says only by trying what it holds, and does not keep the order of keys.
        if let map = try? AgentMap<AgentValue>(from: decoder) { value = .record(map.record); return }
        if let list = try? [AgentValue](from: decoder) { value = .list(list.map(\.value)); return }
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { value = .null }
        else if let flag = try? single.decode(Bool.self) { value = .bool(flag) }
        else if let number = try? single.decode(Double.self) { value = .number(number) }
        else { value = .text(ExactString(try single.decode(String.self))) }
    }
    public func encode(to encoder: Encoder) throws {
        if let own = encoder as? ValueEncoder { own.box.value = value; return }
        switch value {
        case .null: var single = encoder.singleValueContainer(); try single.encodeNil()
        case .bool(let flag): try flag.encode(to: encoder)
        case .number(let number): try number.encode(to: encoder)
        case .text(let text): try text.text.encode(to: encoder)
        case .list(let items): try items.map(AgentValue.init).encode(to: encoder)
        case .record(let record): try AgentMap(record.entries.map { ($0.key.text, AgentValue($0.value)) }).encode(to: encoder)
        }
    }

    /// The value as one of the contract's types.
    public func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T { try ValueDecoder.read(type, value, at: []) }
    /// A value of one of the contract's types as JSON, its fields in the order of the schema.
    public init(encoding value: some Encodable) throws { self.value = try ValueEncoder.write(value, at: []).resolved }

    /// `JSON.stringify`.
    public var text: String { String(decoding: JSONText.compact(value), as: UTF8.self) }
}

/// Values by name, in the order they were added, as in a JavaScript object.
public struct AgentMap<Element: Codable & Equatable & Sendable>: Codable, Equatable, Sendable, ExpressibleByDictionaryLiteral {
    public struct Entry: Equatable, Sendable { public let key: ExactString; public var value: Element }
    public private(set) var entries: [Entry] = []

    /// Of keys that differ.
    public init(_ entries: [(String, Element)] = []) { self.entries = entries.map { Entry(key: ExactString($0.0), value: $0.1) } }
    public init(dictionaryLiteral elements: (String, Element)...) { self.init(elements) }
    public var isEmpty: Bool { entries.isEmpty }
    public subscript(key: String) -> Element? { entries.first { $0.key == ExactString(key) }?.value }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AgentKey.self)
        self.init(try container.allKeys.map { ($0.stringValue, try container.decode(Element.self, forKey: $0)) })
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AgentKey.self)
        for entry in entries { try container.encode(entry.value, forKey: AgentKey(entry.key.text)) }
    }
}
extension AgentMap where Element == AgentValue {
    var record: Record { Record(entries.map { ($0.key.text, $0.value.value) }) }
}

/// An optional field that may also be null, and means something else then: `after` left out appends, and null is the start.
public enum AgentNullable<Wrapped: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    case null
    case value(Wrapped)
    public init(from decoder: Decoder) throws {
        self = try decoder.singleValueContainer().decodeNil() ? .null : .value(try Wrapped(from: decoder))
    }
    public func encode(to encoder: Encoder) throws {
        switch self {
        case .null: var container = encoder.singleValueContainer(); try container.encodeNil()
        case .value(let value): try value.encode(to: encoder)
        }
    }
}
