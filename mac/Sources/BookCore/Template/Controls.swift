// How a template arranges the generated controls of some parameters (src/controls.ts).

/// The values that other parameters of the scope need for a control to show: for each of them, one of the values listed.
public typealias ControlCondition = OrderedMap<[Value]>

/// An entry of a `controls` list. A parameter the list leaves out keeps its value and has no control.
public enum ControlItem: Sendable {
    /// The control of one parameter, with a label and a description of its own if they are given.
    case parameter(String, label: String?, description: String?, when: ControlCondition?)
    case group(String, description: String?, controls: [ControlItem], when: ControlCondition?)

    init(_ json: JSON) throws {
        if let parameter = json.string { self = .parameter(parameter, label: nil, description: nil, when: nil); return }
        guard let declared = json.object else { throw TemplateError(problem: "a control is neither a parameter nor a group") }
        let description = declared.string("description")
        let when: ControlCondition? = try declared["when"].map { try declarations($0) { value in value.array?.items.map(Value.init) ?? [Value(value)] } }
        if let group = declared.string("group") {
            self = .group(group, description: description, controls: try Self.all(declared["controls"]) ?? [], when: when)
        } else if let parameter = declared.string("parameter") {
            self = .parameter(parameter, label: declared.string("label"), description: description, when: when)
        } else { throw TemplateError(problem: "a control names neither a parameter nor a group") }
    }
    /// nil where the template declares no list: every parameter then has a control. An empty list shows none.
    static func all(_ json: JSON?) throws -> [ControlItem]? { try json?.array?.items.map(ControlItem.init) }
}
