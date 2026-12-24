import ImageFlowBookCore

/// What a tool answers. `more` has the fields the schema does not name.
public protocol AgentResult: Codable, Equatable, Sendable {
    var more: AgentMap<AgentValue> { get set }
}

/// A value that has none of the shapes a type of the contract stands for. Arguments that were checked never do.
public struct AgentShapeError: Error, Equatable { let type: String; init(_ type: String) { self.type = type } }

struct AgentKey: CodingKey {
    let stringValue: String, intValue: Int?
    init(_ name: String) { stringValue = name; intValue = nil }
    init(at index: Int) { stringValue = String(index); intValue = index }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { self.init(at: intValue) }
}

/// Which fields a type has, which is also how the shapes of a union are told apart.
struct AgentForm: Sendable {
    let required: [ExactString], known: [ExactString], isOpen: Bool, constants: [(key: ExactString, value: Value)]
    /// `isOpen`: whether other fields are allowed.
    init(required: [String], known: [String], isOpen: Bool, constants: KeyValuePairs<String, Value> = [:]) {
        self.required = required.map(ExactString.init); self.known = known.map(ExactString.init); self.isOpen = isOpen
        self.constants = constants.map { (ExactString($0.key), $0.value) }
    }
    func fits(_ value: Value) -> Bool {
        guard let record = value.record else { return false }
        return required.allSatisfy { record[$0] != nil } && constants.allSatisfy { record[$0.key] == $0.value }
            && (isOpen || record.entries.allSatisfy { known.contains($0.key) })
    }
}

/// Reads the fields of a generated type.
struct AgentReader {
    private let container: KeyedDecodingContainer<AgentKey>, form: AgentForm
    init(_ decoder: Decoder, _ form: AgentForm) throws {
        container = try decoder.container(keyedBy: AgentKey.self)
        self.form = form
        for (key, value) in form.constants where try container.decode(AgentValue.self, forKey: AgentKey(key.text)).value != value { throw AgentShapeError(key.text) }
    }
    func required<T: Decodable>(_ name: String) throws -> T { try container.decode(T.self, forKey: AgentKey(name)) }
    /// A null is the field's own to read (`AgentNullable`): only an absent field is nil.
    func optional<T: Decodable>(_ name: String) throws -> T? { container.contains(AgentKey(name)) ? try container.decode(T.self, forKey: AgentKey(name)) : nil }
    /// A field that is true or absent.
    func flag(_ name: String) throws -> Bool { try optional(name) ?? false }
    func rest() throws -> AgentMap<AgentValue> {
        AgentMap(try container.allKeys.filter { !form.known.contains(ExactString($0.stringValue)) }.map { ($0.stringValue, try container.decode(AgentValue.self, forKey: $0)) })
    }
}

/// Writes them.
struct AgentWriter {
    private var container: KeyedEncodingContainer<AgentKey>
    init(_ encoder: Encoder) { container = encoder.container(keyedBy: AgentKey.self) }
    mutating func required(_ name: String, _ value: some Encodable) throws { try container.encode(value, forKey: AgentKey(name)) }
    mutating func optional(_ name: String, _ value: (some Encodable)?) throws { if let value { try required(name, value) } }
    mutating func flag(_ name: String, _ value: Bool) throws { if value { try required(name, true) } }
    mutating func rest(_ more: AgentMap<AgentValue>) throws { for entry in more.entries { try required(entry.key.text, entry.value) } }
}
