/// `swap_content`: two boxes exchange their photos or texts. Two items of one photo set change places in its order, and an
/// item moves out of its set into an empty box.
struct SwapContent: OperationCommand {
    static let shape = OperationShape([OperationShape.required("from", OperationShape.box.check), OperationShape.required("to", OperationShape.box.check)])

    private let from: BoxAddress, to: BoxAddress
    init(_ from: BoxPlace, _ to: BoxPlace) throws { self.init(from: try BoxAddress(from), to: try BoxAddress(to)) }
    init(from: BoxAddress, to: BoxAddress) { self.from = from; self.to = to }

    func run(in run: inout CommandRun) throws {
        let source = try run.locate(from.state), target = try run.locate(to.state)
        let kind = try run.box(from.box, in: source).kind
        if try run.box(to.box, in: target).kind != kind { throw CommandError("BOX_TYPE_MISMATCH", "Swapped boxes must accept the same content type.") }
        let states = StatePair(source, target)
        if states.isOneState && sameBytes(from.box, to.box) { return }

        let fromBox = states.from.object("boxes")?.object(from.box), toBox = states.to.object("boxes")?.object(to.box)
        let displaced = BoxContent(of: toBox)
        guard let moving = BoxContent(of: fromBox) else { throw CommandError("EMPTY_BOX", "The source box has no content to swap.") }
        for content in [moving, displaced].compactMap({ $0 }) {
            if content.kind.boxKind != kind { throw CommandError("BOX_TYPE_MISMATCH", "Stored box content has the wrong type.") }
            try run.requireSource(content.kind, content.source)
        }

        let set = PhotoSets(of: states.from).set(holding: from.box)
        if states.isOneState, let set, let other = PhotoSets(of: states.to).set(holding: to.box), sameBytes(set, other) {
            // Box states, parameters and crops stay with the keys of the items.
            let items = PhotoSets(of: states.from).items(of: set).map { sameBytes($0, from.box) ? to.box : sameBytes($0, to.box) ? from.box : $0 }
            PhotoSetEdit.setItems(items, of: set, in: states.from)
            try states.save(in: &run)
            run.changed("Swapped the places of " + from.box + " and " + to.box + " in photo set " + set, [source.sheet.id])
            return
        }
        if looksSame(fromBox, toBox) { return }

        states.to.child("boxes")[to.box] = BoxContent.box(toBox, holding: moving)
        states.from.child("boxes")[from.box] = BoxContent.box(fromBox, holding: displaced)
        var message = "Swapped content between " + from.box + " and " + to.box
        if let set, displaced == nil {
            // No item is left without a photo.
            PhotoSetEdit.remove(from.box, from: states.from)
            message = "Moved item " + from.box + " of photo set " + set + " to " + to.box
        }
        try states.save(in: &run)
        run.changed(message, states.sheets, reflow: kind == .markdown)
    }

    /// Whether the swap would change nothing: the same photo or text, shown alike, without crops of its own.
    private func looksSame(_ a: JObject?, _ b: JObject?) -> Bool {
        if a?.has("crops") == true || b?.has("crops") == true { return false }
        return ["photo", "text", "rotation", "mirror"].allSatisfy { JSON.equal(a?[$0], b?[$0]) }
            && ["centerX", "centerY"].allSatisfy { a?.object("focus")?.number($0) == b?.object("focus")?.number($0) }
    }
}

/// A box, or the item of a photo set, by the state it is in and its ID.
struct BoxAddress {
    let state: StateAddress, box: String
    init(state: StateAddress, box: String) { self.state = state; self.box = box }
    init(_ place: BoxPlace) throws { self.init(state: try StateAddress(place.sheet, page: place.page), box: try Check.id.take(place.box)) }
    /// A photo set, of which the cover has none.
    init(ofSet place: BoxPlace) throws {
        if place.sheet == coverID, let problem = Check.spread.problem(nil) { throw CommandError(invalid: problem) }
        try self.init(place)
    }
}
