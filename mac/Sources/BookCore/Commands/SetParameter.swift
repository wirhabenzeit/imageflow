/// `set_parameter`: saves the value of one parameter of the document, a layout, a box or an element.
struct SetParameter: BookCommand {
    static let name = "set_parameter"
    static let shape = OperationShape(OperationShape.addressFields + [
        OperationShape.required("scope", .oneOf("document", "spread", "cover", "box", "element")), OperationShape.optional("owner", .id),
        OperationShape.required("key", .id), OperationShape.required("value", .parameterValue)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, value: JSON
    init(_ fields: OperationFields) throws {
        target = try ParameterTarget(fields)
        value = Check.readParameterValue(try fields.value("value"))
    }

    func run(in run: inout CommandRun) throws {
        let (parameter, located) = try target.find(in: run)
        try check(value, against: parameter, target.key, run)
        try BookSchema.checkReservedKeys(value, at: ["project.json", target.path])

        let address = ParameterAddress(sheet: located?.sheet.id, page: located?.address.page, owner: target.owner, key: ExactString(target.key))
        let new = Value(value), old = located.map { $0.sheet.record.value(at: address.path) } ?? run.book.parameters[address.key]
        if old == new { return }
        run.setParameter(address, in: located, to: new)
        if let located { run.changed("Updated " + target.path, [located.sheet.id], reflow: true) } else { run.changedEverywhere("Updated " + target.path) }
    }

    /// `validateValue`
    private func check(_ value: JSON, against parameter: Parameter, _ name: String, _ run: CommandRun) throws {
        func reject(_ why: String = "") -> CommandError { CommandError("INVALID_PARAMETER_VALUE", "Parameter " + name + " rejects this value" + why + ".") }
        switch parameter.kind {
        case .list(let fields, _, _):
            let problems = parameter.listProblems(in: value)
            if !problems.isEmpty { throw reject(": it " + problems.prefix(3).joined(separator: "; ")) }
            for item in (value.array?.items ?? []).compactMap(\.object) {
                for (key, field) in fields.entries {
                    if let value = item[key] { try check(value, against: field, name + " item " + (item.string("id") ?? "") + " field " + key, run) }
                }
            }
        case .file(let accepted):
            if !parameter.accepts(value) { throw reject() }
            guard let id = value.string, !id.isEmpty else { return }
            guard let reference = run.book.files.value.record?[ExactString(id)] else { throw CommandError("SOURCE_NOT_FOUND", "Unknown file source " + id + ".") }
            let path = (reference.text ?? reference.record?["path"]?.text)?.text.lowercased() ?? ""
            if !accepted.contains(where: path.ends) { throw CommandError("INVALID_PARAMETER_VALUE", "File " + id + " has an unsupported extension for " + name + ".") }
        default: if !parameter.accepts(value) { throw reject() }
        }
    }
}

/// The parameter an operation is about: `scope`, `owner`, `key` and the address of a state.
struct ParameterTarget {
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
        let located = try state.map(run.locate)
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
        return (parameter, located)
    }
}
