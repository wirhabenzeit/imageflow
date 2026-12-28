import Foundation
import ImageFlowBook
import ImageFlowBookCore

/// Names one request, so that sending it again does nothing twice. Whoever makes the request chooses it: a page or a panel that
/// had no answer in time repeats the request with the same one. For another edit it needs another id: a page that counts from 1 would use its
/// ids again after it was loaded anew.
public struct OperationID: Hashable, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    /// One that nobody has used.
    public init() { text = UUID().uuidString.lowercased() }
}

/// What a page is showing: a render of the book, in `/render/<id>`.
///
/// **Not a `BookRevision`.** That one names a state of the book and changes with each committed edit; edits and follows name it. The
/// service first draws a revision under the revision's own id, but draws it again under another one when a linked picture or a
/// preview arrives, which is no edit. So a render id says nothing about which book an edit was chosen against.
public struct RenderID: Hashable, Sendable {
    public let text: String
    /// nil for a text that the render routes do not take: they want 36 lower-case hexadecimal digits and hyphens.
    public init?(_ text: String) {
        guard text.utf8.count == 36, text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x2D }) else { return nil }
        self.text = text
    }
}

/// An edit somebody asks for: a panel, a menu, the page.
public struct EditRequest: Equatable, Sendable {
    public enum Edit: Equatable, Sendable {
        /// One batch, which is carried out whole or not at all and is one step of Undo.
        case operations([EditOperation])
        /// The whole new Markdown of a text the book has in its folder, by the text's id; one step of Undo. It is no operation of `apply_book_changes`: those do not
        /// reach into texts, and Electron's editor writes the file itself.
        case text(ExactString, contents: ExactString)
        case undo, redo
    }
    /// What to do with an edit that was chosen against an older book than the one it meets. `EditQueue.commit` and the session decide by it.
    public enum StaleRule: Equatable, Sendable {
        /// Refuse it (`EditRefusal.stale`). The rule unless the sender says otherwise.
        case refuse
        /// Carry it out if all it changes is as the sender saw it, and refuse it otherwise. For what the user made on a page: an agent may have changed another sheet
        /// a moment ago, before the page shows it.
        case applyBeside
        /// Carry it out if it is valid in the book as it is now. Only for a command that names all it is about, so that it means the same in any book.
        case apply
        /// Carry it out if this is so in the book as it is now, and refuse it otherwise (`EditRefusal.changed`). For a command that names a place, and means
        /// what the sender saw there.
        case applyIf(Expectation)
        /// Carry it out if the book has no spread by then, and refuse it otherwise: for what starts an empty book, which asked twice would start it twice.
        case applyIfEmpty
    }
    /// What a place in the book has to hold.
    public struct Expectation: Equatable, Sendable {
        /// The spread, or the cover (`coverID`), and which of its pages if it is shown as two.
        public let sheet: ExactString, page: PageSide?
        /// The layout there: what a box or a parameter is, is a matter of the layout.
        public let layout: ExactString
        /// One of its boxes with the photo or text in it, nil for an empty one.
        public let box: Box?
        public struct Box: Equatable, Sendable {
            let id: ExactString, kind: ExactString, source: ExactString?
            public init(_ id: ExactString, photo: ExactString?) { (self.id, kind, source) = (id, "photo", photo) }
            public init(_ id: ExactString, text: ExactString?) { (self.id, kind, source) = (id, "text", text) }
        }
        /// Values the edit replaces: one who typed over a value means the one that was shown.
        public let values: [Held]
        public enum Held: Equatable, Sendable {
            /// A parameter of this sheet and page, or of the document, as the template marks it (`ParameterAddress.init(path:)`), and its value if it has one.
            case parameter(String, Value?)
            /// One of the texts the book saves for a photo (`set_photo_metadata`).
            case photo(ExactString, field: ExactString, Value?)
        }
        public init(sheet: ExactString, page: PageSide? = nil, layout: ExactString, box: Box? = nil, values: [Held] = []) {
            (self.sheet, self.page, self.layout, self.box, self.values) = (sheet, page, layout, box, values)
        }
        /// That the box is as the list of what is set aside showed it.
        public init(_ target: KeptContent.Target, of sheet: ExactString) {
            self.init(sheet: sheet, page: target.page, layout: target.layout, box: target.isPhoto ? Box(target.box, photo: target.holds) : Box(target.box, text: target.holds))
        }
        func isMet(in book: LiveBook) -> Bool {
            guard let sheet = book.sheet(sheet), sheet.isSplit == (page != nil), let state = sheet.state(page), state["definition"]?.text == layout else { return false }
            if let box, state["boxes"]?.record?[box.id]?.record?[box.kind]?.text != box.source { return false }
            return values.allSatisfy { held in
                switch held {
                case .parameter(let path, let value):
                    guard let address = ParameterAddress(path: path, sheet: self.sheet, page: page) else { return false }
                    return book.value(at: address) == value
                case .photo(let id, let field, let value): return book.photos[id].map { $0[field] == value } ?? false
                }
            }
        }
    }

