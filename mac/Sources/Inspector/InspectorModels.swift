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

/// One layout family an axis offers (the "Columns 1/2/3/4" pickers): the value the service knows the
/// option by, the label the picker shows, and the layout definition choosing it switches to.
struct FamilyChoiceOption: Codable, Equatable {
    let value: String
    let label: String
    let definition: String
}

/// One axis of the spread's layout family choices: a family ("columns"), the label the row shows, the
/// option value currently in effect, and every value the axis may take.
struct FamilyChoiceGroup: Codable, Equatable {
    let family: String
    let label: String
    let current: String
    let options: [FamilyChoiceOption]
}

/// One choice of an enum parameter: the value the template knows the option by and its label.
struct ParameterOption: Codable, Equatable {
    let value: String
    let label: String
}

/// One parameter the current layout definition exposes. `id` is scope-qualified because the same key
/// can name a spread parameter and a document parameter; `scope` is "spread" or "document", and `kind`
/// picks the native control: "boolean", "number", "string", "enum", "color", "file", or "unsupported".
/// `when` hides the field until every named key's value is one the clause lists.
struct ParameterField: Codable, Equatable, Identifiable {
    /// A selected photo's box and attached fields carry their shared edit path; regular inspector fields name their
    /// scope and key instead.
    var id: String { path ?? "\(scope):\(key)" }

    let key: String
    let scope: String
    let label: String
    let description: String?
    let kind: String
    let value: ParameterValue
    let defaultValue: ParameterValue?
    let min: Double?
    let max: Double?
    let step: Double?
    let unit: String?
    let options: [ParameterOption]?
    let multiline: Bool?
    let when: [String: [ParameterValue]]?
    /// The shared edit path of a selected photo's box parameter or attached marked field (`boxes.hero.caption`).
    var path: String? = nil
}

/// A titled group of parameter fields, itself hideable by a `when` clause evaluated against the
/// state's values.
struct ParameterSection: Codable, Equatable {
    let title: String?
    let description: String?
    let when: [String: [ParameterValue]]?
    let fields: [ParameterField]

    /// The scope the section's `when` clause reads its keys from. The service groups fields by scope, so the
    /// first field names it.
    var scope: String { fields.first?.scope ?? "spread" }
}

/// The formats a template offers, as Electron's Book settings lists them: the one in use, each option and, for a
/// book saved in a format the template no longer declares, that format's ID (`missing`), shown disabled.
struct FormatChoices: Codable, Equatable {
    struct Option: Codable, Equatable {
        let id: String
        let label: String
    }
    let current: String
    var missing: String? = nil
    let options: [Option]
}

/// A custom editor of document parameters the template declares, listed under Book settings.
struct DocumentEditorEntry: Codable, Equatable {
    let id: String
    let label: String
}

/// The parameter inspector's view of a spread (#536): which layout family axes it picks between, the
/// sections the current layout definition exposes, and the values `when` clauses evaluate against.
/// `values` are the spread's own settings; `documentValues` are the book's, kept apart so a spread setting
/// and a book setting with the same key never collide (a service that predates them omits the field, and
/// document conditions then read `values`). `contents` lists what the sheet shows, for the On-this-spread
/// section; an older service reply omits it.
struct InspectorState: Codable, Equatable {
    let spreadId: String
    let page: String?
    let title: String
    let readOnly: Bool
    let familyChoices: [FamilyChoiceGroup]
    let sections: [ParameterSection]
    let values: [String: ParameterValue]
    var documentValues: [String: ParameterValue]? = nil
    /// What the sheet shows (boxes and elements with their values), for the On-this-spread section.
    var contents: [SpreadContentItem]? = nil
    /// The On-this-spread section's title: "On this spread", "On this page" or "On the cover".
    var contentsTitle: String? = nil
    /// The Format selector of Book settings: the template's formats, nil when it has one fixed format.
    var formats: FormatChoices? = nil
    /// The template's document editors; the live editor opens one as a dialog.
    var documentEditors: [DocumentEditorEntry]? = nil
    /// The selected photo's own inspector state while a crop editor is open, when the request named its box.
    var selectedPhoto: SelectedPhotoState? = nil

    static let empty = InspectorState(spreadId: "", page: nil, title: "", readOnly: false,
                                      familyChoices: [], sections: [], values: [:])

    /// The values a `when` clause of the given scope evaluates against.
    func conditionValues(scope: String) -> [String: ParameterValue] {
        scope == "document" ? (documentValues ?? values) : values
    }
}

/// The native Inspector's "Selected photo" section while a photo is being edited on the canvas: the photo in the
/// box, the caption it carries, the box's own parameter sections and the marked fields attached to the box node.
/// `values` are the box's resolved parameters and `documentValues` the book's, for the sections' `when` clauses.
struct SelectedPhotoState: Codable, Equatable {
    struct Photo: Codable, Equatable {
        let id: String
        let name: String
    }

    struct Caption: Codable, Equatable {
        let text: String
        let printed: Bool
    }

    let spreadId: String
    let page: String?
    let box: String
    let label: String
    let readOnly: Bool
    let photo: Photo?
    let caption: Caption?
    let values: [String: ParameterValue]
    var documentValues: [String: ParameterValue]? = nil
    let boxSections: [ParameterSection]
    let attachedSections: [ParameterSection]

    /// The values a `when` clause of the given scope evaluates against.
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
