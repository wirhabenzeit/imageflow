/// `add_set_items`: new items for a photo set, one for each photo, at its end or before an item. More than the set takes
/// are refused as a whole.
struct AddSetItems: OperationCommand {
    static let shape = OperationShape(OperationShape.setFields + [OperationShape.required("sources", .photoIDs), OperationShape.optional("before", .id)])

    private let target: BoxAddress, sources: [String], before: String?
    init(_ sources: [ExactString], to place: BoxPlace, before: ExactString?) throws {
        target = try BoxAddress(ofSet: place)
        try Check.photoIDs.take(.list(sources.map { .string($0.text) }))
        self.sources = sources.map(\.text)
        self.before = try before.map(Check.id.take)
    }

    func run(in run: inout CommandRun) throws {
        let place = try run.locate(target.state), set = target.box
        let declared = try run.photoSet(set, in: place)
        for source in sources { try run.requireSource(.photo, source) }
        let position = try before.map { try run.position(ofItem: $0, in: set, of: place) }
        let copy = StateCopy(place), items = PhotoSets(of: copy.state).items(of: set)
        if let max = declared?.max { try checkRoom(for: items.count, max) }

        let boxes = copy.state.child("boxes")
        var keys: [String] = []
        for source in sources {
            let key = PhotoSetEdit.newKey(in: set, layouts: run.template.layouts, spread: copy.sheet, taken: keys, random: run.random)
            boxes[key] = BoxContent.box(nil, holding: BoxContent(of: JObject([("photo", .string(source))])))
            keys.append(key)
        }
        var order = items
        order.insert(contentsOf: keys, at: position ?? items.count)
        PhotoSetEdit.setItems(order, of: set, in: copy.state)
        try copy.save(in: &run)

        // Later commands address each new item by the key named here.
        let message: String
        if keys.count == 1 { message = "Added photo " + sources[0] + " to photo set " + set + " as " + keys[0] } else {
            let named = zip(keys, sources).map { key, source in key + " (" + source + ")" }
            message = "Added \(keys.count) photos to photo set " + set + ": " + named.joined(separator: ", ")
        }
        run.changed(message, [place.sheet.id])
    }

    /// Items beyond the maximum, which the set keeps without showing them, count as well (`setRoom`).
    private func checkRoom(for count: Int, _ max: Int) throws {
        let room = Swift.max(0, max - count)
        if sources.count <= room { return }
        func photos(_ number: Int) -> String { "\(number)" + (number == 1 ? " photo" : " photos") }
        let rest = room == 0 ? "it takes no more" : "only " + photos(room) + " more " + (room == 1 ? "fits" : "fit")
        let holds = "Photo set " + target.box + " holds at most " + photos(max) + " and has \(count), so "
        throw CommandError("SET_FULL", holds + rest + ". Add fewer photos, or remove items first (remove_set_item).")
    }
}

extension Check {
    /// 1 to 100 IDs. As in zod, a wrong length counts before a wrong item.
    static let photoIDs = Check { value in
        guard let items = value?.array?.items else { return expected("array", value) }
        if items.isEmpty { return "Too small: expected array to have >=1 items" }
        if items.count > 100 { return "Too big: expected array to have <=100 items" }
        return items.lazy.compactMap { id.problem($0) }.first
    }
}
