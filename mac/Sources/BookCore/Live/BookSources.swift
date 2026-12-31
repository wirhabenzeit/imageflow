/// What becomes of a file that is imported: the book gets a copy of it, or follows it where it is.
public enum ImportMode: String, Sendable { case copy, link }

/// The photos, texts and parameter files of a book and where it uses them, for the panel that lists them all (after
/// src/asset-usage.ts and src/editing.ts). What their files are like is not known here.
public struct BookSources: Equatable, Sendable {
    /// A sheet that uses a source.
    public struct Place: Equatable, Sendable {
        /// As the window counts the sheets, the cover being the first; nil for the settings of the whole book.
        public let sheet: Int?
        /// "3", "4–5", "Cover" or "Book settings".
        let pages: String
        /// What the template calls the layout there; nil where that is not known.
        public let layout: String?
        /// "Page 3", "Pages 4–5"
        public var label: String { BookSources.isNumber(pages) ? (pages.contains("–") ? "Pages " : "Page ") + pages : pages }
        fileprivate var isCover: Bool { pages == "Cover" }
    }
    public struct Use: Equatable, Sendable {
        public fileprivate(set) var places: [Place] = []
        /// Sheets that keep it and show it nowhere: content that a layout change set aside.
        public fileprivate(set) var aside: [Place] = []
        public var isUnused: Bool { places.isEmpty && aside.isEmpty }
        /// "Page 3", "Pages 2, 5, Cover", "Not placed · set aside on page 39"
        public var label: String {
            if places.isEmpty {
                return "Not placed" + (aside.isEmpty ? "" : " · set aside on " + aside.map { $0.isCover ? "the cover" : $0.label.lowercasedFirst }.joined(separator: ", "))
            }
            let numbered = places.filter { BookSources.isNumber($0.pages) }, named = places.filter { !BookSources.isNumber($0.pages) }
            let pages = numbered.count == 1 ? [numbered[0].label] : numbered.isEmpty ? [] : ["Pages " + numbered.map(\.pages).joined(separator: ", ")]
            return (pages + named.map(\.pages)).joined(separator: ", ")
        }
    }
    public struct Photo: Equatable, Sendable {
        public let id: String
        /// Nil for a source this version does not know.
        public let provider: SourceProvider?
        /// Of a file in the book: where it is in the book's folder.
        public let path: String?
        /// The one the book gave it, which may be empty; nil where its library's counts.
        public let title: String?
        /// The name of its file, as far as that is known.
        public let fileName: String
        /// What the book itself says of it, in place of its library: "title", "caption", "credit" and "altText", where it has them.
        public let own: [String: String]
        public let use: Use
    }
    public struct Document: Equatable, Sendable {
        public let id: String
        /// Where it is in the book's folder; nil for one that is linked.
        public let path: String?
        public var isLinked: Bool { path == nil }
        /// The name of its file, as far as that is known.
        public let fileName: String
        /// What a text is written in besides Markdown.
        public let dialect: String?
        public let use: Use
    }
    /// In the order they were added.
    public let photos: [Photo], texts: [Document], files: [Document]
    /// The extensions that the template's parameters accept.
    public let fileTypes: [String]
    public let bookID: String, importMode: ImportMode
    /// The pixels per inch at which the template would have photos printed.
    public let resolution: Double?

    fileprivate static func isNumber(_ pages: String) -> Bool { pages.utf8.first.map { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) } ?? false }

    /// `readableFileName`: the name without the ID that ImageFlow stores a copy under.
    static func readable(_ path: String) -> String {
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path, bytes = Array(name.utf8)
        guard bytes.count > 16, ["ph-", "tx-", "fl-"].contains(where: name.begins) else { return name }
        let id = bytes[3..<15]
        guard bytes[15] == UInt8(ascii: "-"), id.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) || $0 == 0x2D }) else { return name }
        return String(decoding: bytes[16...], as: UTF8.self)
    }
}

private extension String { var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() } }

extension LiveBook {
    /// The book as its files say, for a template that cannot be read: the layouts are not known then, nor the page numbers.
    public static func withoutTemplate(project: [UInt8], photos: [UInt8]) throws -> LiveBook {
        try LiveBook(project: project, photos: photos, template: Template(.record([("format", .record([("structure", .record())]))])))
    }

