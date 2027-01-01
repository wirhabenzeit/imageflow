import ImageFlowBookCore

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
        let container = try decoder.container(keyedBy: ValueKey.self)
        self.init(try container.allKeys.map { ($0.stringValue, try container.decode(Element.self, forKey: $0)) })
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: ValueKey.self)
        for entry in entries { try container.encode(entry.value, forKey: ValueKey(entry.key.text)) }
    }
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
