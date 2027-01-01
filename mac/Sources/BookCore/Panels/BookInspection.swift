/// What a saved book holds, as `inspect_book` lists it (desktop/authoring-service.ts): its spreads, its cover, and its sources with the pages that show them.
public struct BookInspection: Sendable {
    private let book: LiveBook
    /// Without the template (one that does not load) neither layouts nor page numbers are known.
    private let template: Template?
    private let sequence: PageSequence?
    /// The cover as the app shows it, also one that the file does not hold yet (`withDefaultCover`).
    private let cover: Sheet?

    /// `hasTemplate`: false for a book `withoutTemplate`.
    public init(_ book: LiveBook, hasTemplate: Bool = true) {
        self.book = book
        template = hasTemplate ? book.context.template : nil
        sequence = template?.format.pageSequence(book.spreads.map(\.footprint))
        cover = book.sheet(coverID)
    }

    public var title: ExactString { book.title }
    public var format: ExactString? { book.chosenFormat }
    /// Which template the book was made from, as project.json has it.
    public var savedTemplate: Record? { book.fields.first { $0.key == "template" }?.value.record }
    /// The template's declarations in the format of the book.
    public var declarations: Record? { template?.asDeclared }
    public var pageCount: Int? { sequence?.count }

    // MARK: Spreads

    public var spreadIDs: [String] { book.spreads.map(\.id.text) }

    /// One spread. `declarations`: with what its layout, or those of its pages, declare.
    public func spread(at index: Int, declarations: Bool = false) -> Record {
        let sheet = book.spreads[index], copy = sheet.record.object
        var record = sheet.record.removing(["definition"])
        // The layout of a sheet that is shown as pages is only the one it gets back when they are joined.
        if let definition = sheet.record["definition"] { record.set(sheet.isSplit ? "restoreDefinition" : "definition", definition) }
        if let sequence { record.set("page", .record(Self.numbers(sequence.entries[index]))) }
        record.set("kept", .list(template.map { Self.kept(on: copy, $0.layouts) } ?? []))
        guard let template else { return record }
        let sets = Self.photoSets(of: sheet, template.layouts)
        if !sets.isEmpty {
            record.set("photoSets", .list(sets))
            record = Self.withoutSets(record, isSplit: sheet.isSplit, sets)
        }
        guard declarations else { return record }
        let layouts = template.asDeclared["spreads"]?.record
        func declared(_ state: Record?) -> Value? { state?["definition"]?.text.flatMap { layouts?[$0] } }
        if sheet.isSplit {
            record.set("pageDeclarations", .record(Record(["left": declared(sheet.state(.left)) ?? .null, "right": declared(sheet.state(.right)) ?? .null])))
        } else if let own = declared(sheet.record) { record.set("declarations", own) }
        return record
    }
    private static func numbers(_ entry: PageSequence.Entry) -> Record {
        let pages = entry.pages.map { Value.number(Double($0)) }
        switch entry.shown {
        case .spread: return Record(["left": pages.first, "right": pages.last])
        case .end(.left): return Record(["left": pages.first])
        case .end(.right): return Record(["right": pages.first])
        case .page: return Record(["number": pages.first])
        }
    }
    /// `inspectedKept` of src/page-editor.ts.
    private static func kept(on sheet: JObject, _ layouts: OrderedMap<Layout>) -> [Value] {
        KeptItem.all(on: sheet, layouts).map { item in
            var label: String?
            if item.items != nil { label = layouts.entries.first { $0.value.boxes.has(item.box) }?.value.boxes[item.box]?.label ?? item.box }
            return .record(Record(["id": .text(ExactString(item.box)), "kind": .text(item.content == .photo ? "photo" : "text"), "source": .text(ExactString(item.source)),
                                   "location": .text(ExactString(item.location.name)), "replaced": item.displaced.map { _ in .bool(true) },
                                   "items": item.items.map { .list($0.map { .text(ExactString($0)) }) }, "label": label.map { .text(ExactString($0)) }]))
        }
    }
    /// `inspectedSets` of src/page-editor.ts: also those without photos.
    private static func photoSets(of sheet: Sheet, _ layouts: OrderedMap<Layout>) -> [Value] {
        let pages: [PageSide?] = sheet.isSplit ? PageSide.allCases : [nil]
        return pages.flatMap { page -> [Value] in
            guard let state = sheet.state(page), let layout = state["definition"]?.text.flatMap({ layouts[$0.text] }) else { return [] }
            let sets = PhotoSets(of: state)
            return layout.boxes.entries.filter { $0.value.kind == .photoSet }.map { id, box in
                let keys = sets.items(of: id).filter { !layout.boxes.has($0) }
                let items = keys.enumerated().map { index, key -> Value in
                    var item = Record(["box": .text(ExactString(key))])
                    for entry in state["boxes"]?.record?[ExactString(key)]?.record?.entries ?? [] { item.set(entry.key, entry.value) }
                    item.set("shown", .bool(index < box.max ?? .max))
                    return .record(item)
                }
                return .record(Record(["set": .text(ExactString(id)), "page": page.map { .text(ExactString($0.rawValue)) }, "label": .text(ExactString(box.label)),
                                       "min": box.min.map { .number(Double($0)) }, "max": box.max.map { .number(Double($0)) }, "items": .list(items)]))
            }
        }
    }

