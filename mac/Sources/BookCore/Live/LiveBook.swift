/// An open book: checked once when it is read, then kept in memory.
///
/// It is a value. An edit makes a new book that shares every sheet and section it did not touch with the old one, which
/// is why keeping a hundred states for Undo costs little, and why finding what changed is a comparison of references.
public struct LiveBook: Sendable {
    public internal(set) var spreads: [Sheet]
    /// The cover as it is saved; nil while it is only the one its format brings.
    public internal(set) var cover: Sheet?
    /// The book's own ID (`bookId`), which a book gets with its first change.
    public var id: ExactString?
    public internal(set) var photos: PhotoTable
    var params: Section
    private(set) var texts: Section, files: Section
    private let title: Section
    /// importMode, template and format.
    private let settings: [Section]
    /// Keys of a newer version. Those that look like numbers come first in a JavaScript object.
    private let unknownFirst: [Section], unknownLast: [Section]
    let context: LiveContext

    /// Reads and checks the two files. `id` is for a caller that keeps the book's ID itself: the book then has it from
    /// the start, so that no edit adds one.
    public init(project: [UInt8], photos: [UInt8], template: Template, id: String? = nil) throws {
        let manifests = try BookSchema.load(project: project, photos: photos)
        try self.init(manifests, template: template)
        if let id { self.id = ExactString(id) }
    }
    init(_ manifests: BookManifests, template: Template) throws {
        let project = manifests.project
        func section(_ key: String) throws -> Section {
            guard let value = project[key] else { throw DocumentError("It is missing.", at: ["project.json", key]) }
            return Section(ExactString(key), Value(value))
        }
        context = LiveContext(template: template, format: project.string("format"))
        spreads = try (project.array("spreads")?.items ?? []).compactMap(\.object).map { try Sheet(spread: Record($0), template) }
        cover = project.object("cover").map { Sheet(cover: Record($0)) }
        id = project.string("bookId").map(ExactString.init)
        photos = PhotoTable(manifests.photos)
        (title, params, texts, files) = (try section("title"), try section("params"), try section("texts"), try section("files"))
        settings = try ["importMode", "template", "format"].filter(project.has).map(section)
        let known: Set<ExactString> = ["schemaVersion", "title", "bookId", "importMode", "template", "format", "params", "texts", "files", "cover", "spreads"]
        let unknown = project.keys.filter { !known.contains(ExactString($0)) }
        unknownFirst = try unknown.filter { integerKey($0) != nil }.map(section)
        unknownLast = try unknown.filter { integerKey($0) == nil }.map(section)
    }

    /// `bookFormatOf`
    public var format: Int {
        let traits = spreads.reduce(into: Sheet.Traits()) { $0.formUnion($1.traits) }
        if traits.contains(.sets) { return 7 }
        if texts.value.record?.entries.contains(where: { $0.value.record?["dialect"]?.text?.text.isEmpty == false }) == true { return 6 }
        if traits.contains(.turned) || cover?.traits.contains(.turned) == true { return 5 }
        if photos.namesOtherSources { return 4 }
        if cover != nil { return 3 }
        return traits.contains(.pages) ? 2 : 1
    }
    /// The file in the book that each of its texts is, by the text's ID. A linked text is somewhere else.
    public var textFiles: [ExactString: ExactString] {
        var files: [ExactString: ExactString] = [:]
        for text in texts.value.record?.entries ?? [] {
            if let path = text.value.text { files[text.key] = path } else if let place = text.value.record, place["linked"]?.isTrue != true { files[text.key] = place["path"]?.text }
        }
        return files
    }
    /// The values of the document-wide parameters.
    public var parameters: Record { params.value.record ?? Record() }
    public func position(of id: ExactString) -> Int? { spreads.firstIndex { $0.id == id } }
    /// A spread, or the cover as the editor shows it.
    public func sheet(_ id: ExactString) -> Sheet? { id == coverID ? context.completed(cover) : position(of: id).map { spreads[$0] } }

    /// Whether project.json would be the same.
    func hasSameProject(as other: LiveBook) -> Bool {
        id == other.id && format == other.format && hasSameSettings(as: other) && params.isSame(as: other.params) && texts.isSame(as: other.texts) && files.isSame(as: other.files)
            && (cover === other.cover || cover?.record == other.cover?.record)
            && spreads.count == other.spreads.count && zip(spreads, other.spreads).allSatisfy { $0.isSame(as: $1) }
    }
    /// What no command changes yet. Two states of a book can still differ here: Undo may go back past a change from outside.
    private func hasSameSettings(as other: LiveBook) -> Bool {
        func same(_ mine: [Section], _ others: [Section]) -> Bool {
            mine.count == others.count && zip(mine, others).allSatisfy { $0 === $1 || ($0.key == $1.key && $0.value == $1.value) }
        }
        return title.isSame(as: other.title) && same(settings, other.settings) && same(unknownFirst, other.unknownFirst) && same(unknownLast, other.unknownLast)
    }

