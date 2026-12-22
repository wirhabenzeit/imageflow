/// `update_list_item`: changes fields of one item of a list parameter; the others keep their values.
struct UpdateListItem: BookCommand {
    static let name = "update_list_item"
    static let shape = OperationShape(ParameterTarget.fields + [
        OperationShape.required("id", .id), OperationShape.required("values", .itemValues)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String, values: JObject
    init(_ fields: OperationFields) throws {
        target = try ParameterTarget(fields)
        id = try fields.text("id")
        values = fields.itemValues("values")
    }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            if values.has("id") { throw CommandError("INVALID_PARAMETER_VALUE", "An item keeps its id; update its other fields.") }
            items.update(at: try items.index(of: id), with: values)
            return "Updated item " + id + " of "
        }
    }
}
