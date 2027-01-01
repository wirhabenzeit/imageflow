/// `remove_list_item`: takes one item out of a list parameter.
struct RemoveListItem: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields + [OperationShape.required("id", .id)], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String
    init(_ id: ExactString, from list: ParameterAddress) throws {
        (target, self.id) = (try ParameterTarget(list), try Check.id.take(id))
        try target.checkPlace()
    }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            items.remove(at: try items.index(of: id))
            return "Removed item " + id + " from "
        }
    }
}
