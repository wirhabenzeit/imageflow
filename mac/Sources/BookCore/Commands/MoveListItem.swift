/// `move_list_item`: moves one item of a list parameter after another, or to the start.
struct MoveListItem: BookCommand {
    static let name = "move_list_item"
    static let shape = OperationShape(ParameterTarget.fields + [
        OperationShape.required("id", .id), OperationShape.required("after", .nullable(.id))], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String, place: ListItems.Place
    init(_ fields: OperationFields) throws {
        target = try ParameterTarget(fields)
        id = try fields.text("id")
        place = try ListItems.Place(fields)
    }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            let item = items.remove(at: try items.index(of: id))
            if case .after(let other) = place, sameBytes(other, id) { throw CommandError("INVALID_POSITION", "An item cannot move after itself.") }
            items.insert(item, at: try items.position(of: place))
            return "Moved item " + id + " in "
        }
    }
}