    /// The record without what `photoSets` lists: the items among its boxes, and their order in `sets`.
    private static func withoutSets(_ record: Record, isSplit: Bool, _ sets: [Value]) -> Record {
        func cleaned(_ state: Record, _ page: PageSide?) -> Record {
            var state = state
            let own = sets.compactMap(\.record).filter { $0["page"]?.text?.text == page?.rawValue }
            let items = Set(own.flatMap { $0["items"]?.list ?? [] }.compactMap { $0.record?["box"]?.text }), ids = Set(own.compactMap { $0["set"]?.text })
            if let boxes = state["boxes"]?.record { state.set("boxes", .record(Record(ordered: boxes.entries.filter { !items.contains($0.key) }))) }
            if let all = state["sets"]?.record {
                let left = Record(ordered: all.entries.filter { !ids.contains($0.key) })
                if left.isEmpty { state = state.removing(["sets"]) } else { state.set("sets", .record(left)) }
            }
            return state
        }
        guard isSplit else { return cleaned(record, nil) }
        var record = record, pages = record["pages"]?.record ?? Record()
        for side in PageSide.allCases { if let state = pages[ExactString(side.rawValue)]?.record { pages.set(ExactString(side.rawValue), .record(cleaned(state, side))) } }
        record.set("pages", .record(pages))
        return record
    }

    // MARK: Cover

    /// The cover as it is saved, or the empty one its format brings.
    public var coverRecord: Record? { cover?.record }
    /// Its measures for this number of pages; nil when the format of the book has no cover.
    private var resolved: ResolvedCover? {
        guard let template, let sequence, format.map({ template.formats.isEmpty || $0 == ExactString(template.formatID) }) ?? true else { return nil }
        return template.resolvedCover(interiorPages: sequence.count)
    }
    /// How the cover is, with its layout; `artwork`: and what is on it. nil for a book without one.
    public func coverSummary(artwork: Bool) -> Record? {
        let resolved = resolved
        guard resolved != nil || cover != nil else { return nil }
        var summary: Record
        if let resolved, let template {
            summary = Record(["status": .text(resolved.isProvisional ? "provisional" : "ready"), "interiorPages": .number(Double(sequence?.count ?? 0)),
                              "previewPages": resolved.isProvisional ? .number(Double(resolved.pages)) : nil, "geometry": .record(Self.geometry(resolved.geometry, template))])
        } else { summary = Record(["status": .text("unavailable"), "reason": .text("The active format has no exterior cover.")]) }
        summary.set("layout", cover?.record["definition"] ?? .null)
        if artwork { summary.set("artwork", cover.map { .record($0.record) } ?? .null) }
        return summary
    }
    private static func geometry(_ cover: CoverGeometry, _ template: Template) -> Record {
        let declared = template.asDeclared["coverFormats"]?.record?[ExactString(template.formatID)]?.record
        var regions = Record(), safe = Record()
        for (region, area, inner) in cover.regions {
            regions.set(ExactString(region.rawValue), rectangle(area))
            safe.set(ExactString(region.rawValue), inner.map(rectangle) ?? .null)
        }
        return Record(["outerKind": declared?["outer"]?.record?["kind"], "sheet": rectangle(cover.sheet), "trim": rectangle(cover.trim), "regions": .record(regions), "safe": .record(safe),
                       "folds": .list(cover.folds.map { .number($0) }), "avoid": .list(cover.avoid.map(rectangle)), "output": declared?["output"]])
    }
    private static func rectangle(_ area: Rectangle) -> Value {
        .record(Record(["x": .number(area.x), "y": .number(area.y), "width": .number(area.width), "height": .number(area.height)]))
    }

