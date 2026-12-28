import Foundation
import ImageFlowBookCore

/// One JSON value of a template parameter (#536): what a field shows, what `when` clauses compare
/// against, and what a committed change reports back. The page speaks JSON, so the value decodes
/// straight out of a message.
enum ParameterValue: Codable, Equatable, Hashable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // Null before anything else: only `decodeNil` tells JSON null apart from a value that happens
        // to be a false or a zero.
        if container.decodeNil() {
            self = .null
            return
        }
        // Booleans before numbers: a decoder that tried the numeric path first would let JSON's true
        // decode as 1; testing Bool first keeps true a Bool and leaves 1 a Double.
        if let boolean = try? container.decode(Bool.self) {
            self = .bool(boolean)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    /// The value a parsed JSON scalar names, for a command that arrives as a dictionary (the test control):
    /// `JSONSerialization` hands booleans and numbers back as `NSNumber`, which only the Core Foundation
    /// type tells apart. Anything that is not a scalar has no parameter value.
    init?(jsonObject: Any) {
        switch jsonObject {
        case is NSNull: self = .null
        case let string as String: self = .string(string)
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        default: return nil
        }
    }

    /// The value as `JSONSerialization` wants it — a `Bool`, `Double`, `String`, or `NSNull` — for
    /// building a DocumentService command dictionary out of a committed change.
    var jsonObject: Any {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value
        case .string(let value): return value
        case .null: return NSNull()
        }
    }
}

extension ParameterValue {
    var value: Value {
        switch self {
        case .bool(let value): return .bool(value)
        case .number(let value): return .number(value)
        case .string(let value): return .text(ExactString(value))
        case .null: return .null
        }
    }
    /// nil for a list, which no control of this app gives.
    init?(_ value: Value) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .number(let value): self = .number(value)
        case .text(let value): self = .string(value.text)
        case .list, .record: return nil
        }
    }
}
