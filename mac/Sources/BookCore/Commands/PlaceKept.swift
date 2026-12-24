/// `place_kept`: puts a photo or text that a layout change set aside into a box that its spread shows. A box that holds something is refused, unless the
/// two are to be exchanged: then what the box held is set aside in the other's place.
struct PlaceKept: BookCommand {
    static let name = "place_kept"
    static let shape = OperationShape(KeptAddress.fields + [
        OperationShape.required("to", OperationShape([OperationShape.optional("page", .oneOf("left", "right")), OperationShape.required("box", .id)]).check),
        OperationShape.optional("swap", .onlyTrue),
    ]) { object in
        OperationShape.addressProblem(object) ?? (object.has("cover") && object.object("to")?.has("page") == true ? "The cover has no pages." : nil)
    }

    private let from: KeptAddress, to: BoxAddress, swaps: Bool
    init(_ fields: OperationFields) throws {
        from = try KeptAddress(fields)
        let target = try fields.fields("to"), page = target.optionalText("page").flatMap(PageSide.init)
        var state = from.sheet
        if case .spread(let id, _) = state { state = .spread(id, page: page) }
        to = BoxAddress(state: state, box: try target.text("box"))
        swaps = fields.has("swap")
    }

    func run(in run: inout CommandRun) throws {
        let (item, sheet, id) = try from.find(in: run)
        guard let kept = item.state(in: sheet), let moving = BoxContent(of: kept) else {
            throw CommandError("BOX_TYPE_MISMATCH", "Photo set " + item.box + " is set aside as a whole and goes in no box. It shows again in a layout with this set.")
        }
        let place = try run.locate(to.state)
        try run.require(run.box(to.box, in: place), to.box, toAccept: item.content)
        if try !run.layout(of: place).boxes.has(to.box) {
            throw CommandError("BOX_TYPE_MISMATCH", "Box " + to.box + " is an item of photo set " + (PhotoSets(of: place.state).set(holding: to.box) ?? "") + ". Content set aside goes in a box of its own.")
        }
        let location = to.state.page.map { StateLocation.page($0) } ?? .spread
        guard let boxes = location.state(in: sheet)?.child("boxes") else { return }
        let box = boxes.object(to.box), held = BoxContent(of: box)
        if let held, !swaps {
            throw CommandError("BOX_NOT_EMPTY", "Box " + to.box + " holds " + held.kind.key + " " + held.source + ". Choose an empty box, or set swap to exchange the two.")
        }
        boxes[to.box] = BoxContent.box(box, holding: moving)
        if item.displaced != nil {
            item.setDisplaced(held.map { .record([("from", .string(location.name)), ("box", .string(to.box)), ("state", BoxContent.box(box, holding: $0))]) }, in: sheet)
        } else { item.location.state(in: sheet)?.child("boxes")[item.box] = BoxContent.box(kept, holding: held) }
        try run.save(sheet, of: from.sheet)
        let aside = held.map { "; " + $0.kind.key + " " + $0.source + " is set aside" } ?? ""
        run.changed("Placed " + moving.kind.key + " " + moving.source + ", which was set aside, in " + to.box + aside, [id], reflow: moving.kind == .text)
    }
}
