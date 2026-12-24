/// What a layout change set aside on a sheet, and the boxes it can go to, for the panel that lists it (`keptItems` and `shownContentTargets` of src/page-editor.ts).
public struct KeptContent: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// Where it is stored: `spread`, `left` or `right`.
        public let location: ExactString
        /// The box it is stored under, or the photo set, with what a layout that has it calls it.
        public let box: ExactString, boxLabel: String?
        /// The photo or text; of a photo set its first photo.
        public let source: ExactString
        public let isPhoto: Bool
        /// Its place among the content that other content replaced; nil for the rest.
        public let displaced: Int?
        /// How many photos a photo set has; nil for a single one. A set goes into no box.
        public let photosInSet: Int?
    }
    /// A box that the sheet shows.
    public struct Target: Equatable, Sendable {
        public let page: PageSide?, layout: ExactString, box: ExactString, label: String
        public let isPhoto: Bool
        /// The photo or text in it.
        public let holds: ExactString?
    }
    public let items: [Item], targets: [Target]

    /// Items of a photo set beyond those its layout shows are listed with the set, not here.
    init(_ sheet: JObject, _ layouts: OrderedMap<Layout>) {
        items = KeptItem.all(on: sheet, layouts).map { item in
            Item(location: ExactString(item.location.name), box: ExactString(item.box), boxLabel: layouts.entries.first { $0.value.boxes.has(item.box) }?.value.boxes[item.box]?.label,
                 source: ExactString(item.source), isPhoto: item.content == .photo, displaced: item.displaced, photosInSet: item.items?.count)
        }
        let shown: [StateLocation] = sheet["split"]?.bool == true ? PageSide.allCases.map(StateLocation.page) : [.spread]
        targets = shown.flatMap { location -> [Target] in
            guard let state = location.state(in: sheet), let definition = state.string("definition"), let layout = layouts[definition] else { return [] }
            var page: PageSide?
            if case .page(let side) = location { page = side }
            return layout.boxes.entries.compactMap { id, box in
                if box.kind == .photoSet { return nil }
                let isPhoto = box.kind == .photo
                return Target(page: page, layout: ExactString(definition), box: ExactString(id), label: box.label, isPhoto: isPhoto,
                              holds: state.object("boxes")?.object(id)?.string(isPhoto ? "photo" : "text").map(ExactString.init))
            }
        }
    }
}

extension LiveBook {
    /// nil for a sheet the book does not have.
    public func keptContent(of id: ExactString) -> KeptContent? {
        sheet(id).map { KeptContent($0.record.object, id == coverID ? context.template.coverLayouts(in: context.template.formatID) : context.template.layouts) }
    }
}
