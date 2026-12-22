/// `drag_content`: what dropping a placed photo or text does in the editor, `dragContent` of src/layouts.ts. It is no
/// operation of `apply_book_changes`. The target is a box, or a photo set as a whole.
///
/// What comes from outside a set joins it at its end, dropped on the set or on one of its items. An item dropped on its
/// own set moves to the end of the order. Everything else is a swap.
struct DragContent: BookCommand {
    static let name = "drag_content"
    static let shape = OperationShape([OperationShape.required("from", OperationShape.box.check), OperationShape.required("to", dropTarget.check)])
    private static let dropTarget = OperationShape(OperationShape.addressFields + [OperationShape.optional("box", .id), OperationShape.optional("set", .id)]) { object in
        OperationShape.addressProblem(object) ?? (object.has("box") == object.has("set") ? "Name a box or a set." : nil)
    }

    private let from: BoxAddress, to: StateAddress, box: String?, set: String?
    init(_ fields: OperationFields) throws {
        from = try BoxAddress(fields.fields("from"))
        let target = try fields.fields("to")
        (to, box, set) = (try target.state(), target.optionalText("box"), target.optionalText("set"))
    }

    func run(in run: inout CommandRun) throws {
        let source = try run.locate(from.state), target = try run.locate(to)
        let states = StatePair(source, target)
        let ownSet = PhotoSets(of: states.from).set(holding: from.box)
        let targetSet = set ?? box.flatMap(PhotoSets(of: states.to).set(holding:))
        if let box, targetSet == nil || ownSet != nil {
            try SwapContent(from: from, to: BoxAddress(state: to, box: box)).run(in: &run)
            return
        }
        guard let set = targetSet else { throw CommandError(invalid: "Name a box or a set.") }

        if states.isOneState, let ownSet, sameBytes(ownSet, set) {
            let items = PhotoSets(of: states.from).items(of: set), others = items.filter { !sameBytes($0, from.box) }
            if items.last.map({ sameBytes($0, from.box) }) ?? true { return }
            PhotoSetEdit.setItems(others + [from.box], of: set, in: states.from)
            try states.save(in: &run)
            run.changed("Moved item " + from.box + " to the end of photo set " + set, states.sheets)
            return
        }

        guard let declared = try run.layout(of: target).boxes[set], declared.kind == .photoSet else { throw CommandError("BOX_NOT_FOUND", "The layout shows no photo set " + set + ".") }
        let items = PhotoSets(of: states.to).items(of: set)
        if let max = declared.max, items.count >= max {
            throw CommandError("SET_FULL", "Photo set " + set + " holds at most \(max)" + (max == 1 ? " photo" : " photos") + " and has \(items.count), so it takes no more.")
        }
        let boxes = states.from.child("boxes"), box = boxes.object(from.box)
        guard let moving = BoxContent(of: box), moving.kind == .photo else { throw CommandError("EMPTY_BOX", "There is no photo in box " + from.box + ".") }
        try run.requireSource(.photo, moving.source)
        let key = PhotoSetEdit.newKey(in: set, layouts: run.template.layouts, spread: states.toSheet, random: run.random)
        states.to.child("boxes")[key] = BoxContent.box(nil, holding: moving)
        PhotoSetEdit.setItems(items + [key], of: set, in: states.to)
        if !PhotoSetEdit.remove(from.box, from: states.from) { boxes[from.box] = BoxContent.box(box, holding: nil) }
        try states.save(in: &run)
        run.changed("Moved photo " + moving.source + " to photo set " + set, states.sheets)
    }
}
