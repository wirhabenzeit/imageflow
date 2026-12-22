/// `remove_list_item`: takes one item out of a list parameter.
struct RemoveListItem: BookCommand {
    static let name = "remove_list_item"
    static let shape = OperationShape(ParameterTarget.fields + [OperationShape.required("id", .id)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String
    init(_ fields: OperationFields) throws { target = try ParameterTarget(fields); id = try fields.text("id") }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            items.remove(at: try items.index(of: id))
            return "Removed item " + id + " from "
        }
    }
}
