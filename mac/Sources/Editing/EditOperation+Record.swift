import ImageFlowBookCore

/// The form in which operations come from a page, an agent or the core, and in which the rules take them.
///
/// Reading is strict: a record that would lose something is `unread`, and goes to the rules as it came, so that what they say of a malformed operation is about the one that was sent.
/// What the rules take for the same is the same here: the order of the fields, a list that is empty or left out, `cover` beside the scope "cover", `kind` of `add_sources`.
extension EditOperation {
    public init(_ record: Record) {
        var fields = OperationReader(record)
        do {
            self = try fields.operation()
            if !fields.isAtEnd { self = .unread(record) }
        } catch { self = .unread(record) }
    }

    public var record: Record {
        switch self {
        case .setTitle(let title): Self.record("set_title", ["title": .text(title)])
        case .selectFormat(let format): Self.record("select_format", ["format": .text(format)])
        case .setImportMode(let mode): Self.record("set_import_mode", ["mode": mode.value])

        case .setParameter(let at, let value): Self.record("set_parameter", at.fields, ["value": value])
        case .resetParameter(let at): Self.record("reset_parameter", at.fields)
        case .insertListItem(let item, let at, let place): Self.record("insert_list_item", at.fields, ["item": .record(item), "after": place.after])
        case .updateListItem(let id, let at, let values): Self.record("update_list_item", at.fields, ["id": .text(id), "values": .record(values)])
        case .removeListItem(let id, let at): Self.record("remove_list_item", at.fields, ["id": .text(id)])
        case .moveListItem(let id, let at, let other): Self.record("move_list_item", at.fields, ["id": .text(id), "after": .orNull(other)])

        case .insertSpread(let layout, let content, let place): Self.record("insert_spread", ["definition": .text(layout)], content.fields, place.fields)
        case .insertPagePair(let left, let right, let place): Self.record("insert_page_pair", ["pages": .record(Record(["left": left?.value, "right": right?.value]))], place.fields)
        case .duplicateSpread(let spread, let place): Self.record("duplicate_spread", ["spread": .text(spread)], place.fields)
        case .moveSpread(let spread, let other): Self.record("move_spread", ["spread": .text(spread), "after": .orNull(other)])
        case .moveSpreads(let spreads, let direction): Self.record("move_spreads", ["spreads": .texts(spreads), "to": direction.value])
        case .removeSpread(let spread): Self.record("remove_spread", ["spread": .text(spread)])
        case .swapPages(let spread): Self.record("swap_pages", ["spread": .text(spread)])
        case .clearPage(let spread, let page): Self.record("clear_page", ["spread": .text(spread), "page": page.value])
        case .switchLayout(let sheet, let page, let layout): Self.record("switch_layout", Self.place(sheet, page), ["definition": .text(layout)])

        case .assignSource(.photo(let photo), let at): Self.record("assign_source", at.fields, ["kind": .text("photo"), "source": .text(photo)])
        case .assignSource(.text(let text), let at): Self.record("assign_source", at.fields, ["kind": .text("text"), "source": .text(text)])
        case .clearBox(let at): Self.record("clear_box", at.fields)
        case .swapContent(let from, let to): Self.record("swap_content", ["from": .record(Record(from.fields)), "to": .record(Record(to.fields))])
        case .dragContent(let from, let to): Self.record("drag_content", ["from": .record(Record(from.fields)), "to": .record(to.record)])
        case .setCrop(let at, let crop, let rotation, let mirror):
            Self.record("set_crop", at.fields, ["centerX": .number(crop.centerX), "centerY": .number(crop.centerY), "zoom": .number(crop.zoom), "rotation": rotation.map { .number(Double($0)) }, "mirror": mirror.map(Value.bool)])
        case .turnPhoto(let at, let turn): Self.record("turn_photo", at.fields, ["by": turn.value])
        case .addSetItems(let photos, let at, let other): Self.record("add_set_items", at.fields, ["sources": .texts(photos), "before": other.map(Value.text)])
        case .removeSetItem(let item, let at): Self.record("remove_set_item", at.fields, ["item": .text(item)])
        case .moveSetItem(let item, let at, let other): Self.record("move_set_item", at.fields, ["item": .text(item), "before": .orNull(other)])
        case .placeKept(let kept, let to, let isSwapping):
            Self.record("place_kept", Self.place(to.sheet, nil), ["item": kept.value, "to": .record(Record(["page": to.page?.value, "box": .text(to.box)])), "swap": isSwapping ? .bool(true) : nil])
        case .discardKept(let kept, let sheet): Self.record("discard_kept", Self.place(sheet, nil), ["item": kept.value])

        case .addSources(let photos, let ids, let files, let passedOver):
            Self.record("add_sources", ["sources": photos.isEmpty ? nil : .list(photos.map(\.value)), "ids": ids.isEmpty ? nil : .texts(ids),
                                        "files": files.isEmpty && !photos.isEmpty ? nil : .list(files.map(\.value)), "passedOver": passedOver.value])
        case .replaceSource(let photo, let other): Self.record("replace_source", ["source": .text(photo), "with": .text(other)])
        case .removeSources(let kind, let ids): Self.record("remove_sources", ["kind": kind.value, "sources": .texts(ids)])
        case .relocateSources(let sources, let areCopies): Self.record("relocate_sources", ["sources": .list(sources.map(\.value)), "copies": areCopies ? .bool(true) : nil])
        case .setPhotoMetadata(let photo, let texts): Self.record("set_photo_metadata", ["photo": .text(photo), "values": .record(PhotoText.record(texts))])
        case .setTextDialect(let text, let dialect): Self.record("set_text_dialect", ["text": .text(text), "dialect": .orNull(dialect)])

        case .unread(let record): record
        }
    }

