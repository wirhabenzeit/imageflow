/// `update_list_item`: changes fields of one item of a list parameter; the others keep their values.
struct UpdateListItem: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields + [
        OperationShape.required("id", .id), OperationShape.required("values", .itemValues)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String, values: JObject
    init(_ id: ExactString, in list: ParameterAddress, _ values: Record) throws {
        target = try ParameterTarget(list)
        self.id = try Check.id.take(id)
        self.values = try Check.takeItemValues(values)
        try target.checkPlace()
    }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            if values.has("id") { throw CommandError("INVALID_PARAMETER_VALUE", "An item keeps its id; update its other fields.") }
            items.update(at: try items.index(of: id), with: values)
            return "Updated item " + id + " of "
        }
    }
}
