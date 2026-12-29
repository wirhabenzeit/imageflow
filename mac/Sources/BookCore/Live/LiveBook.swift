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
    var texts: Section, files: Section
    private var titleSection: Section
    /// Those of `settingKeys` the book has, in that order.
    private var settings: [Section]
    private static let settingKeys: [ExactString] = ["importMode", "template", "format"]
    /// Keys of a newer version. Those that look like numbers come first in a JavaScript object.
    private let unknownFirst: [Section], unknownLast: [Section]
    private(set) var context: LiveContext

    /// Reads and checks the two files. `id` is for a caller that keeps the book's ID itself: the book then has it from
    /// the start, so that no edit adds one.
    ///
    /// The book's own choice of a format counts, whichever `template` was read for. A book that chose none, or one the
    /// template does not have, gets the one it was read for: that has to be the template's default format.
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
        // From here on in the book's own format.
        let declared = context.template
        spreads = try (project.array("spreads")?.items ?? []).compactMap(\.object).map { try Sheet(spread: Record($0), declared) }
        cover = project.object("cover").map { Sheet(cover: Record($0)) }
        id = project.string("bookId").map(ExactString.init)
        photos = PhotoTable(manifests.photos)
        (titleSection, params, texts, files) = (try section("title"), try section("params"), try section("texts"), try section("files"))
        settings = try Self.settingKeys.map(\.text).filter(project.has).map(section)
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
    /// Whether this is the id of a photo, a text or a file of the book.
    public func lists(_ source: ExactString) -> Bool { photos[source] != nil || texts.value.record?[source] != nil || files.value.record?[source] != nil }
    /// Whether the book lists a source of this exact kind (photos and texts may share an id).
    public func lists(_ source: DroppedSource) -> Bool { source.isPhoto ? photos[source.id] != nil : texts.value.record?[source.id] != nil }
    public var title: ExactString { titleSection.value.text ?? "" }
    /// The print format the book chose (`format`); nil while it has the template's default.
    public var chosenFormat: ExactString? { settings.first { $0.key == "format" }?.value.text }
    /// Whether imports copy into the book or link (`importMode`), where it says so.
    var chosenImportMode: String? { settings.first { $0.key == "importMode" }?.value.text?.text }
    /// The title, the settings and the keys of a newer version: the members of project.json that are a value of their own.
    var fields: [Section] { [titleSection] + settings + unknownFirst + unknownLast }

    mutating func set(title: ExactString) { titleSection = Section("title", .text(title)) }
    /// Saves one of `settingKeys`, or takes it away.
    mutating func set(_ key: ExactString, _ value: Value?) {
        let others = settings.filter { $0.key != key } + (value.map { [Section(key, $0)] } ?? [])
        settings = Self.settingKeys.compactMap { key in others.first { $0.key == key } }
    }
    /// Chooses one of the template's formats: from now on positions, page numbers and the cover are those of this format.
    mutating func choose(format id: String) {
        context = LiveContext(template: context.template, format: id)
        if chosenFormat != ExactString(id) { set("format", .text(ExactString(id))) }
    }
    /// The values of the document-wide parameters.
    public var parameters: Record { params.value.record ?? Record() }
    public func position(of id: ExactString) -> Int? { spreads.firstIndex { $0.id == id } }
    /// A spread, or the cover as the editor shows it.
    public func sheet(_ id: ExactString) -> Sheet? { id == coverID ? context.completed(cover) : position(of: id).map { spreads[$0] } }
    /// The value the book stores for a parameter, of a sheet or of the document; nil where it stores none, as for one that has its default.
    public func value(at address: ParameterAddress) -> Value? {
        guard let id = address.sheet else { return parameters[address.key] }
        return sheet(id)?.record.value(at: address.path)
    }

    /// Whether project.json would be the same.
    func hasSameProject(as other: LiveBook) -> Bool {
        id == other.id && format == other.format && hasSameSettings(as: other) && params.isSame(as: other.params) && texts.isSame(as: other.texts) && files.isSame(as: other.files)
            && (cover === other.cover || cover?.record == other.cover?.record)
            && spreads.count == other.spreads.count && zip(spreads, other.spreads).allSatisfy { $0.isSame(as: $1) }
    }
    private func hasSameSettings(as other: LiveBook) -> Bool {
        func same(_ mine: [Section], _ others: [Section]) -> Bool {
            mine.count == others.count && zip(mine, others).allSatisfy { $0 === $1 || ($0.key == $1.key && $0.value == $1.value) }
        }
        return titleSection.isSame(as: other.titleSection) && same(settings, other.settings) && same(unknownFirst, other.unknownFirst) && same(unknownLast, other.unknownLast)
    }

    /// photos.json
    public func photosFile() -> [UInt8] { photos.file }
    /// project.json, put together from the JSON that sheets and sections keep.
    public func projectFile() -> [UInt8] {
        var members: [[UInt8]] = unknownFirst.map(\.json)
        members.append(Array("\"schemaVersion\": \(format)".utf8))
        members.append(titleSection.json)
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
    /// puts it together. The book's ID and where its sources are do not go back, and sources added since stay listed, but
    /// for those of the step's own `membership`: it added or removed them, so they are listed if they were in this state.
    /// A photo that comes back is listed after those there are now, a text or file where it was.
    public func restored(over now: LiveBook, membership: SourceMembership = SourceMembership()) throws -> LiveBook {
        var book = self
        if let id = now.id { book.id = id }
        book.photos = try photos.restored(over: now.photos, membership: membership.photos)
        if texts !== now.texts {
            let (then, today) = (texts.value.record?.object ?? JObject(), now.texts.value.record?.object ?? JObject())
            let merged = then.shallowCopy()
            for (id, reference) in today.entries { merged[id] = then[id].map { withDialect(of: $0, reference) } ?? reference }
            for id in membership.texts where !then.has(id.text) { merged[id.text] = nil }
            book.texts = section(try BookSchema.parseTexts(merged), like: [texts, now.texts])
        }
        if files !== now.files {
            let then = files.value.record?.object ?? JObject(), merged = then.shallowCopy()
            for (id, reference) in now.files.value.record?.object.entries ?? [] { merged[id] = reference }
            for id in membership.files where !then.has(id.text) { merged[id.text] = nil }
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

/// The photos, texts and files that a step added to the book or took out of it (`membership` of desktop/project-session.ts).
public struct SourceMembership: Equatable, Sendable {
    let photos: [ExactString], texts: [ExactString], files: [ExactString]
    public init() { photos = []; texts = []; files = [] }
    /// Those listed in only one of the two states.
    public init(between a: LiveBook, and b: LiveBook) {
        func changed(_ a: Record?, _ b: Record?) -> [ExactString] {
            let (before, after) = ((a?.entries ?? []).map(\.key), (b?.entries ?? []).map(\.key))
            return Array(Set(before).symmetricDifference(after))
        }
        photos = a.photos === b.photos ? [] : changed(a.photos.record, b.photos.record)
        texts = a.texts === b.texts ? [] : changed(a.texts.value.record, b.texts.value.record)
        files = a.files === b.files ? [] : changed(a.files.value.record, b.files.value.record)
    }
    /// Those that `a` lists and `b` does not.
    public init(removedBetween a: LiveBook, and b: LiveBook) {
        func gone(_ a: Record?, _ b: Record?) -> [ExactString] {
            let left = Set((b?.entries ?? []).map(\.key))
            return (a?.entries ?? []).map(\.key).filter { !left.contains($0) }
        }
        photos = gone(a.photos.record, b.photos.record)
        texts = gone(a.texts.value.record, b.texts.value.record)
        files = gone(a.files.value.record, b.files.value.record)
    }
    init(photos: [ExactString], texts: [ExactString], files: [ExactString]) { self.photos = photos; self.texts = texts; self.files = files }
}

/// `withTextDialect`: where a text is now, in the Markdown dialect it was in then.
func withDialect(of then: JSON, _ now: JSON) -> JSON {
    let dialect = then.object?.string("dialect").flatMap { $0.isEmpty ? nil : JSON.string($0) }
    guard let reference = now.object else { return dialect.map { .record([("path", now), ("dialect", $0)]) } ?? now }
    let rest = reference.shallowCopy()
    rest["dialect"] = dialect
    if dialect == nil, rest["linked"]?.bool != true, rest.count == 1, let path = rest["path"] { return path }
    return .object(rest)
}

/// The template's declarations for the book's format, and what the commands derive from them. All states of a book in one
/// format share it.
struct LiveContext: Sendable {
    let template: Template
    /// The cover layouts the book's format offers; none when it has no exterior cover.
    private let coverLayouts: OrderedMap<Layout>
    /// The cover a book has that saved none.
    let defaultCover: Sheet?

    /// `format`: the one the book names, if any.
    init(template: Template, format: String?) {
        self.template = format.map(template.choosing) ?? template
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
