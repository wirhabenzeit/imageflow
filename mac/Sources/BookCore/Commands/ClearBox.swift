/// `clear_box`: takes the photo or text out of a box. The key of an item removes the item from its photo set, and the ID of
/// a set all its items. What a state keeps for other layouts can be cleared too.
struct ClearBox: BookCommand {
    static let name = "clear_box"
    static let shape = OperationShape.box

    private let target: BoxAddress
    init(_ fields: OperationFields) throws { target = try BoxAddress(fields) }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), id = target.box, sheet = place.sheet.id
        let copy = StateCopy(place), state = copy.state, box = state.object("boxes")?.object(id)
        let sets = PhotoSets(of: state)

        // A stored set comes before a box of the same ID, as in the TypeScript rules.
        var isSet = state.object("sets")?.has(id) == true
        if !isSet && box == nil { isSet = try run.layout(of: place).boxes[id]?.kind == .photoSet }
        if isSet {
            let items = sets.items(of: id)
            if items.isEmpty { return }
            for item in items { PhotoSetEdit.remove(item, from: state) }
            try copy.save(in: &run)
            run.changed("Cleared photo set " + id + " (\(items.count)" + (items.count == 1 ? " photo)" : " photos)"), [sheet])
            return
        }
        if let set = sets.set(holding: id) {
            try copy.removeItem(id, of: set, in: &run)
            return
        }

        guard let box else {
            _ = try run.box(id, in: place)
            return
        }
        guard let content = BoxContent(of: box) else { return }
        // A box that no layout can show or edit goes with its parameters.
        let layouts = place.isCover ? run.template.coverLayouts : run.template.layouts
        let isDeclared = layouts.entries.contains { $0.value.boxes.has(id) }
        state.child("boxes")[id] = isDeclared ? BoxContent.box(box, holding: nil) : nil
        try copy.save(in: &run)
        run.changed("Cleared box " + id, [sheet], reflow: content.kind == .text)
    }
}