    public let operationID: OperationID
    /// The book the sender saw.
    public let basedOn: BookRevision
    public let edit: Edit
    /// What Undo calls it; nil for the words of the rules. Of no use for Undo and Redo themselves.
    public let label: String?
    public let ifStale: StaleRule
    /// What the rules have to know besides the book: `RulesContext(originals:)` for `replace_source`.
    public let context: RulesContext

    public init(operationID: OperationID = OperationID(), basedOn: BookRevision, edit: Edit, label: String? = nil, ifStale: StaleRule = .refuse,
                context: RulesContext = RulesContext()) {
        (self.operationID, self.basedOn, self.edit) = (operationID, basedOn, edit)
        (self.label, self.ifStale, self.context) = (label, ifStale, context)
    }
}

/// One operation of `apply_book_changes`, or `drag_content`. The rules check its form.
public struct EditOperation: Equatable, Sendable {
    public let fields: Record
    /// As the page sends it.
    public init(_ fields: Record) { self.fields = fields }
    private init(_ name: String, _ fields: [(ExactString, Value)]) {
        var record = Record()
        record.set("op", .text(ExactString(name)))
        for (key, value) in fields { record.set(key, value) }
        self.fields = record
    }

    /// Whether it is about this sheet (`coverID` for the cover), or about something in it.
    public func isAbout(_ sheet: ExactString) -> Bool {
        if sheet == coverID ? fields["cover"] == .bool(true) || fields["scope"]?.text == "cover" : fields["spread"]?.text == sheet { return true }
        return fields["spreads"]?.list?.contains { $0.text == sheet } == true
            || ["from", "to"].contains { fields[$0]?.record.map { EditOperation($0).isAbout(sheet) } == true }
    }

