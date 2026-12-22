// Where the book uses a photo or text: `storedLayouts`, `placesOf` and `usersOf` of the TypeScript rules.

/// A spread, or the cover, with those of its boxes that hold one of the sources asked for.
struct SourcePlace {
    /// `isAside`: the box is kept, but nothing shows it.
    struct Stored { let location: StateLocation, box: String, state: JObject, isAside: Bool }
    let id: ExactString
    /// A copy of the sheet that can be changed in place. The states of `boxes` are part of it.
    let sheet: JObject
    let boxes: [Stored]

    /// "2 boxes shown and 1 set aside"
    static func counted(_ places: [SourcePlace]) -> String {
        let boxes = places.flatMap(\.boxes), aside = boxes.filter(\.isAside).count, shown = boxes.count - aside
        return "\(shown)" + (shown == 1 ? " box" : " boxes") + " shown and \(aside) set aside"
    }
}

extension Content {
    /// The key of a box that names its source.
    var key: String { self == .photo ? "photo" : "text" }
}

extension CommandRun {
    /// All that stores content: the spreads and, as one more, the cover.
    var storedSheets: [Sheet] { book.spreads + (cover.map { [$0] } ?? []) }

    /// The spreads, and the cover, that store one of the sources, shown or not.
    func places(of content: Content, _ sources: Set<ExactString>) -> [SourcePlace] {
        storedSheets.filter { $0.holds(content, sources) }.map { sheet in
            let copy = sheet.record.object
            let boxes = storedBoxes(copy).filter { box in box.state.string(content.key).map { sources.contains(ExactString($0)) } ?? false }
            return SourcePlace(id: sheet.id, sheet: copy, boxes: boxes.map { location, box, state in
                let isShown = sheet.id == coverID ? coverShows(box, in: copy) : shows(box, state, at: location, in: copy)
                return SourcePlace.Stored(location: location, box: box, state: state, isAside: !isShown)
            })
        }
    }
    func users(of photo: ExactString) -> [ExactString] { storedSheets.filter { $0.holds(.photo, [photo]) }.map(\.id) }

    /// The cover in one of the layouts that fit the format. As in TypeScript, it counts as shown also in a format that has
    /// no cover at all.
    private func coverShows(_ box: String, in cover: JObject) -> Bool {
        template.coverLayouts(fitting: template.formatID)[cover.string("definition") ?? ""]?.boxes.has(box) ?? false
    }
    /// The opposite of `isKeptOutside`, for a box that holds something.
    private func shows(_ box: String, _ content: JObject, at location: StateLocation, in spread: JObject) -> Bool {
        let isSplit = spread["split"]?.bool == true
        // What was replaced is set aside under the box it was in, which can hold something else now.
        guard isSplit == (location != .spread), let state = location.state(in: spread), state.object("boxes")?.object(box) === content else { return false }
        let layout = state.string("definition").flatMap { template.layouts[$0] }
        guard let declared = PhotoSets(of: state).declaration(of: box, in: layout) else { return false }
        return declared.kind == Content(of: content)?.boxKind
    }

    /// Puts back a changed copy of a spread or the cover.
    mutating func save(_ sheet: JObject, asSheet id: ExactString) throws {
        if id == coverID { save(cover: Sheet(cover: Record(try BookSchema.parseCover(sheet)))) }
        else if let position = book.position(of: id) { try save(sheet, asSpreadAt: position) }
    }
}

extension Sheet {
    /// Whether a box holds one of the sources, in any state or set aside. It looks at the record as it is, since most sheets
    /// hold none.
    fileprivate func holds(_ content: Content, _ sources: Set<ExactString>) -> Bool {
        let key = ExactString(content.key)
        func isHeld(_ box: Record?) -> Bool { box?[key]?.text.map(sources.contains) ?? false }
        let states = [record] + PageSide.allCases.compactMap { record["pages"]?.record?[ExactString($0.rawValue)]?.record }
        return states.contains { state in state["boxes"]?.record?.entries.contains { isHeld($0.value.record) } ?? false }
            || (record["displaced"]?.list ?? []).contains { isHeld($0.record?["state"]?.record) }
    }
}