    // MARK: Parameters

    /// The values of the document's parameters, and what the template declares of them.
    public var document: Record { Record(["values": .record(book.parameters), "declarations": template?.asDeclared["parameters"]]) }

    // MARK: Sources

    /// The photos, texts and files, each with its `usage`: the spreads and the cover that show it. `facts` is what is known of a photo beyond its entry in the book.
    public func sources(facts: (ExactString) -> Record?) -> [Record] {
        let usage = usage
        func uses(_ content: Content, _ id: ExactString) -> Value { .list(usage[Use(content: content, source: id)] ?? []) }
        let photos = book.photos.record.entries.map { entry -> Record in
            var record = Record(["kind": .text("photo"), "id": .text(entry.key)])
            for own in (entry.value.record?.entries ?? []) + (facts(entry.key)?.entries ?? []) { record.set(own.key, own.value) }
            if let name = Self.linkedName(entry.value.record) {
                record.set("linked", .bool(true))
                record.set("locator", name)
            }
            record.set("usage", uses(.photo, entry.key))
            return record
        }
        func documents(_ section: Section, _ kind: ExactString) -> [Record] {
            (section.value.record?.entries ?? []).map { entry in
                let own = entry.value.record, locator = Self.linkedName(own)
                return Record(["kind": .text(kind), "id": .text(entry.key), "path": entry.value.text.map(Value.text) ?? own?["path"], "linked": .bool(locator != nil), "locator": locator,
                               "usage": kind == "text" ? uses(.text, entry.key) : nil])
            }
        }
        return photos + documents(book.texts, "text") + documents(book.files, "file")
    }
    /// What the book says of a file that is somewhere else, which is all it says: where that is on this Mac, only `SourceLocations` knows.
    private static func linkedName(_ entry: Record?) -> Value? {
        entry?["linked"]?.record.map { .record(Record(["provider": .text("linked"), "name": $0["name"]])) }
    }
    private struct Use: Hashable { let content: Content, source: ExactString }
    /// `sourceUsage` of src/editing.ts: what a photo or text in a parameter is used for does not count, nor content that is set aside.
    private var usage: [Use: [Value]] {
        var usage: [Use: [Value]] = [:]
        func add(_ boxes: [JObject], _ place: Value) {
            var here: Set<Use> = []
            for box in boxes {
                for (content, id) in [(Content.photo, box.string("photo")), (.text, box.string("text"))] {
                    guard let id, !id.isEmpty, here.insert(Use(content: content, source: ExactString(id))).inserted else { continue }
                    usage[Use(content: content, source: ExactString(id)), default: []].append(place)
                }
            }
        }
        for (index, sheet) in book.spreads.enumerated() {
            let copy = sheet.record.object, boxes = storedBoxes(copy).filter { location, box, state in template?.shows(box, state, at: location, in: copy) ?? true }
            add(boxes.map(\.state), .record(Record(["spread": .text(sheet.id), "pages": .text(ExactString(sequence?.entries[index].label ?? ""))])))
        }
        if let saved = book.cover?.record.object, resolved != nil, let template, let definition = cover?.record["definition"]?.text,
           let layout = template.coverLayouts(fitting: template.formatID)[definition.text] {
            let boxes = (saved.object("boxes")?.entries ?? []).filter { layout.boxes.has($0.key) }
            add(boxes.compactMap(\.value.object), .record(Record(["cover": .bool(true), "pages": .text("Cover")])))
        }
        return usage
    }
}