    /// Puts a spread behind another one; nil puts it first.
    public static func moveSpread(_ spread: ExactString, after: ExactString?) -> EditOperation {
        EditOperation("move_spread", [("spread", .text(spread)), ("after", after.map(Value.text) ?? .null)])
    }
    /// Adds a copy of a spread behind it.
    public static func duplicateSpread(_ spread: ExactString) -> EditOperation { EditOperation("duplicate_spread", [("spread", .text(spread))]) }
    /// `to`: "up", "down", "start" or "end".
    public static func moveSpreads(_ spreads: [ExactString], to: String) -> EditOperation {
        EditOperation("move_spreads", [("spreads", .list(spreads.map { .text($0) })), ("to", .text(ExactString(to)))])
    }
    public static func removeSpread(_ spread: ExactString) -> EditOperation { EditOperation("remove_spread", [("spread", .text(spread))]) }
    /// Puts photos of a library on the book's list; one it has already stays as it is.
    public static func addPhotos(_ photos: [LibraryPhoto]) -> EditOperation {
        EditOperation("add_sources", [("kind", .text("photo")), ("sources", .list(photos.map(\.entry)))])
    }
    /// Puts what an import found on the book's lists: photos of a library, then files that are copied into the book or approved already. `existing`, `skipped` and `failed`
    /// are how many files the book had, cannot take and cannot read, for the words of the import.
    /// `ids`: those that the photos of the library get, one for each.
    public static func add(_ files: [ImportedFile], _ photos: [LibraryPhoto] = [], ids: [String]? = nil, existing: Int = 0, skipped: Int = 0, failed: Int = 0) -> EditOperation {
        var counts = Record()
        for (key, count) in [("existing", existing), ("skipped", skipped), ("failed", failed)] as [(ExactString, Int)] where count > 0 { counts.set(key, .number(Double(count))) }
        return EditOperation("add_sources", (photos.isEmpty ? [] : [("sources", .list(photos.map(\.entry)))]) + (ids.map { [("ids", .list($0.map { .text(ExactString($0)) }))] } ?? []) + [("files", .list(files.map(\.entry))), ("passedOver", .record(counts))])
    }
    /// Takes sources of one kind off the book's lists, and out of every place they are in. The files stay, for Undo.
    public static func removeSources(_ kind: SourceListKind, _ ids: [String]) -> EditOperation {
        EditOperation("remove_sources", [("kind", .text(ExactString(kind.rawValue))), ("sources", .list(ids.map { .text(ExactString($0)) }))])
    }
    /// Says where the originals of sources are now. Undo leaves that as it is, so it is a batch by itself.
    public static func relocate(_ sources: [(kind: SourceListKind, id: String, path: String)]) -> EditOperation {
        EditOperation("relocate_sources", [("sources", .list(sources.map { source in
            var entry = Record()
            for (key, value) in [("kind", source.kind.rawValue), ("id", source.id), ("path", source.path)] as [(ExactString, String)] { entry.set(key, .text(ExactString(value))) }
            return .record(entry)
        }))])
    }
    /// Says that sources are copies in the book's folder now, at `path`. `provided`: what their library said of a photo, which the book keeps where it has nothing of its own. New files are
    /// copied into the book from then on, too. Undo leaves it as it is.
    public static func copied(_ sources: [(kind: SourceListKind, id: String, path: String, provided: [String: String])]) -> EditOperation {
        EditOperation("relocate_sources", [("sources", .list(sources.map { source in
            var entry = Record(), provided = Record()
            for (key, value) in [("kind", source.kind.rawValue), ("id", source.id), ("path", source.path)] as [(ExactString, String)] { entry.set(key, .text(ExactString(value))) }
            for (key, value) in source.provided.sorted(by: { $0.key < $1.key }) { provided.set(ExactString(key), .text(ExactString(value))) }
            if !source.provided.isEmpty { entry.set("provided", .record(provided)) }
            return .record(entry)
        })), ("copies", .bool(true))])
    }
    /// What a text is written in: "obsidian", another name that a later version knows, or nil for Markdown.
    public static func setTextDialect(_ text: String, _ dialect: String?) -> EditOperation {
        EditOperation("set_text_dialect", [("text", .text(ExactString(text))), ("dialect", dialect.map { .text(ExactString($0)) } ?? .null)])
    }
    /// Sets fields of a photo ("title", "caption", "credit", "altText"); nil has its library's count again.
    public static func setPhotoMetadata(_ photo: String, _ fields: [(key: String, value: String?)]) -> EditOperation {
        var values = Record()
        for field in fields { values.set(ExactString(field.key), field.value.map { .text(ExactString($0)) } ?? .null) }
        return EditOperation("set_photo_metadata", [("photo", .text(ExactString(photo))), ("values", .record(values))])
    }
    /// Whether files that are imported from now on stay where they are ("link") or are copied into the book ("copy").
    public static func importMode(_ mode: String) -> EditOperation { EditOperation("set_import_mode", [("mode", .text(ExactString(mode)))]) }
    /// Exchanges the two pages of a spread.
    public static func swapPages(_ spread: ExactString) -> EditOperation { EditOperation("swap_pages", [("spread", .text(spread))]) }
    /// Leaves one page of a spread blank. What it held stays in the spread.
    public static func clearPage(_ spread: ExactString, _ page: PageSide) -> EditOperation {
        EditOperation("clear_page", [("spread", .text(spread)), ("page", .text(ExactString(page.rawValue)))])
    }
    /// Chooses one of the template's print formats for the book.
    public static func selectFormat(_ format: ExactString) -> EditOperation { EditOperation("select_format", [("format", .text(format))]) }
    /// Sets a parameter of the document, a spread, a page, the cover (`coverID`), or a box or element of one.
    public static func setParameter(_ address: ParameterAddress, to value: Value) -> EditOperation { EditOperation("set_parameter", fields(of: address) + [("value", value)]) }
    /// Has the template's default count again for a parameter.
    public static func resetParameter(_ address: ParameterAddress) -> EditOperation { EditOperation("reset_parameter", fields(of: address)) }
    private static func fields(of address: ParameterAddress) -> [(ExactString, Value)] {
        let scope: ExactString, owner: ExactString?
        switch address.owner {
        case .layout: (scope, owner) = (address.sheet == nil ? "document" : address.sheet == coverID ? "cover" : "spread", nil)
        case .box(let id): (scope, owner) = ("box", id)
        case .element(let id): (scope, owner) = ("element", id)
        }
        // For its own parameters the cover is the scope.
        let place = scope == "cover" ? [] : self.place(address.sheet, address.page)
        return [("scope", .text(scope))] + place + (owner.map { [("owner", .text($0))] } ?? []) + [("key", .text(address.key))]
    }
    /// Takes the photo or text out of a box, an item out of its photo set, or all items out of a set.
    public static func clearBox(_ box: ExactString, of sheet: ExactString, page: PageSide?) -> EditOperation { EditOperation("clear_box", place(sheet, page) + [("box", .text(box))]) }
    /// Puts a photo into a box, or in the place of an item of a photo set. The crops of the one before go, the settings of the box stay.
    public static func placePhoto(_ photo: ExactString, in box: ExactString, of sheet: ExactString, page: PageSide?) -> EditOperation {
        EditOperation("assign_source", place(sheet, page) + [("box", .text(box)), ("kind", .text("photo")), ("source", .text(photo))])
    }
    /// Carries out what `LiveBook.plan(dropping:on:page:box:)` says.
    public static func place(_ plan: DropPlan, on sheet: ExactString, page: PageSide?) -> [EditOperation] {
        plan.boxes.map { placed in
            EditOperation("assign_source", place(sheet, page) + [("box", .text(placed.box)), ("kind", .text(placed.source.isPhoto ? "photo" : "text")), ("source", .text(placed.source.id))])
        } + (plan.set.map { set in
            // One operation takes 100.
            stride(from: 0, to: plan.photos.count, by: 100).map { start in
                EditOperation("add_set_items", place(sheet, page) + [("box", .text(set)), ("sources", .list(plan.photos[start..<min(start + 100, plan.photos.count)].map(Value.text)))])
            }
        } ?? [])
    }
    /// Moves what a box holds to another one, which gives what it had in return, or to the end of a photo set (`toSet`).
    public static func drag(from box: ExactString, of sheet: ExactString, page: PageSide?, to target: ExactString, isSet: Bool, of other: ExactString, page side: PageSide?) -> EditOperation {
        func address(_ fields: [(ExactString, Value)]) -> Value {
            var record = Record()
            for (key, value) in fields { record.set(key, value) }
            return .record(record)
        }
        return EditOperation("drag_content", [("from", address(place(sheet, page) + [("box", .text(box))])), ("to", address(place(other, side) + [(isSet ? "set" : "box", .text(target))]))])
    }
    /// Gives a spread, one of its pages or the cover (`coverID`) another layout.
    public static func switchLayout(_ sheet: ExactString, page: PageSide? = nil, to definition: ExactString) -> EditOperation {
        EditOperation("switch_layout", place(sheet, page) + [("definition", .text(definition))])
    }
    /// Puts content that a layout change set aside into a box of its sheet (`coverID` for the cover). `swapping`: what the box holds is set aside instead;
    /// otherwise the box has to be empty.
    public static func placeKept(_ item: KeptContent.Item, of sheet: ExactString, in target: KeptContent.Target, swapping: Bool) -> EditOperation {
        var to = Record()
        if let page = target.page { to.set("page", .text(ExactString(page.rawValue))) }
        to.set("box", .text(target.box))
        return EditOperation("place_kept", place(sheet, nil) + [("item", address(of: item)), ("to", .record(to))] + (swapping ? [("swap", .bool(true))] : []))
    }
    /// Takes content that a layout change set aside out of its sheet; the photo or text stays in the book.
    public static func discardKept(_ item: KeptContent.Item, of sheet: ExactString) -> EditOperation {
        EditOperation("discard_kept", place(sheet, nil) + [("item", address(of: item))])
    }
    private static func address(of item: KeptContent.Item) -> Value {
        var fields = Record()
        for (key, value) in [("location", item.location), ("box", item.box), ("source", item.source)] as [(ExactString, ExactString)] { fields.set(key, .text(value)) }
        if let displaced = item.displaced { fields.set("displaced", .number(Double(displaced))) }
        return .record(fields)
    }
    private static func place(_ sheet: ExactString?, _ page: PageSide?) -> [(ExactString, Value)] {
        guard let sheet else { return [] }
        if sheet == coverID { return [("cover", .bool(true))] }
        return [("spread", .text(sheet))] + (page.map { [("page", .text(ExactString($0.rawValue)))] } ?? [])
    }
}