    /// photos.json
    public func photosFile() -> [UInt8] { photos.file }
    /// project.json, put together from the JSON that sheets and sections keep.
    public func projectFile() -> [UInt8] {
        var members: [[UInt8]] = unknownFirst.map(\.json)
        members.append(Array("\"schemaVersion\": \(format)".utf8))
        members.append(title.json)
        if let id { members.append(Section("bookId", .text(id)).json) }
        members += settings.map(\.json)
        members += [params.json, texts.json, files.json]
        if let cover {
            var member = Array("\"cover\": ".utf8)
            member += cover.json
            members.append(member)
        }
        let last: [[UInt8]] = unknownLast.map(\.json)

        var out: [UInt8] = []
        var size = 64
        for member in members { size += member.count + 4 }
        for member in last { size += member.count + 4 }
        for sheet in spreads { size += sheet.json.count + 6 }
        out.reserveCapacity(size)
        out.append(UInt8(ascii: "{"))
        for member in members {
            JSONText.newLine(2, to: &out)
            out += member
            out.append(UInt8(ascii: ","))
        }
        JSONText.newLine(2, to: &out)
        out += "\"spreads\": [".utf8
        for (n, sheet) in spreads.enumerated() {
            if n > 0 { out.append(UInt8(ascii: ",")) }
            JSONText.newLine(4, to: &out)
            out += sheet.json
        }
        if !spreads.isEmpty { JSONText.newLine(2, to: &out) }
        out.append(UInt8(ascii: "]"))
        for member in last {
            out.append(UInt8(ascii: ","))
            JSONText.newLine(2, to: &out)
            out += member
        }
        out += "\n}\n".utf8
        return out
    }

    // MARK: Going back

    /// This earlier (or later) state in a book that is at `now`, as `ProjectSession.undo` of desktop/project-session.ts
    /// puts it together. The book's ID and where its sources are do not go back, and sources added since stay listed.
    public func restored(over now: LiveBook) throws -> LiveBook {
        var book = self
        if let id = now.id { book.id = id }
        book.photos = try photos.restored(over: now.photos)
        if texts !== now.texts {
            let (then, today) = (texts.value.record?.object ?? JObject(), now.texts.value.record?.object ?? JObject())
            let merged = then.shallowCopy()
            for (id, reference) in today.entries { merged[id] = then[id].map { withDialect(of: $0, reference) } ?? reference }
            book.texts = section(try BookSchema.parseTexts(merged), like: [texts, now.texts])
        }
        if files !== now.files {
            let merged = files.value.record?.object ?? JObject()
            for (id, reference) in now.files.value.record?.object.entries ?? [] { merged[id] = reference }
            book.files = section(try BookSchema.parseFiles(merged), like: [files, now.files])
        }
        return book
    }
    /// One of the sections there are, if it has this content already.
    private func section(_ value: JObject, like known: [Section]) -> Section {
        let value = Value(.object(value))
        return known.first { $0.value == value } ?? Section(known[0].key, value)
    }
}

/// `withTextDialect`: where a text is now, in the Markdown dialect it was in then.
private func withDialect(of then: JSON, _ now: JSON) -> JSON {
    let dialect = then.object?.string("dialect").flatMap { $0.isEmpty ? nil : JSON.string($0) }
    guard let reference = now.object else { return dialect.map { .record([("path", now), ("dialect", $0)]) } ?? now }
    let rest = reference.shallowCopy()
    rest["dialect"] = dialect
    if dialect == nil, rest["linked"]?.bool != true, rest.count == 1, let path = rest["path"] { return path }
    return .object(rest)
}

/// What stays while a book is open: the template's declarations, and what the commands derive from them.
struct LiveContext: Sendable {
    let template: Template
    /// The cover layouts the book's format offers; none when it has no exterior cover.
    private let coverLayouts: OrderedMap<Layout>
    /// The cover a book has that saved none.
    let defaultCover: Sheet?

    init(template: Template, format: String?) {
        self.template = template
        coverLayouts = template.coverLayouts(chosen: format)
        defaultCover = coverLayouts.keys.first.map(Self.emptyCover)
    }
    static func emptyCover(_ definition: String) -> Sheet {
        Sheet(cover: Record(JObject([("definition", .string(definition)), ("params", .record()), ("boxes", .record()), ("elements", .record())])))
    }
    /// `withDefaultCover`: the cover the editor and the commands see. A book whose format offers one always has one, in
    /// the first layout unless it names another of the format's.
    func completed(_ cover: Sheet?) -> Sheet? {
        guard let defaultCover, let cover else { return cover ?? defaultCover }
        if let definition = cover.record["definition"]?.text, coverLayouts.has(definition.text) { return cover }
        return defaultCover.record["definition"].map { Sheet(cover: cover.record.setting(["definition"], $0)) }
    }
}