    /// `knowsLayouts`: false for a book `withoutTemplate`. All that is kept then counts as shown, and the spreads are numbered.
    public func sources(knowsLayouts: Bool = true) -> BookSources {
        let template = context.template, hasCover = sheet(coverID) != nil, first = hasCover ? 1 : 0
        let numbers = template.format.pageNumbers(spreads)
        var uses: [BookSources.Kind: [ExactString: BookSources.Use]] = [:]
        func add(_ kind: BookSources.Kind, _ id: ExactString, _ place: BookSources.Place, isAside: Bool = false) {
            var use = uses[kind]?[id] ?? .init()
            if isAside { if !(use.places + use.aside).contains(where: { $0.sheet == place.sheet }) { use.aside.append(place) } }
            else if !use.places.contains(where: { $0.sheet == place.sheet }) {
                use.places.append(place)
                use.aside.removeAll { $0.sheet == place.sheet }
            }
            uses[kind, default: [:]][id] = use
        }
        /// Any text that is the ID of a source counts as that source, whatever the parameter is for.
        func add(parameters: Record?, _ place: BookSources.Place) {
            func find(_ value: Value) {
                guard let id = value.text else { return }
                if photos[id] != nil { add(.photo, id, place) }
                if texts.value.record?[id] != nil { add(.text, id, place) }
                if files.value.record?[id] != nil { add(.file, id, place) }
            }
            for entry in parameters?.entries ?? [] {
                find(entry.value)
                for item in (entry.value.list ?? []).compactMap(\.record) { for field in item.entries where field.key != "id" { find(field.value) } }
            }
        }

        var stored: [(sheet: Sheet, place: BookSources.Place)] = spreads.enumerated().map { index, spread in
            (spread, .init(sheet: index + first, pages: knowsLayouts ? numbers[index].map(String.init).joined(separator: "–") : "Spread \(index + 1)", layout: knowsLayouts ? template.name(of: spread) : nil))
        }
        if let cover {
            let layout = cover.record["definition"]?.text.flatMap { template.coverLayouts(fitting: template.formatID)[$0.text]?.label }
            stored.append((cover, .init(sheet: hasCover ? 0 : nil, pages: "Cover", layout: layout)))
        }
        // Those in a parameter come after those in a box, as in the Electron app.
        var parameters: [(JObject, BookSources.Place)] = []
        for (sheet, place) in stored {
            // Most sheets of a large book hold few boxes: a copy of each is cheap.
            let copy = sheet.record.object, coverLayout = sheet.id == coverID ? template.coverLayouts(fitting: template.formatID)[copy.string("definition") ?? ""] : nil
            for (location, box, state) in storedBoxes(copy) {
                if let content = Content(of: state), let id = state.string(content.key) {
                    let isShown = !knowsLayouts || (sheet.id == coverID ? coverLayout?.boxes.has(box) ?? true : template.shows(box, state, at: location, in: copy))
                    add(content == .photo ? .photo : .text, ExactString(id), place, isAside: !isShown)
                }
            }
            parameters += CommandRun.parameters(of: copy).map { ($0, place) }
        }
        add(parameters: self.parameters, .init(sheet: nil, pages: "Book settings", layout: nil))
        for (values, place) in parameters { add(parameters: Record(values), place) }

        func documents(_ section: Section, _ kind: BookSources.Kind) -> [BookSources.Document] {
            (section.value.record?.entries ?? []).compactMap { entry in
                let own = entry.value.record
                let path = entry.value.text ?? own?["path"]?.text, linked = own?["linked"]?.record
                guard path != nil || linked != nil else { return nil }
                let name = path.map { BookSources.readable($0.text) } ?? SourceLocator.name(linked?.object["name"]) ?? entry.key.text
                return .init(id: entry.key.text, path: path?.text, fileName: name, dialect: own?["dialect"]?.text?.text, use: uses[kind]?[entry.key] ?? .init())
            }
        }
        return BookSources(
            photos: photos.record.entries.map { entry in
                let own = entry.value.record?.object ?? JObject(), locator = SourceLocator(own)
                return .init(id: entry.key.text, provider: locator?.provider, path: locator?.path, title: own.has("title") ? own.string("title") ?? "" : nil,
                             fileName: locator?.name ?? entry.key.text,
                             own: Dictionary(uniqueKeysWithValues: ["title", "caption", "credit", "altText"].compactMap { key in own.string(key).map { (key, $0) } }), use: uses[.photo]?[entry.key] ?? .init())
            },
            texts: documents(texts, .text), files: documents(files, .file), fileTypes: template.fileTypes,
            bookID: id?.text ?? title.text, importMode: chosenImportMode.flatMap(ImportMode.init) ?? .copy, resolution: template.format.output?.resolution?.target)
    }
}

extension BookSources { fileprivate enum Kind { case photo, text, file } }

extension SourceLocator {
    var provider: SourceProvider {
        switch self { case .package: .package; case .linked: .linked; case .lightroom: .lightroom; case .photos: .photos }
    }
    var path: String? {
        if case .package(let path) = self { return path }
        return nil
    }
    /// What it offers as a name; nil if that is only the photo's ID.
    var name: String? {
        switch self {
        case .package(let path): return BookSources.readable(path)
        case .linked(let members): return Self.name(members["name"]).map(BookSources.readable)
        case .lightroom(_, _, let name), .photos(_, let name): return name
        }
    }
}

extension Template {
    /// Whether a box that holds something is on the page: the opposite of `isKeptOutside`.
    func shows(_ box: String, _ content: JObject, at location: StateLocation, in spread: JObject) -> Bool {
        let isSplit = spread["split"]?.bool == true
        // What was replaced is set aside under the box it was in, which can hold something else now.
        guard isSplit == (location != .spread), let state = location.state(in: spread), state.object("boxes")?.object(box) === content else { return false }
        let layout = state.string("definition").flatMap { layouts[$0] }
        guard let declared = PhotoSets(of: state).declaration(of: box, in: layout) else { return false }
        return declared.kind == Content(of: content)?.boxKind
    }
    /// `fileExtensions`: what the file parameters accept, each once.
    var fileTypes: [String] {
        let all = layouts.entries.map(\.value) + coverLayouts.entries.map(\.value)
        let groups = [parameters] + all.flatMap { [$0.parameters] + $0.boxes.entries.map(\.value.parameters) + $0.elements.entries.map(\.value.parameters) }
        var types: [String] = []
        func add(_ parameters: OrderedMap<Parameter>) {
            for (_, parameter) in parameters.entries {
                switch parameter.kind {
                case .file(let accepts): for type in accepts where !types.contains(type) { types.append(type) }
                case .list(let item, _, _): add(item)
                default: continue
                }
            }
        }
        for group in groups { add(group) }
        return types
    }
}
