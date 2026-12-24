/// What the tiles of the layout picker are drawn from besides the book and its template: the files, and where they are drawn.
public struct LayoutTileSources: Equatable, Sendable {
    public struct Photo: Equatable, Sendable {
        /// Whether there is a picture of it to draw.
        public var isReadable: Bool
        /// In pixels; nil if not known.
        public var size: (width: Double, height: Double)?
        /// Changes with the picture (`photoRevisions`). Without one, the digest of the file counts.
        public var revision: String?, digest: String?
        /// Whether the file is there (`SourceStatus.state`): "available".
        public var state: String?

        public init(isReadable: Bool, size: (width: Double, height: Double)? = nil, revision: String? = nil, digest: String? = nil, state: String? = nil) {
            self.isReadable = isReadable; self.size = size; self.revision = revision; self.digest = digest; self.state = state
        }
        public static func == (a: Photo, b: Photo) -> Bool {
            a.isReadable == b.isReadable && a.size?.width == b.size?.width && a.size?.height == b.size?.height && a.revision == b.revision && a.digest == b.digest && a.state == b.state
        }
    }
    /// The name of the book's folder.
    public var folder: String
    /// Of this one state of the book. It stands in for the template's hash and the digests of files where they are not known.
    public var drawing: String
    public var templateHash: String?
    /// The sites the pages of this book may reach now (ADR 0006).
    public var network: [String]
    public var photos: [ExactString: Photo]
    /// The Markdown of each text that can be read.
    public var texts: [ExactString: String]
    /// The digests of the files that parameters name.
    public var files: [ExactString: String]

    public init(folder: String, drawing: String, templateHash: String? = nil, network: [String] = [], photos: [ExactString: Photo] = [:],
                texts: [ExactString: String] = [:], files: [ExactString: String] = [:]) {
        self.folder = folder; self.drawing = drawing; self.templateHash = templateHash; self.network = network
        self.photos = photos; self.texts = texts; self.files = files
    }
}

extension LiveBook {
    /// `layoutPreviewKey` (src/layout-preview.ts), the same bytes: two states of a book with the same key have the same
    /// tiles for this sheet. nil for a sheet the book does not have.
    ///
    /// A layout can read what the sheet holds, also in states that do not show, the document's parameters and files, and
    /// the index of the book: the layouts, photos and texts of every sheet, with the photos' metadata and the texts' front matter.
    public func layoutTileKey(for id: ExactString, sources: LayoutTileSources) -> String? {
        guard let sheet = listedSheet(id) else { return nil }
        let template = context.template
        func string(_ text: String?) -> Value { text.map { .text(ExactString($0)) } ?? .null }

        // The sheet may show any of its content in another layout, but the others only what they show now.
        let stored = [sheet.record] + PageSide.allCases.compactMap(sheet.state)
        let shown = spreads.map(\.shownStates)
        let placed = shown.flatMap { $0 }.map(\.state)
        let photoIDs = sorted((stored + placed).flatMap { $0.content("photo") }), textIDs = sorted(stored.flatMap { $0.content("text") })

        let index = zip(spreads, shown).map { spread, states -> Value in
            // The page of each box, the box and what is asked of it.
            func boxes(with content: ExactString, _ fields: [ExactString]) -> Value {
                .list(states.flatMap { page, state in
                    state.boxes.filter { $0.box.holds(content) }.map { id, box in .list([string(page?.rawValue), .text(id)] + fields.map { box[$0] ?? .null }) }
                })
            }
            var footprint = Record()
            footprint.set("span", string(spread.footprint.span.rawValue))
            if let sides = spread.footprint.sides { footprint.set("sides", .list(sides.map { string($0.rawValue) })) }
            let layouts = states.map { page, state -> Value in
                let definition = state["definition"]?.text, layout = definition.flatMap { template.layouts[$0.text] }
                let (declaresAnchors, declaresCredits) = (layout?.declaresAnchors ?? false, layout?.declaresCredits ?? false)
                return .list([string(page?.rawValue), string(definition?.text), string(layout?.span.rawValue),
                              declaresAnchors || declaresCredits ? state["params"] ?? .null : .null,
                              declaresCredits ? .list([state["elements"] ?? .null, state["boxes"] ?? .null]) : .null] + (state["sets"].map { [$0] } ?? []))
            }
            return .list([.text(spread.id), .bool(spread.isSplit), .record(footprint), .list(layouts), boxes(with: "photo", ["photo", "rotation", "mirror"]), boxes(with: "text", ["text"])])
        }
        let photoFacts = photoIDs.map { id -> Value in
            let entry = photos[id], facts = sources.photos[id]
            var size = Record()
            if let known = facts?.size { size.set("width", .number(known.width)); size.set("height", .number(known.height)) }
            return .list([.text(id), .bool(facts?.isReadable ?? false), size.isEmpty ? .null : .record(size)] + ["title", "caption", "credit", "altText"].map { entry?[$0] ?? .null }
                + [string(facts?.revision ?? facts?.digest ?? sources.drawing), string(facts?.state)])
        }
        let headers = sorted(placed.flatMap { $0.content("text") }).map { id in Value.list([.text(id), sources.texts[id].map(Self.frontMatter) ?? .null]) }
        let fileFacts = (files.value.record?.entries ?? []).map { Value.list([.text($0.key), $0.value, string(sources.files[$0.key] ?? sources.drawing)]) }

        let inputs: [Value] = [
            string(sources.folder), string(sources.templateHash ?? sources.drawing), .list(sources.network.map(string)), .record(template.format.declared),
            .record(id == coverID ? sheet.record.setting(["id"], .text(coverID)) : sheet.record), params.value,
            .list(index), .list(photoFacts), .list(textIDs.map { .list([.text($0), string(sources.texts[$0])]) }), .list(headers), .list(fileFacts),
        ]
        return String(decoding: JSONText.compact(.list(inputs)), as: UTF8.self)
    }

    /// The fields of a text's front matter (`splitFrontmatter`); null without one, or with one that cannot be read. One with
    /// YAML that this app does not read stands for itself: the key then differs from TypeScript's, but still follows every change.
    private static func frontMatter(of text: String) -> Value {
        let markdown = Markdown(text)
        if markdown.meta.isOpaque { return .text(ExactString(String(decoding: markdown.header ?? [], as: UTF8.self))) }
        return markdown.meta.record.map { .record(Record($0)) } ?? .null
    }
}

/// `[...new Set(ids)].sort()`
private func sorted(_ ids: [ExactString]) -> [ExactString] { Set(ids).sorted { precedes($0.text, $1.text) } }

private extension Sheet {
    /// `shownLayoutStates`: what the sheet shows, but for blank pages. `page` is nil for a sheet that is not shown as pages.
    var shownStates: [(page: PageSide?, state: Record)] {
        (isSplit ? PageSide.allCases.map(Optional.some) : [nil]).compactMap { page in
            guard let state = state(page), state["definition"]?.text?.text.isEmpty == false else { return nil }
            return (page, state)
        }
    }
}
private extension Record {
    /// The boxes of a state.
    var boxes: [(id: ExactString, box: Record)] { (self["boxes"]?.record?.entries ?? []).compactMap { entry in entry.value.record.map { (entry.key, $0) } } }
    /// Whether a box holds a photo or a text.
    func holds(_ content: ExactString) -> Bool { self[content]?.text?.text.isEmpty == false }
    /// The photos or the texts in the boxes of a state.
    func content(_ kind: ExactString) -> [ExactString] { boxes.compactMap { $0.box.holds(kind) ? $0.box[kind]?.text : nil } }
}