    fileprivate typealias Fields = KeyValuePairs<ExactString, Value?>
    private static func record(_ name: ExactString, _ fields: Fields...) -> Record {
        var record = Record(["op": .text(name)])
        for (key, value) in fields.joined() { if let value { record.set(key, value) } }
        return record
    }
    fileprivate static func place(_ sheet: ExactString, _ page: PageSide?) -> Fields { sheet == coverID ? ["cover": .bool(true)] : ["spread": .text(sheet), "page": page?.value] }
}

// MARK: Writing

extension Value {
    fileprivate static func orNull(_ text: ExactString?) -> Value { text.map(Value.text) ?? .null }
    fileprivate static func texts(_ texts: [ExactString]) -> Value { .list(texts.map(Value.text)) }
}
extension RawRepresentable<String> { fileprivate var value: Value { .string(rawValue) } }

extension ParameterAddress {
    fileprivate var fields: EditOperation.Fields {
        let isOnCover = sheet == coverID, spread: Value? = isOnCover ? nil : sheet.map(Value.text), page = isOnCover ? nil : page?.value
        // For its own parameters the cover is the scope.
        switch owner {
        case .layout: return ["scope": .text(sheet == nil ? "document" : isOnCover ? "cover" : "spread"), "spread": spread, "page": page, "key": .text(key)]
        case .box(let id): return ["scope": .text("box"), "cover": isOnCover ? .bool(true) : nil, "spread": spread, "page": page, "owner": .text(id), "key": .text(key)]
        case .element(let id): return ["scope": .text("element"), "cover": isOnCover ? .bool(true) : nil, "spread": spread, "page": page, "owner": .text(id), "key": .text(key)]
        }
    }
}
extension BoxPlace {
    fileprivate var fields: EditOperation.Fields { sheet == coverID ? ["cover": .bool(true), "box": .text(box)] : ["spread": .text(sheet), "page": page?.value, "box": .text(box)] }
}
extension DropPlace {
    fileprivate var record: Record {
        var record = Record(EditOperation.place(target.sheet, target.page))
        record.set(isSet ? "set" : "box", .text(target.box))
        return record
    }
}
extension ListPlace {
    fileprivate var after: Value? { switch self { case .last: nil; case .first: .null; case .after(let item): .text(item) } }
}
extension NewSpreadPlace {
    fileprivate var fields: EditOperation.Fields {
        let after: Value? = switch place { case nil: nil; case .first: .null; case .after(let spread): .text(spread) }
        return ["ref": name.map(Value.text), "after": after]
    }
}
extension NewContent {
    fileprivate var fields: EditOperation.Fields {
        ["params": parameters.isEmpty ? nil : .record(parameters), "boxes": boxes.isEmpty ? nil : .record(boxes), "elements": elements.isEmpty ? nil : .record(elements)]
    }
}
extension NewPage {
    fileprivate var value: Value {
        var record = Record(["definition": layout.map(Value.text)])
        for (key, value) in content.fields { if let value { record.set(key, value) } }
        return .record(record)
    }
}
extension KeptPlace {
    fileprivate var value: Value { .record(Record(["location": page?.value ?? .text("spread"), "box": .text(box), "source": .text(source), "displaced": displaced.map { .number(Double($0)) }])) }
}
extension ImportedFile {
    fileprivate var value: Value {
        func text(_ text: String?) -> Value? { text.map { .string($0) } }
        return .record(Record(["kind": kind.value, "id": text(id), "path": text(path), "title": text(title), "dialect": text(dialect), "linked": isLinked ? .bool(true) : nil]))
    }
}
extension LibraryPhoto {
    fileprivate var value: Value {
        func text(_ text: String?) -> Value? { text.map { .string($0) } }
        switch self {
        case .photos(let cloud, let local, let name): return .record(Record(["photos": .record(Record(["cloud": text(cloud), "local": text(local), "name": text(name)]))]))
        case .lightroom(let catalog, let uuid, let name): return .record(Record(["lightroom": .record(Record(["catalog": text(catalog), "uuid": text(uuid), "name": text(name)]))]))
        }
    }
}
extension PassedOver {
    fileprivate var value: Value? {
        func count(_ count: Int) -> Value? { count == 0 ? nil : .number(Double(count)) }
        return self == PassedOver() ? nil : .record(Record(["existing": count(existing), "skipped": count(skipped), "failed": count(failed)]))
    }
}
extension RelocatedSource {
    fileprivate var value: Value { .record(Record(["kind": kind.value, "id": .text(id), "path": .text(path), "provided": provided.isEmpty ? nil : .record(PhotoText.record(provided))])) }
}
extension PhotoText {
    fileprivate static func record(_ texts: [PhotoText]) -> Record {
        var record = Record()
        for text in texts { record.set(ExactString(text.field.rawValue), .orNull(text.text)) }
        return record
    }
}

