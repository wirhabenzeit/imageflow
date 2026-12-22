/// `move_set_item`: another place for an item in the order of its photo set, before another item or at the end.
struct MoveSetItem: BookCommand {
    static let name = "move_set_item"
    static let shape = OperationShape(OperationShape.setFields + [OperationShape.required("item", .id), OperationShape.required("before", .nullable(.id))])

    /// `before`: nil for the end.
    private let target: BoxAddress, item: String, before: String?
    init(_ fields: OperationFields) throws { target = try BoxAddress(fields); item = try fields.text("item"); before = fields.optionalText("before") }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), set = target.box
        try run.photoSet(set, in: place, orStored: true)
        let from = try run.position(ofItem: item, in: set, of: place)
        var to: Int?
        if let before {
            if sameBytes(before, item) { throw CommandError("INVALID_POSITION", "An item cannot move before itself.") }
            to = try run.position(ofItem: before, in: set, of: place)
        }
        let copy = StateCopy(place)
        var items = PhotoSets(of: copy.state).items(of: set)
        items.remove(at: from)
        // The place among the others, now that the item is out.
        let position = to.map { $0 > from ? $0 - 1 : $0 } ?? items.count
        if position == from { return }
        items.insert(item, at: position)
        PhotoSetEdit.setItems(items, of: set, in: copy.state)
        try copy.save(in: &run)
        run.changed("Moved item " + item + " in photo set " + set, [place.sheet.id])
    }
}
