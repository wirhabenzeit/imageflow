import Foundation

/// One JSON value of a template parameter (#536): what a field shows, what `when` clauses compare
/// against, and what a committed change reports back. The service speaks JSON, so the value decodes
/// straight out of a state line and turns itself back into a command's dictionary value.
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

/// What a control was showing when the user began to change it: which book, and what its value belonged to there. The change is meant for that.
struct ControlBasis: Equatable {
    /// The app's own revision of the book; nil where the document service edits it.
    let revision: String?
    let spread: String
    let page: String?
    let layout: String?
    /// The photo box whose setting it is, and the photo in it.
    var box: String? = nil
    var photo: String? = nil
}

// The Inspector's state of a spread (#536) is the protocol's (Protocol/ServiceProtocol.generated.swift); these add
// what the controls ask of it.

extension ParameterField: Identifiable {
    /// A selected photo's box and attached fields carry their shared edit path; regular inspector fields name their
    /// scope and key instead.
    var id: String { path ?? "\(scope):\(key)" }
}

extension ParameterSection {
    /// The scope the section's `when` clause reads its keys from. The service groups fields by scope, so the
    /// first field names it.
    var scope: String { fields.first?.scope ?? "spread" }
}

extension InspectorState {
    static let empty = InspectorState(spreadId: "", page: nil, title: "", readOnly: false,
                                      familyChoices: [], sections: [], values: [:])

    /// What the controls of this state show, in the book with this revision.
    func basis(_ revision: String?) -> ControlBasis { ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout) }

    /// The values a `when` clause of the given scope evaluates against: a book setting's are kept apart, so a
    /// spread setting and a book setting with the same key never collide.
    func conditionValues(scope: String) -> [String: ParameterValue] {
        scope == "document" ? (documentValues ?? values) : values
    }
}

extension SelectedPhotoState {
    func basis(_ revision: String?) -> ControlBasis {
        ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout, box: box, photo: photo?.id)
    }
    /// As `InspectorState.conditionValues`, with the box's resolved parameters for the box's own fields.
    func conditionValues(scope: String) -> [String: ParameterValue] {
        scope == "document" ? (documentValues ?? values) : values
    }
}

/// Whether a `when` clause lets a section or field show: nil or empty shows unconditionally; otherwise
/// every named key's current value must be one the clause lists — a key the values lack never matches.
func matchesCondition(_ when: [String: [ParameterValue]]?, values: [String: ParameterValue]) -> Bool {
    guard let when, !when.isEmpty else { return true }
    for (key, expected) in when {
        guard let current = values[key], expected.contains(current) else { return false }
    }
    return true
}