// MARK: Reading

/// The fields of a record that nobody has read yet.
private struct OperationReader {
    private struct Unread: Error {}
    private var fields: Record
    init(_ record: Record) { fields = record }
    var isAtEnd: Bool { fields.isEmpty }

    mutating func operation() throws -> EditOperation {
        switch try text("op").text {
        case "set_title": .setTitle(try text("title"))
        case "select_format": .selectFormat(try text("format"))
        case "set_import_mode": .setImportMode(try option("mode"))

        case "set_parameter": .setParameter(try parameter(), to: try value("value"))
        case "reset_parameter": .resetParameter(try parameter())
        case "insert_list_item": .insertListItem(try record("item"), in: try parameter(), at: try listPlace())
        case "update_list_item": .updateListItem(try text("id"), in: try parameter(), values: try record("values"))
        case "remove_list_item": .removeListItem(try text("id"), from: try parameter())
        case "move_list_item": .moveListItem(try text("id"), in: try parameter(), after: try textOrNull("after"))

        case "insert_spread": .insertSpread(try text("definition"), try content(), at: try spreadPlace())
        case "insert_page_pair": try pagePair()
        case "duplicate_spread": .duplicateSpread(try spread(), at: try spreadPlace())
        case "move_spread": .moveSpread(try spread(), after: try textOrNull("after"))
        case "move_spreads": .moveSpreads(try texts("spreads"), to: try option("to"))
        case "remove_spread": .removeSpread(try spread())
        case "swap_pages": .swapPages(try spread())
        case "clear_page": .clearPage(try spread(), try option("page"))
        case "switch_layout": try switchLayout()

        case "assign_source": .assignSource(try boxSource(), to: try box())
        case "clear_box": .clearBox(try box())
        case "swap_content": .swapContent(try inside("from") { try $0.box() }, try inside("to") { try $0.box() })
        case "drag_content": .dragContent(try inside("from") { try $0.box() }, to: try inside("to") { try $0.dropPlace() })
        case "set_crop":
            .setCrop(try box(), Crop(centerX: try number("centerX"), centerY: try number("centerY"), zoom: try number("zoom")), rotation: try has("rotation") ? whole("rotation") : nil, mirror: try has("mirror") ? flag("mirror") : nil)
        case "turn_photo": .turnPhoto(try box(), try option("by"))
        case "add_set_items": .addSetItems(try texts("sources"), to: try box(), before: try optionalText("before"))
        case "remove_set_item": .removeSetItem(try text("item"), from: try box())
        case "move_set_item": .moveSetItem(try text("item"), in: try box(), before: try textOrNull("before"))
        case "place_kept": try placeKept()
        case "discard_kept": .discardKept(try kept(), of: try place(withPage: false).sheet)

        case "add_sources": try addSources()
        case "replace_source": .replaceSource(try text("source"), with: try text("with"))
        case "remove_sources": .removeSources(try option("kind"), try texts("sources"))
        case "relocate_sources": .relocateSources(try list("sources") { try $0.relocated() }, areCopies: try isMarked("copies"))
        case "set_photo_metadata": .setPhotoMetadata(try text("photo"), try inside("values") { try $0.photoTexts() })
        case "set_text_dialect": .setTextDialect(try text("text"), try textOrNull("dialect"))
        default: throw Unread()
        }
    }

