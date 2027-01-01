/// `set_parameter`: saves the value of one parameter of the document, a layout, a box or an element.
struct SetParameter: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields + [OperationShape.required("value", .parameterValue)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, value: JSON
    init(_ address: ParameterAddress, to value: Value) throws {
        target = try ParameterTarget(address)
        let value = value.written
        try Check.parameterValue.take(value)
        try target.checkPlace()
        self.value = Check.readParameterValue(value)
    }

    func run(in run: inout CommandRun) throws {
        let (parameter, located) = try target.find(in: run)
        try run.check(value, against: parameter, target.key)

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
    private let isPlace: Bool

    init(_ address: ParameterAddress) throws {
        let isOfDocument = address.sheet == nil
        state = try address.sheet.map { try StateAddress($0, page: address.page) }
        switch address.owner {
        case .layout:
            key = try Check.id.take(address.key)
            (path, isPlace) = (isOfDocument ? "document." + key : key, !isOfDocument || address.page == nil)
        case .box(let id):
            path = "boxes." + (try Check.id.take(id)) + "." + address.key.text
            (key, isPlace) = (try Check.id.take(address.key), !isOfDocument)
        case .element(let id):
            path = "elements." + (try Check.id.take(id)) + "." + address.key.text
            (key, isPlace) = (try Check.id.take(address.key), !isOfDocument)
        }
        owner = address.owner
    }
    /// Refuses an address that says a page or a box, but not on which sheet. After what else an operation says, as with a record.
    func checkPlace() throws { if !isPlace { throw CommandError(invalid: Self.wrongPlace) } }
    /// `validParameterTarget`
    static func problem(_ object: JObject) -> String? {
        let isValid: Bool
        switch object.string("scope") {
        case "document": isValid = !["spread", "owner", "page", "cover"].contains(where: object.has)
        case "cover": isValid = !["spread", "owner", "page"].contains(where: object.has)
        case "spread": isValid = object.has("spread") && !object.has("cover") && !object.has("owner")
        default: isValid = OperationShape.addressProblem(object) == nil && object.has("owner")
        }
        return isValid ? nil : wrongPlace
    }
    private static let wrongPlace = "Use document or cover for layout-wide settings, spread with a spread ID, or box/element with an owner and a spread or cover target."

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
