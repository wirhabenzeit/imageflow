/// `remove_set_item`: takes an item out of a photo set, also out of one the state keeps for another layout.
struct RemoveSetItem: OperationCommand {
    static let shape = OperationShape(OperationShape.setFields + [OperationShape.required("item", .id)])

    private let target: BoxAddress, item: String
    init(_ item: ExactString, from place: BoxPlace) throws { (target, self.item) = (try BoxAddress(ofSet: place), try Check.id.take(item)) }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state)
        try run.photoSet(target.box, in: place, orStored: true)
        _ = try run.position(ofItem: item, in: target.box, of: place)
        try StateCopy(place).removeItem(item, of: target.box, in: &run)
    }
}
