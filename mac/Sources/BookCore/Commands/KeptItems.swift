// Content that a spread or the cover stores and nothing shows: a layout change set it aside. `keptItems` of src/page-editor.ts, and what
// `place_kept` and `discard_kept` share.

/// One entry of the list. The items of a photo set that no shown layout shows are one entry.
struct KeptItem {
    let location: StateLocation
    /// The box it is stored under; the set, for a set.
    let box: String
    let content: Content
    /// For a set the photo of its first item.
    let source: String
    /// Its index in `displaced`, for content that other content replaced.
    var displaced: Int?
    /// The items, for a set.
    var items: [String]?

    /// All there is on a sheet, a spread or the cover, whose layouts these are. Items beyond what a set shows are not among it: they are listed with the set.
    static func all(on sheet: JObject, _ layouts: OrderedMap<Layout>) -> [KeptItem] {
        let isSplit = sheet["split"]?.bool == true
        var kept: [KeptItem] = []
        for location in [.spread] + PageSide.allCases.map(StateLocation.page) {
            guard let state = location.state(in: sheet) else { continue }
            let layout = isSplit == (location != .spread) ? state.string("definition").flatMap { layouts[$0] } : nil
            let sets = PhotoSets(of: state)
            var places: [ExactString: Int] = [:]
            for (id, value) in state.object("boxes")?.entries ?? [] {
                guard let content = BoxContent(of: value.object), sets.declaration(of: id, in: layout)?.kind != content.kind.boxKind else { continue }
                guard let set = sets.set(holding: id) else {
                    kept.append(KeptItem(location: location, box: id, content: content.kind, source: content.source))
                    continue
                }
                if layout?.boxes[set]?.kind == .photoSet { continue }
                if let place = places[ExactString(set)] { kept[place].items?.append(id) } else {
                    places[ExactString(set)] = kept.count
                    kept.append(KeptItem(location: location, box: set, content: content.kind, source: content.source, items: [id]))
                }
            }
        }
        for (index, value) in (sheet.array("displaced")?.items ?? []).enumerated() {
            guard let item = value.object, let from = item.string("from").flatMap(StateLocation.init(name:)), let box = item.string("box"), let content = BoxContent(of: item.object("state")) else { continue }
            kept.append(KeptItem(location: from, box: box, content: content.kind, source: content.source, displaced: index))
        }
        return kept
    }
    /// The box itself, in the sheet it was found on; nil for a set.
    func state(in sheet: JObject) -> JObject? {
        if let displaced { return sheet.array("displaced")?.items[displaced].object?.object("state") }
        return items == nil ? location.state(in: sheet)?.object("boxes")?.object(box) : nil
    }
    /// Puts something else in the place of content that was replaced, or takes the place away.
    func setDisplaced(_ item: JSON?, in sheet: JObject) {
        guard let displaced, var items = sheet.array("displaced")?.items else { return }
        items.replaceSubrange(displaced...displaced, with: item.map { [$0] } ?? [])
        sheet["displaced"] = items.isEmpty ? nil : .list(items)
    }
}

/// Which content set aside is meant: where it is, and what it is, so that something else that is there by then is not taken for it.
struct KeptAddress {
    /// The fields of `place_kept` and `discard_kept` that say so.
    static let fields = [OperationShape.optional("spread", .spread), OperationShape.optional("cover", .onlyTrue), OperationShape.required("item", item.check)]
    private static let item = OperationShape([OperationShape.required("location", .oneOf("spread", "left", "right")), OperationShape.required("box", .id),
                                              OperationShape.required("source", .id), OperationShape.optional("displaced", .index)])
    /// The cover, or the spread as a whole.
    let sheet: StateAddress
    let location: StateLocation, box: String, source: String, displaced: Int?

    init(_ fields: OperationFields) throws {
        sheet = try fields.state()
        let item = try fields.fields("item"), name = try item.text("location")
        guard let location = StateLocation(name: name) else { throw CommandError(invalid: "The field location is no location.") }
        self.location = location
        box = try item.text("box")
        source = try item.text("source")
        displaced = try item.has("displaced") ? item.value("displaced").number.map { Int($0) } : nil
    }

    /// The content, with a copy of its sheet that can be changed in place.
    func find(in run: CommandRun) throws -> (item: KeptItem, sheet: JObject, id: ExactString) {
        let record: Sheet, layouts: OrderedMap<Layout>, name: String
        switch sheet {
        case .cover: (record, layouts, name) = (try run.locate(.cover).sheet, try run.coverLayouts(), "The cover")
        case .spread(let id, _):
            record = run.book.spreads[try run.position(of: id)]
            (layouts, name) = (run.template.layouts, "Spread " + record.id.text)
        }
        let copy = record.record.object
        let found = KeptItem.all(on: copy, layouts).first { $0.location == location && sameBytes($0.box, box) && sameBytes($0.source, source) && $0.displaced == displaced }
        guard let found else {
            throw CommandError("ITEM_NOT_FOUND", name + " has no " + source + " set aside from box " + box + (displaced.map { " at \($0)" } ?? "") + " (" + location.name
                               + "). inspect_book lists what is set aside under kept.")
        }
        return (found, copy, record.id)
    }
}

extension CommandRun {
    /// Puts a changed copy of a spread or the cover back.
    mutating func save(_ copy: JObject, of address: StateAddress) throws {
        switch address {
        case .cover: try save(copy, as: locate(.cover))
        case .spread(let id, _): try save(copy, asSpreadAt: position(of: id))
        }
    }
}

extension Check {
    static let index = Check { value in
        guard let number = value?.number else { return expected("number", value) }
        if number != number.rounded() { return "Invalid input: expected int, received number" }
        if number < 0 { return "Too small: expected number to be >=0" }
        return number > 9007199254740991 ? "Too big: expected int to be <=9007199254740991" : nil
    }
}