/// Which of the book's lists a source is on.
public enum SourceListKind: String, Sendable { case photo, text, file }

/// A file for the book's lists.
public struct ImportedFile: Equatable, Sendable {
    public let kind: SourceListKind, id: String
    /// In the book's folder, or of one that `isLinked` where it is.
    public let path: String, isLinked: Bool
    /// Of a photo.
    public let title: String?
    /// Of a text, what it is written in besides Markdown.
    public let dialect: String?
    public init(_ kind: SourceListKind, id: String, path: String, isLinked: Bool, title: String? = nil, dialect: String? = nil) {
        (self.kind, self.id, self.path, self.isLinked, self.title, self.dialect) = (kind, id, path, isLinked, title, dialect)
    }
    fileprivate var entry: Value {
        var entry = Record()
        for (key, value) in [("kind", kind.rawValue), ("id", id), ("path", path), ("title", title), ("dialect", dialect)] as [(ExactString, String?)] { if let value { entry.set(key, .text(ExactString(value))) } }
        if isLinked { entry.set("linked", .bool(true)) }
        return .record(entry)
    }
}

/// A photo that is no file, by what names it in its library.
public enum LibraryPhoto: Equatable, Sendable {
    /// `cloud` names it on every Mac of the library, `local` on this one.
    case photos(cloud: String, local: String?, name: String?)
    case lightroom(catalog: String, uuid: String, name: String?)

