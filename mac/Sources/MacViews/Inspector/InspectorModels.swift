import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel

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
