/// `set_parameter`: saves the value of one parameter of the document, a layout, a box or an element.
struct SetParameter: BookCommand {
    static let name = "set_parameter"
    static let shape = OperationShape(ParameterTarget.fields + [OperationShape.required("value", .parameterValue)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, value: JSON
    init(_ fields: OperationFields) throws {
        target = try ParameterTarget(fields)
        value = Check.readParameterValue(try fields.value("value"))
    }

    func run(in run: inout CommandRun) throws {
        let (parameter, located) = try target.find(in: run)
        try run.check(value, against: parameter, target.key)
        try BookSchema.checkReservedKeys(value, at: ["project.json", target.path])

        let new = Value(value)
        if target.saved(in: run, located) == new { return }
        run.setParameter(target.address(in: located), in: located, to: new)
        target.report("Updated ", in: &run, located)
    }
}

/// The parameter an operation is about: `scope`, `owner`, `key` and the address of a state.
struct ParameterTarget {
    static let fields = OperationShape.addressFields + [
        OperationShape.required("scope", .oneOf("document", "spread", "cover", "box", "element")), OperationShape.optional("owner", .id),
        OperationShape.required("key", .id)]

    let key: String
    /// How messages name it: "document.accent", "boxes.hero.frame", "caption".
    let path: String
    let owner: ParameterAddress.Owner
    /// nil for a parameter of the whole document.
    private let state: StateAddress?

    init(_ fields: OperationFields) throws {
        key = try fields.text("key")
        switch try fields.text("scope") {
        case "document": (owner, path, state) = (.layout, "document." + key, nil)
        case "cover": (owner, path, state) = (.layout, key, .cover)
        case "box": (owner, path, state) = (.box(ExactString(try fields.text("owner"))), "boxes." + (try fields.text("owner")) + "." + key, try fields.state())
        case "element": (owner, path, state) = (.element(ExactString(try fields.text("owner"))), "elements." + (try fields.text("owner")) + "." + key, try fields.state())
        default: (owner, path, state) = (.layout, key, try fields.state())
        }
    }
    /// `validParameterTarget`
    static func problem(_ object: JObject) -> String? {
        let isValid: Bool
        switch object.string("scope") {
        case "document": isValid = !["spread", "owner", "page", "cover"].contains(where: object.has)
        case "cover": isValid = !["spread", "owner", "page"].contains(where: object.has)
        case "spread": isValid = object.has("spread") && !object.has("cover") && !object.has("owner")
        default: isValid = OperationShape.addressProblem(object) == nil && object.has("owner")
        }
        return isValid ? nil : "Use document or cover for layout-wide settings, spread with a spread ID, or box/element with an owner and a spread or cover target."
    }

    /// `parameterTarget`: its declaration, and the state its value is saved in.
    func find(in run: CommandRun) throws -> (Parameter, CommandRun.Located?) {
        let located = try locate(in: run)
        return (try declaration(in: run, located), located)
    }
    /// `parameterLocation`: the state its value is saved in, whether the template declares it or not; nil for the document.
    func locate(in run: CommandRun) throws -> CommandRun.Located? { try state.map(run.locate) }
    func address(in located: CommandRun.Located?) -> ParameterAddress {
        ParameterAddress(sheet: located?.sheet.id, page: located?.address.page, owner: owner, key: ExactString(key))
    }
    /// The value saved for it; nil if there is none.
    func saved(in run: CommandRun, _ located: CommandRun.Located?) -> Value? {
        guard let located else { return run.book.parameters[ExactString(key)] }
        return located.sheet.record.value(at: address(in: located).path)
    }
    /// Reports that its value is another: "Updated " and the like, before its name.
    func report(_ what: String, in run: inout CommandRun, _ located: CommandRun.Located?) {
        if let located { run.changed(what + path, [located.sheet.id], reflow: true) } else { run.changedEverywhere(what + path, reflow: true) }
    }

    func declaration(in run: CommandRun, _ located: CommandRun.Located?) throws -> Parameter {
        var declared = run.template.parameters
        if let located {
            let layout = (located.isCover ? try run.coverLayouts() : run.template.layouts)[located.definition]
            switch owner {
            case .layout: declared = layout?.parameters ?? .init()
            case .box(let id): declared = PhotoSets(of: located.state).declaration(of: id.text, in: layout, beyondMax: true)?.parameters ?? .init()
            case .element(let id): declared = layout?.elements[id.text]?.parameters ?? .init()
            }
        }
        guard let parameter = declared[key] else { throw CommandError("PARAMETER_NOT_FOUND", "The current template has no parameter at this location.") }
        return parameter
    }
}
