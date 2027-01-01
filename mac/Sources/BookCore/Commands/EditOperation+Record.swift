/// The form in which operations come from a page or an agent, and in which a template declares the first spreads of a book. Only those are read here: what the app asks for itself has
/// no other form than the typed one.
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
}

/// As a page sends it. One that is no operation is `unread`, and not an error: the rules say what is wrong with it.
extension EditOperation: Decodable {
    public init(from decoder: any Decoder) throws { self.init(try Record(from: decoder)) }
}

// MARK: Reading

/// The fields of a record that nobody has read yet.
private struct OperationReader {
    private struct Unread: Error {}
    private var fields: Record
    init(_ record: Record) { fields = record }
    var isAtEnd: Bool { fields.isEmpty }

    mutating func operation() throws -> EditOperation {
        guard let name = OperationName(rawValue: try text("op").text) else { throw Unread() }
        return switch name {
        case .setTitle: .setTitle(try text("title"))
        case .selectFormat: .selectFormat(try text("format"))
        case .setImportMode: .setImportMode(try option("mode"))

        case .setParameter: .setParameter(try parameter(), to: try value("value"))
        case .resetParameter: .resetParameter(try parameter())
        case .insertListItem: .insertListItem(try record("item"), in: try parameter(), at: try listPlace())
        case .updateListItem: .updateListItem(try text("id"), in: try parameter(), values: try record("values"))
        case .removeListItem: .removeListItem(try text("id"), from: try parameter())
        case .moveListItem: .moveListItem(try text("id"), in: try parameter(), after: try textOrNull("after"))

        case .insertSpread: .insertSpread(try text("definition"), try content(), at: try spreadPlace())
        case .insertPagePair: try pagePair()
        case .duplicateSpread: .duplicateSpread(try spread(), at: try spreadPlace())
        case .moveSpread: .moveSpread(try spread(), after: try textOrNull("after"))
        case .moveSpreads: .moveSpreads(try texts("spreads"), to: try option("to"))
        case .removeSpread: .removeSpread(try spread())
        case .swapPages: .swapPages(try spread())
        case .clearPage: .clearPage(try spread(), try option("page"))
        case .switchLayout: try switchLayout()

        case .assignSource: .assignSource(try boxSource(), to: try box())
        case .clearBox: .clearBox(try box())
        case .swapContent: .swapContent(try inside("from") { try $0.box() }, try inside("to") { try $0.box() })
        case .dragContent: .dragContent(try inside("from") { try $0.box() }, to: try inside("to") { try $0.dropPlace() })
        case .setCrop:
            .setCrop(try box(), Crop(centerX: try number("centerX"), centerY: try number("centerY"), zoom: try number("zoom")), rotation: try has("rotation") ? whole("rotation") : nil, mirror: try has("mirror") ? flag("mirror") : nil)
        case .turnPhoto: .turnPhoto(try box(), try option("by"))
        case .addSetItems: .addSetItems(try texts("sources"), to: try box(), before: try optionalText("before"))
        case .removeSetItem: .removeSetItem(try text("item"), from: try box())
        case .moveSetItem: .moveSetItem(try text("item"), in: try box(), before: try textOrNull("before"))
        case .placeKept: try placeKept()
        case .discardKept: .discardKept(try kept(), of: try place(withPage: false).sheet)

        case .addSources: try addSources()
        case .replaceSource: .replaceSource(try text("source"), with: try text("with"))
        case .removeSources: .removeSources(try option("kind"), try texts("sources"))
        case .relocateSources: .relocateSources(try list("sources") { try $0.relocated() }, areCopies: try isMarked("copies"))
        case .setPhotoMetadata: .setPhotoMetadata(try text("photo"), try inside("values") { try $0.photoTexts() })
        case .setTextDialect: .setTextDialect(try text("text"), try textOrNull("dialect"))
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
        let hasPhotos = has("sources")
        guard hasPhotos || has("files") else { throw Unread() }
        let photos = try hasPhotos ? list("sources") { try $0.libraryPhoto() } : []
        if hasPhotos && photos.isEmpty { throw Unread() }
        return .addSources(photos, ids: try has("ids") ? texts("ids") : [], files: try has("files") ? list("files") { try $0.importedFile() } : [],
                           passedOver: try has("passedOver") ? inside("passedOver") { try $0.passedOver() } : PassedOver())
    }
    /// What else the library's entry says is not the book's to keep.
    private mutating func libraryPhoto() throws -> LibraryPhoto {
        if has("photos") {
            let photo = try record("photos")
            guard let cloud = photo["cloud"]?.text else { throw Unread() }
            return .photos(cloud: cloud.text, local: photo["local"]?.text?.text, name: photo["name"]?.text?.text)
        }
        let photo = try record("lightroom")
        guard let catalog = photo["catalog"]?.text, let uuid = photo["uuid"]?.text else { throw Unread() }
        return .lightroom(catalog: catalog.text, uuid: uuid.text, name: photo["name"]?.text?.text)
    }
    private mutating func importedFile() throws -> ImportedFile {
        ImportedFile(try option("kind"), id: try text("id").text, path: try text("path").text, isLinked: try isMarked("linked"), title: try optionalText("title")?.text, dialect: try optionalText("dialect")?.text)
    }
    private mutating func passedOver() throws -> PassedOver {
        func count(_ key: ExactString, _ counts: inout OperationReader) throws -> Int {
            guard counts.has(key) else { return 0 }
            // Check the original number before truncating a fractional count.
            return Int(try PassedOver.count.take(counts.number(key)))
        }
        return PassedOver(existing: try count("existing", &self), skipped: try count("skipped", &self), failed: try count("failed", &self))
    }
    private mutating func relocated() throws -> RelocatedSource {
        let provided = try has("provided") ? inside("provided") { try $0.photoTexts() } : []
        // What a library says is a text.
        if provided.contains(where: { $0.text == nil }) { throw Unread() }
        return RelocatedSource(try option("kind"), id: try text("id"), path: try text("path"), provided: provided)
    }
}
