/// `move_list_item`: moves one item of a list parameter after another, or to the start.
struct MoveListItem: OperationCommand {
    static let shape = OperationShape(ParameterTarget.fields + [
        OperationShape.required("id", .id), OperationShape.required("after", .nullable(.id))], rule: ParameterTarget.problem)

    private let target: ParameterTarget, id: String, place: ListPlace
    init(_ id: ExactString, in list: ParameterAddress, after other: ExactString?) throws {
        target = try ParameterTarget(list)
        self.id = try Check.id.take(id)
        if let other { _ = try Check.id.take(other) }
        try target.checkPlace()
        place = other.map { .after($0) } ?? .first
    }

    func run(in run: inout CommandRun) throws {
        try target.editItems(in: &run) { items in
            let item = items.remove(at: try items.index(of: id))
            if case .after(let other) = place, sameBytes(other.text, id) { throw CommandError("INVALID_POSITION", "An item cannot move after itself.") }
            items.insert(item, at: try items.position(of: place))
            return "Moved item " + id + " in "
        }
    }
}
