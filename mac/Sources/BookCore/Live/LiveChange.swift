/// Where a parameter's value is saved.
public struct ParameterAddress: Hashable, Sendable {
    public enum Owner: Hashable, Sendable { case layout, box(ExactString), element(ExactString) }
    /// The spread or the cover (`coverID`); nil for a parameter of the whole document.
    public let sheet: ExactString?
    public let page: PageSide?
    public let owner: Owner
    public let key: ExactString

    public init(sheet: ExactString?, page: PageSide? = nil, owner: Owner = .layout, key: ExactString) { self.sheet = sheet; self.page = page; self.owner = owner; self.key = key }

    /// The way to the value inside the record of its sheet.
    var path: [ExactString] {
        let state: [ExactString] = page.map { ["pages", ExactString($0.rawValue)] } ?? []
        switch owner {
        case .layout: return state + ["params", key]
        case .box(let id): return state + ["boxes", id, "params", key]
        case .element(let id): return state + ["elements", id, "params", key]
        }
    }

    /// What a template calls a parameter it marks (`resolveEditPath` of src/editing.ts): `key` of the layout, `document.key`, `boxes.box.key`, where the box may be
    /// an item of a photo set, or `elements.element.key`. nil for anything else.
    public init?(path: String, sheet: ExactString, page: PageSide?) {
        let parts = path.split(separator: ".", omittingEmptySubsequences: false).map { ExactString(String($0)) }
        switch (parts.count, parts[0]) {
        case (1, _) where !path.isEmpty: self.init(sheet: sheet, page: page, key: parts[0])
        case (2, "document"): self.init(sheet: nil, key: parts[1])
        case (3, "boxes"): self.init(sheet: sheet, page: page, owner: .box(parts[1]), key: parts[2])
        case (3, "elements"): self.init(sheet: sheet, page: page, owner: .element(parts[1]), key: parts[2])
        default: return nil
        }
    }
    /// `fieldPath`, the way back: unique among the parameters of one sheet and page and those of the document.
    public var editPath: String {
        switch owner {
        case .layout: return sheet == nil ? "document." + key.text : key.text
        case .box(let id): return "boxes." + id.text + "." + key.text
        case .element(let id): return "elements." + id.text + "." + key.text
        }
    }
}

/// What lies between two states of a book, small enough to send for every step of a slider: which spreads to draw again,
/// which came, went or moved, which parameters have a new value, whether the title or the format is another, and which
/// sources are listed differently.
public struct LiveChange: Equatable, Sendable {
    public struct Place: Equatable, Sendable { public let index: Int; public let id: ExactString }
    public enum Order: Equatable, Sendable {
        case same
        case moved(id: ExactString, from: Int, to: Int)
        /// In place of `count` spreads from `start` on, the spreads `ids`.
        case replaced(start: Int, count: Int, ids: [ExactString])
    }
    public struct WrittenParameter: Equatable, Sendable {
        public let address: ParameterAddress
        /// nil when it went back to the template's default.
        public let value: Value?
    }
    /// A member of project.json that is a value of its own: `title`, `format`, `importMode`, `template`, or a key of a
    /// newer version.
    public struct Field: Equatable, Sendable {
        public let key: ExactString
        /// nil when the book no longer has it.
        public let value: Value?
    }
    public enum SourceKind: String, Sendable, CaseIterable { case photos, texts, files }
    /// A photo, text or file that is new, gone, elsewhere or described differently.
    public struct Source: Equatable, Sendable {
        public let kind: SourceKind
        public let id: ExactString
        /// Its entry in the book's lists; nil when it was taken out.
        public let entry: Value?
    }
    /// The spreads that are new or whose data is, at their place in the new book. A moved spread is not among them.
    public private(set) var spreads: [Place] = []
    public private(set) var order = Order.same
    public private(set) var parameters: [WrittenParameter] = []
    /// A parameter of the whole document changed, which any spread may read.
    public private(set) var isDocumentWide = false
    public private(set) var cover = false
    public private(set) var fields: [Field] = []
    public private(set) var sources: [Source] = []
    /// project.json and photos.json have new contents.
    public private(set) var project = false, photos = false

    public var isEmpty: Bool { !project && !photos }

    /// `written` names the parameters the commands wrote; those of a spread that is no longer in the book are left out.
    /// Without it, those of the document are found by comparing.
    public init(from old: LiveBook, to new: LiveBook, written: [ParameterAddress] = []) {
        compareSpreads(old.spreads, new.spreads)
        isDocumentWide = !old.params.isSame(as: new.params)
        cover = old.cover !== new.cover && old.cover?.record != new.cover?.record
        photos = old.photos !== new.photos && old.photos.record != new.photos.record
        compareFields(old.fields, new.fields)
        if photos { compareSources(.photos, old.photos.record, new.photos.record) }
        if !old.texts.isSame(as: new.texts) { compareSources(.texts, old.texts.value.record, new.texts.value.record) }
        if !old.files.isSame(as: new.files) { compareSources(.files, old.files.value.record, new.files.value.record) }
        project = !old.hasSameProject(as: new)

        var addresses = written
        if isDocumentWide && written.isEmpty {
            addresses = unique((old.parameters.entries + new.parameters.entries).map(\.key)).filter { old.parameters[$0] != new.parameters[$0] }.map { ParameterAddress(sheet: nil, key: $0) }
        }
        parameters = addresses.compactMap { address in
            guard let id = address.sheet else { return WrittenParameter(address: address, value: new.parameters[address.key]) }
            return new.sheet(id).map { WrittenParameter(address: address, value: $0.record.value(at: address.path)) }
        }
    }