    // MARK: Single fields

    private func has(_ key: ExactString) -> Bool { fields[key] != nil }
    private mutating func value(_ key: ExactString) throws -> Value { try read(key) { $0 } }
    private mutating func read<T>(_ key: ExactString, _ read: (Value) throws -> T?) throws -> T {
        guard let value = fields[key], let result = try read(value) else { throw Unread() }
        fields = fields.removing([key])
        return result
    }
    private mutating func text(_ key: ExactString) throws -> ExactString { try read(key, \.text) }
    private mutating func optionalText(_ key: ExactString) throws -> ExactString? { try has(key) ? text(key) : nil }
    private mutating func textOrNull(_ key: ExactString) throws -> ExactString? { try read(key) { $0 == .null ? .some(nil) : $0.text.map(Optional.some) } }
    private mutating func texts(_ key: ExactString) throws -> [ExactString] {
        try read(key) { value in
            guard let items = value.list else { return nil }
            let texts = items.compactMap(\.text)
            return texts.count == items.count ? texts : nil
        }
    }
    private mutating func record(_ key: ExactString) throws -> Record { try read(key, \.record) }
    private mutating func number(_ key: ExactString) throws -> Double { try read(key) { if case .number(let number) = $0 { number } else { nil } } }
    private mutating func whole(_ key: ExactString) throws -> Int {
        guard let whole = Int(exactly: try number(key)) else { throw Unread() }
        return whole
    }
    private mutating func flag(_ key: ExactString) throws -> Bool { try read(key) { if case .bool(let flag) = $0 { flag } else { nil } } }
    /// A field that is `true` or left out.
    private mutating func isMarked(_ key: ExactString) throws -> Bool {
        guard has(key) else { return false }
        guard try flag(key) else { throw Unread() }
        return true
    }
    private mutating func option<T: RawRepresentable<String> & CaseIterable>(_ key: ExactString) throws -> T { try read(key) { value in T.allCases.first { ExactString($0.rawValue) == value.text } } }

    private mutating func inside<T>(_ key: ExactString, _ read: (inout OperationReader) throws -> T) throws -> T { try Self.whole(try record(key), read) }
    private mutating func list<T>(_ key: ExactString, _ read: (inout OperationReader) throws -> T) throws -> [T] {
        try self.read(key, \.list).map { item in
            guard let record = item.record else { throw Unread() }
            return try Self.whole(record, read)
        }
    }
    private static func whole<T>(_ record: Record, _ read: (inout OperationReader) throws -> T) throws -> T {
        var inner = OperationReader(record)
        let result = try read(&inner)
        if !inner.isAtEnd { throw Unread() }
        return result
    }

    // MARK: Places

    private mutating func spread() throws -> ExactString {
        let spread = try text("spread")
        // Nobody can name the cover this way.
        if spread == coverID { throw Unread() }
        return spread
    }
    private mutating func place(withPage: Bool = true) throws -> (sheet: ExactString, page: PageSide?) {
        if try isMarked("cover") { return (coverID, nil) }
        return (try spread(), try withPage && has("page") ? option("page") : nil)
    }
    private mutating func box() throws -> BoxPlace {
        let (sheet, page) = try place()
        return BoxPlace(try text("box"), of: sheet, page: page)
    }
    private mutating func dropPlace() throws -> DropPlace {
        let (sheet, page) = try place(), isSet = has("set")
        return DropPlace(BoxPlace(try text(isSet ? "set" : "box"), of: sheet, page: page), isSet: isSet)
    }
    private mutating func parameter() throws -> ParameterAddress {
        let scope = try text("scope").text, key = try text("key")
        switch scope {
        case "document": return ParameterAddress(sheet: nil, key: key)
        case "cover":
            _ = try isMarked("cover")
            return ParameterAddress(sheet: coverID, key: key)
        case "spread":
            let spread = try spread()
            return ParameterAddress(sheet: spread, page: try has("page") ? option("page") : nil, key: key)
        case "box", "element":
            let (sheet, page) = try place(), owner = try text("owner")
            return ParameterAddress(sheet: sheet, page: page, owner: scope == "box" ? .box(owner) : .element(owner), key: key)
        default: throw Unread()
        }
    }
    private mutating func listPlace() throws -> ListPlace { try has("after") ? textOrNull("after").map(ListPlace.after) ?? .first : .last }
    private mutating func spreadPlace() throws -> NewSpreadPlace { NewSpreadPlace(try has("after") ? textOrNull("after").map(NewSpreadPlace.Place.after) ?? .first : nil, name: try optionalText("ref")) }

