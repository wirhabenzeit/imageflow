/// `insert_list_item`: adds an item to a list parameter, with an ID of its own unless it brings one.
struct InsertListItem: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields + [
        OperationShape.required("item", .itemValues), OperationShape.optional("after", .nullable(.id))], rule: ParameterTarget.problem)

    private let target: ParameterTarget, fields: JObject, place: ListPlace
    init(_ item: Record, in list: ParameterAddress, at place: ListPlace) throws {
        target = try ParameterTarget(list)
        fields = try Check.takeItemValues(item)
        if case .after(let id) = place { _ = try Check.id.take(id) }
        try target.checkPlace()
        self.place = place
    }

    func run(in run: inout CommandRun) throws {
        let random = run.random
        try target.editItems(in: &run) { items in
            let id: String
            if let given = fields["id"] {
                guard let text = given.string, !items.has(text) else {
                    throw CommandError("INVALID_PARAMETER_VALUE", "Item id " + scalarText(given) + " must be a unique identifier in " + target.path + ".")
                }
                id = text
            } else { id = items.newID(random) }
            let item = JObject([("id", .string(id))] + fields.entries.filter { !sameBytes($0.key, "id") })
            items.insert(item, at: try items.position(of: place))
            return "Added item " + id + " to "
        }
    }
}

/// `String(value)`
private func scalarText(_ value: JSON) -> String {
    switch value {
    case .string(let text): return text
    case .bool(let isTrue): return isTrue ? "true" : "false"
    case .number(let number): return JSONText.number(number)
    default: return ""
    }
}
