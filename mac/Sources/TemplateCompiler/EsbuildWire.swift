import Foundation
import ImageFlowTemplateBundles

/// A value as esbuild's service and its host exchange them. The format is esbuild's own (`encodePacket` and `decodePacket`
/// in its lib/main.js) and belongs to one version of it.
indirect enum EsbuildValue: Equatable {
    case null, bool(Bool), int(Int), string(String), bytes(Data), array([EsbuildValue]), object([String: EsbuildValue])

    subscript(key: String) -> EsbuildValue { if case .object(let fields) = self { return fields[key] ?? .null }; return .null }
    var string: String { if case .string(let value) = self { return value }; return "" }
    var int: Int { if case .int(let value) = self { return value }; return 0 }
    var bytes: Data { if case .bytes(let value) = self { return value }; return Data() }
    var array: [EsbuildValue] { if case .array(let value) = self { return value }; return [] }
    var object: [String: EsbuildValue] { if case .object(let value) = self { return value }; return [:] }
}

struct EsbuildPacket: Equatable {
    var id: Int
    var isRequest: Bool
    var value: EsbuildValue

    /// With its length in front.
    var encoded: Data {
        var body = Data()
        Self.append(id << 1 | (isRequest ? 0 : 1), to: &body)
        Self.append(value, to: &body)
        var packet = Data(capacity: body.count + 4)
        Self.append(body.count, to: &packet)
        packet.append(body)
        return packet
    }

    private static func append(_ number: Int, to data: inout Data) {
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: number).littleEndian) { data.append(contentsOf: $0) }
    }
    private static func append(counted bytes: some Collection<UInt8>, to data: inout Data) { append(bytes.count, to: &data); data.append(contentsOf: bytes) }
    private static func append(_ value: EsbuildValue, to data: inout Data) {
        switch value {
        case .null: data.append(0)
        case .bool(let value): data.append(1); data.append(value ? 1 : 0)
        case .int(let value): data.append(2); append(value, to: &data)
        case .string(let value): data.append(3); append(counted: value.utf8, to: &data)
        case .bytes(let value): data.append(4); append(counted: value, to: &data)
        case .array(let values): data.append(5); append(values.count, to: &data); for value in values { append(value, to: &data) }
        case .object(let fields):
            data.append(6)
            append(fields.count, to: &data)
            for (key, value) in fields { append(counted: key.utf8, to: &data); append(value, to: &data) }
        }
    }

    /// Without its length. Nil when it is not such a packet.
    init?(_ body: [UInt8]) {
        var reader = Reader(bytes: body)
        guard let header = reader.number(), let value = reader.value(depth: 0), reader.at == body.count else { return nil }
        self.init(id: header >> 1, isRequest: header & 1 == 0, value: value)
    }
    init(id: Int, isRequest: Bool, value: EsbuildValue) { self.id = id; self.isRequest = isRequest; self.value = value }

    private struct Reader {
        let bytes: [UInt8]
        var at = 0
        mutating func byte() -> UInt8? { guard at < bytes.count else { return nil }; defer { at += 1 }; return bytes[at] }
        mutating func number() -> Int? {
            guard bytes.count - at >= 4 else { return nil }
            defer { at += 4 }
            return (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) }
        }
        mutating func counted() -> ArraySlice<UInt8>? {
            guard let count = number(), count <= bytes.count - at else { return nil }
            defer { at += count }
            return bytes[at..<at + count]
        }
        mutating func value(depth: Int) -> EsbuildValue? {
            guard depth < 64, let kind = byte() else { return nil }
            switch kind {
            case 0: return .null
            case 1: return byte().map { .bool($0 != 0) }
            case 2: return number().map { .int($0) }
            case 3: return counted().map { .string(String(decoding: $0, as: UTF8.self)) }
            case 4: return counted().map { .bytes(Data($0)) }
            case 5:
                guard let count = number() else { return nil }
                var values: [EsbuildValue] = []
                for _ in 0..<count { guard let value = value(depth: depth + 1) else { return nil }; values.append(value) }
                return .array(values)
            case 6:
                guard let count = number() else { return nil }
                var fields: [String: EsbuildValue] = [:]
                for _ in 0..<count { guard let key = counted(), let value = value(depth: depth + 1) else { return nil }; fields[String(decoding: key, as: UTF8.self)] = value }
                return .object(fields)
            default: return nil
            }
        }
    }
}