    // MARK: What belongs to one operation

    private mutating func content() throws -> NewContent {
        func record(_ key: ExactString, _ reader: inout OperationReader) throws -> Record { try reader.has(key) ? reader.record(key) : Record() }
        return NewContent(parameters: try record("params", &self), boxes: try record("boxes", &self), elements: try record("elements", &self))
    }
    private mutating func pagePair() throws -> EditOperation {
        let pages = try inside("pages") { pages in
            func page(_ key: ExactString, _ pages: inout OperationReader) throws -> NewPage? { try pages.has(key) ? pages.inside(key) { NewPage(try $0.optionalText("definition"), try $0.content()) } : nil }
            return (left: try page("left", &pages), right: try page("right", &pages))
        }
        return .insertPagePair(left: pages.left, right: pages.right, at: try spreadPlace())
    }
    private mutating func switchLayout() throws -> EditOperation {
        let (sheet, page) = try place()
        return .switchLayout(sheet, page: page, to: try text("definition"))
    }
    private mutating func boxSource() throws -> BoxSource {
        let source = try text("source")
        switch try text("kind") {
        case "photo": return .photo(source)
        case "text": return .text(source)
        default: throw Unread()
        }
    }
    private mutating func kept() throws -> KeptPlace {
        try inside("item") { item in
            let location = try item.text("location"), page = PageSide(rawValue: location.text)
            guard page != nil || location == "spread" else { throw Unread() }
            return KeptPlace(page: page, box: try item.text("box"), source: try item.text("source"), displaced: try item.has("displaced") ? item.whole("displaced") : nil)
        }
    }
    private mutating func placeKept() throws -> EditOperation {
        let (sheet, _) = try place(withPage: false)
        let to = try inside("to") { to in (page: try to.has("page") ? to.option("page") as PageSide : nil, box: try to.text("box")) }
        // The cover has no pages, and its place could not say which was meant.
        if sheet == coverID && to.page != nil { throw Unread() }
        return .placeKept(try kept(), to: BoxPlace(to.box, of: sheet, page: to.page), swapping: try isMarked("swap"))
    }
    private mutating func photoTexts() throws -> [PhotoText] {
        try fields.entries.map { entry in
            guard let field = PhotoText.Field(rawValue: entry.key.text) else { throw Unread() }
            return PhotoText(field, try textOrNull(entry.key))
        }
    }

    private mutating func addSources() throws -> EditOperation {
        if has("kind") { guard try text("kind") == "photo" else { throw Unread() } }
        // The rules want one of the two, and a photo in the first.
        guard has("sources") || has("files") else { throw Unread() }
        let photos = try has("sources") ? list("sources") { try $0.libraryPhoto() } : []
        if photos.isEmpty && (has("sources") || !has("files")) { throw Unread() }
        return .addSources(photos, ids: try has("ids") ? texts("ids") : [], files: try has("files") ? list("files") { try $0.importedFile() } : [],
                           passedOver: try has("passedOver") ? inside("passedOver") { try $0.passedOver() } : PassedOver())
    }
    private mutating func libraryPhoto() throws -> LibraryPhoto {
        if has("photos") { return try inside("photos") { .photos(cloud: try $0.text("cloud").text, local: try $0.optionalText("local")?.text, name: try $0.optionalText("name")?.text) } }
        return try inside("lightroom") { .lightroom(catalog: try $0.text("catalog").text, uuid: try $0.text("uuid").text, name: try $0.optionalText("name")?.text) }
    }
    private mutating func importedFile() throws -> ImportedFile {
        ImportedFile(try option("kind"), id: try text("id").text, path: try text("path").text, isLinked: try isMarked("linked"), title: try optionalText("title")?.text, dialect: try optionalText("dialect")?.text)
    }
    private mutating func passedOver() throws -> PassedOver {
        func count(_ key: ExactString, _ counts: inout OperationReader) throws -> Int { try counts.has(key) ? counts.whole(key) : 0 }
        return PassedOver(existing: try count("existing", &self), skipped: try count("skipped", &self), failed: try count("failed", &self))
    }
    private mutating func relocated() throws -> RelocatedSource {
        let provided = try has("provided") ? inside("provided") { try $0.photoTexts() } : []
        // What a library says is a text.
        if provided.contains(where: { $0.text == nil }) { throw Unread() }
        return RelocatedSource(try option("kind"), id: try text("id"), path: try text("path"), provided: provided)
    }
}