    fileprivate var entry: Value {
        let library: ExactString, fields: [(ExactString, String?)]
        switch self {
        case .photos(let cloud, let local, let name): (library, fields) = ("photos", [("cloud", cloud), ("local", local), ("name", name)])
        case .lightroom(let catalog, let uuid, let name): (library, fields) = ("lightroom", [("catalog", catalog), ("uuid", uuid), ("name", name)])
        }
        var place = Record(), entry = Record()
        for (key, value) in fields { if let value { place.set(key, .text(ExactString(value))) } }
        entry.set(library, .record(place))
        return .record(entry)
    }
}

extension EditRequest {
    /// The form `SwiftBookRules.apply` takes.
    static func commands(_ operations: [EditOperation], label: String?) -> Data {
        var request = Record()
        request.set("operations", .list(operations.map { .record($0.fields) }))
        if let label { request.set("label", .text(ExactString(label))) }
        return Data(JSONText.compact(.record(request)))
    }
    static func text(_ id: ExactString, contents: ExactString, label: String?) -> Data {
        var request = Record(), text = Record()
        text.set("id", .text(id))
        text.set("contents", .text(contents))
        request.set("text", .record(text))
        if let label { request.set("label", .text(ExactString(label))) }
        return Data(JSONText.compact(.record(request)))
    }
}