    private mutating func compareFields(_ old: [Section], _ new: [Section]) {
        for section in new {
            let before = old.first { $0.key == section.key }
            if before.map({ !$0.isSame(as: section) }) ?? true { fields.append(Field(key: section.key, value: section.value)) }
        }
        for section in old where !new.contains(where: { $0.key == section.key }) { fields.append(Field(key: section.key, value: nil)) }
    }
    private mutating func compareSources(_ kind: SourceKind, _ old: Record?, _ new: Record?) {
        func byID(_ record: Record?) -> [ExactString: Value] {
            Dictionary((record?.entries ?? []).map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        }
        let before = byID(old), after = byID(new)
        for entry in new?.entries ?? [] where before[entry.key] != entry.value { sources.append(Source(kind: kind, id: entry.key, entry: entry.value)) }
        for entry in old?.entries ?? [] where after[entry.key] == nil { sources.append(Source(kind: kind, id: entry.key, entry: nil)) }
    }

    private mutating func compareSpreads(_ old: [Sheet], _ new: [Sheet]) {
        // Outside one window the spreads are the same ones in the same order.
        let start = zip(old, new).prefix { $0.id == $1.id }.count
        let end = zip(old[start...].reversed(), new[start...].reversed()).prefix { $0.id == $1.id }.count
        let was = old[start..<old.count - end], now = new[start..<new.count - end]
        let former = Dictionary(was.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (index, sheet) in new.enumerated() {
            let before = index < start ? old[index] : index >= now.endIndex ? old[index - new.count + old.count] : former[sheet.id]
            if before.map({ !$0.isSame(as: sheet) }) ?? true { spreads.append(Place(index: index, id: sheet.id)) }
        }

        let (before, after) = (was.map(\.id), now.map(\.id))
        guard let first = before.first, let last = before.last, before.count == after.count else {
            if !before.isEmpty || !after.isEmpty { order = .replaced(start: start, count: before.count, ids: after) }
            return
        }
        var forwards = Array(before.dropFirst()), backwards = [last]
        forwards.append(first)
        backwards += before.dropLast()
        if forwards == after { order = .moved(id: first, from: start, to: start + after.count - 1) }
        else if backwards == after { order = .moved(id: last, from: start + after.count - 1, to: start) }
        else { order = .replaced(start: start, count: before.count, ids: after) }
    }

    /// The change for a page that shows the book. With the `book` it leads to, it holds the new data of the changed sheets.
    public func record(with book: LiveBook? = nil) -> Record {
        var change = Record()
        if !spreads.isEmpty {
            change.set("spreads", .list(spreads.map { place in
                var spread = Record()
                spread.set("index", .number(Double(place.index)))
                spread.set("id", .text(place.id))
                if let book { spread.set("state", .record(book.spreads[place.index].record)) }
                return .record(spread)
            }))
        }
        switch order {
        case .same: break
        case .moved(let id, let from, let to):
            var moved = Record()
            moved.set("id", .text(id))
            moved.set("from", .number(Double(from)))
            moved.set("to", .number(Double(to)))
            change.set("moved", .record(moved))
        case .replaced(let start, let count, let ids):
            var replaced = Record()
            replaced.set("start", .number(Double(start)))
            replaced.set("count", .number(Double(count)))
            replaced.set("ids", .list(ids.map { .text($0) }))
            change.set("replaced", .record(replaced))
        }
        if !parameters.isEmpty { change.set("parameters", .list(parameters.map { .record($0.record) })) }
        if isDocumentWide { change.set("documentWide", .bool(true)) }
        if cover { change.set("cover", book?.sheet(coverID).map { .record($0.record) } ?? .bool(true)) }
        if !fields.isEmpty {
            var record = Record()
            for field in fields { record.set(field.key, field.value ?? .null) }
            change.set("fields", .record(record))
        }
        if !sources.isEmpty {
            var record = Record()
            for kind in SourceKind.allCases {
                // An import can bring thousands: `JObject` adds each without looking through the others.
                let entries = JObject(sources.filter { $0.kind == kind }.map { ($0.id.text, $0.entry?.json ?? .null) })
                if !entries.isEmpty { record.set(ExactString(kind.rawValue), .record(Record(entries))) }
            }
            change.set("sources", .record(record))
        }
        var files: [Value] = []
        if project { files.append(.text("project.json")) }
        if photos { files.append(.text("photos.json")) }
        change.set("files", .list(files))
        return change
    }
}

extension LiveChange.WrittenParameter {
    fileprivate var record: Record {
        var fields = Record()
        if let sheet = address.sheet { fields.set("sheet", .text(sheet)) }
        if let page = address.page { fields.set("page", .text(ExactString(page.rawValue))) }
        switch address.owner {
        case .layout: break
        case .box(let id): fields.set("box", .text(id))
        case .element(let id): fields.set("element", .text(id))
        }
        fields.set("key", .text(address.key))
        if let value { fields.set("value", value) }
        return fields
    }
}
