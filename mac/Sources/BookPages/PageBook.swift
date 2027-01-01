import CryptoKit
import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowPictures
import Synchronization

/// Everything the pages of a book are drawn from, at one moment.
public struct PageContent: Sendable {
    /// An original for print, with its own size, by which it is laid out: the pixels that are printed.
    public struct Original: Sendable {
        public let source: PictureSource, width: Int, height: Int
        public init(_ source: PictureSource, width: Int, height: Int) { (self.source, self.width, self.height) = (source, width, height) }
    }
    public var book: BookSnapshot
    public var pictures: [String: PagePicture]
    /// The linked texts and parameter files, by key.
    public var linked: [String: LinkedDocument]
    public var template: PageTemplate
    /// The sites the template may reach.
    public var network: [String]
    /// The IDs of the sheets, the cover first where there is one.
    public var sheets: [String]
    /// Orders the states of one open book (`FollowerBook.number`).
    public var number: Int
    public var undo: String?, redo: String?
    /// Another one has every picture loaded again, also those that failed.
    public var epoch = 0
    /// For print only: the originals that are here. Any other photo is printed from its preview, and marked.
    public var originals: [String: Original]?
    /// For the Book check only: the page draws as for print, from the previews.
    public var isForCheck = false
    /// Marks a synthetic book for layout fixtures, as JSON (`FixtureMarking` of src/project.ts).
    public var fixture: Data?
    /// What this Mac's sync record says of the photos' own files, by ID: the digests the book was last synced with,
    /// and those of the files this Mac had then.
    public struct Synced: Sendable {
        public var photos: [String: String], local: [String: String]
        public init(photos: [String: String], local: [String: String]) { (self.photos, self.local) = (photos, local) }
    }
    public var synced: Synced?

    public init(book: BookSnapshot, pictures: [String: PagePicture], linked: [String: LinkedDocument], template: PageTemplate, network: [String], sheets: [String], number: Int,
                undo: String? = nil, redo: String? = nil) {
        (self.book, self.pictures, self.linked, self.template, self.network, self.sheets, self.number, self.undo, self.redo) = (book, pictures, linked, template, network, sheets, number, undo, redo)
    }
}

/// A book as its pages load it: `RenderProject` of src/project.ts and `ProjectSummary` of src/book-summary.ts. It never changes; an edit makes another one.
public final class PageBook: Sendable {
    /// Part of the address of its pages.
    public let id: String
    /// What a page draws the book from.
    public let data: Data
    /// What the editor knows of it (`projectSummary`); empty of a book for print or a check.
    public let summary: Data
    public let network: [String]
    public let isForPrint: Bool
    /// For one page that is loaded once: the editor is never given it.
    let isApart: Bool
    /// Which book it is of, and which of its states.
    public let revision: BookRevision, number: Int
    /// The IDs of its sheets.
    public let sheets: [String]
    /// `project.json` as it is saved, for Swift alone: its pages get `data` and `summary`, whose linked sources are in the form that they read (`BookManifests.forPages`).
    private let project: Record
    public let template: PageTemplate
    /// How its photos, texts and files are, as its pages are told: JSON.
    public let sources: Data
    let pictures: [String: PictureSource]
    /// What the pages draw of each photo, and the photos whose picture is on its way.
    private let shown: [String: Value]
    private let awaited: Set<String>
    let folder: URL
    let scope: String
    /// Of what its pages are drawn from, but for how its sources are.
    private let contents: Data
    private let statuses: Record

    /// What names the book itself in the cache of the previews.
    public let title: String, templateID: String, templateVersion: String
    public var folderName: String { folder.lastPathComponent }
    /// The same for two books whose sheets look the same: of all that can change a pixel but the code of the template, without what is only of this moment, such as the addresses of the
    /// photos and the history. Of a book for print or a check it says nothing. Not for the main thread.
    public var contentDigest: String {
        let looks: Set<ExactString> = ["key", "kind", "id", "name", "path", "linked", "state", "digest", "problem"]
        let sources = statuses.entries.map { entry in Value.list([.text(entry.key), .list((entry.value.record?.entries ?? []).filter { looks.contains($0.key) }.flatMap { [.text($0.key), $0.value] })]) }
        return BookPageServer.digest(contents + Data(JSONText.compact(.list(sources))))
    }

    /// What a page is told of a photo's fact besides its size and what its provider says: a template may print it. When the file was last changed and the marks of its library (ADR 0014)
    /// are not among it, so neither changes a preview.
    private static let taken = ["captured", "location", "camera"]
    /// What the pages of this app do without (ADR 0016).
    private static let without = ["picker-components"]

    /// Not for the main thread. `scope` names the open book in the addresses of its photos, which stay the same from edit to edit. Throws what is wrong with the two files.
    /// `origins`: those of the `BookPageServer` that answers for it, where its photos and its template are.
    public init(_ content: PageContent, id: String, scope: String, files: OwnFiles, origins: PageOrigins = .current) throws {
        let isForPrint = content.originals != nil, book = content.book
        let manifests = try BookSchema.load(project: [UInt8](book.project), photos: [UInt8](book.photos))
        let sources = PageSources(manifests, content, files)
        (self.id, self.scope, self.isForPrint, network, template, folder) = (id, scope, isForPrint, content.network, content.template, book.folder)
        isApart = isForPrint || content.isForCheck
        (revision, number, sheets, self.project) = (book.revision, content.number, content.sheets, manifests.project)
        let told = manifests.forPages, statusRecord = Record(sources.statuses), project = JSONText.compact(.record(told.project)), texts = Self.text(.record(sources.texts)), statuses = JSONText.compact(.record(statusRecord))
        let origin = origins.render, base = origin + "/render/" + id, network = Value.list(content.network.map(Value.string))

        var drawn: [String: PictureSource] = [:], photos: [(String, Value)] = [], thumbs: [(String, Value)] = [], keys: [(String, Value)] = []
        var taken: [(String, Value)] = [], sizes: [(String, Value)] = [], provided: [(String, Value)] = []
        for (photo, entry) in manifests.photos.fields {
            guard let picture = content.pictures[photo], let fact = picture.report.fact.flatMap({ try? Value(parsing: $0) })?.record else { continue }
            let given = fact["provided"]?.record
            taken.append((photo, .record(Self.taken.compactMap { key in fact[key].map { (key, $0) } })))
            sizes.append((photo, .record(["width", "height"].compactMap { key in fact[key].map { (key, $0) } })))
            if let given { provided.append((photo, .record(given))) }
            let original = content.originals?[photo]
            guard picture.report.state != .pending, let source = original?.source ?? picture.preview else { continue }
            drawn[photo] = source
            var fields: [(String, Value)] = [("width", original.map { .number(Double($0.width)) } ?? fact["width"] ?? .null), ("height", original.map { .number(Double($0.height)) } ?? fact["height"] ?? .null)]
            // What the book itself says of it counts, also where that is nothing.
            for key in ["caption", "title", "credit", "altText"] { if let value = entry.record?[key] ?? given?[key] { fields.append((key, value)) } }
            for key in Self.taken { if let value = fact[key] { fields.append((key, value)) } }
            let place = origin + "/render/photos/" + scope + "/\(content.epoch)-" + source.key
            fields.append(("src", .string((isForPrint ? base : place) + "/photo/" + photo)))
            photos.append((photo, .record(fields)))
            thumbs.append((photo, .string(place + "/thumb/" + photo)))
            keys.append((photo, .string(source.key)))
        }
        pictures = drawn
        shown = Dictionary(photos) { $1 }
        awaited = Set(content.pictures.lazy.filter { $0.value.report.state == .pending }.map(\.key))

        let shownPhotos = Self.text(.record(photos)), files = Self.text(.record(sources.files)), shownTemplate = Self.text(Self.template(content.template, origin: origin, base: base))
        self.sources = Data(statuses)
        self.statuses = statusRecord
        (title, templateID, templateVersion) = (told.project.string("title") ?? "", told.project["template"]?.record?.string("id") ?? "", told.project["template"]?.record?.string("version") ?? "")
        data = Self.object([
            ("project", project), ("mode", Self.text(.string(isApart ? "export" : "edit"))), ("without", Self.text(.list(Self.without.map(Value.string)))), ("network", Self.text(network)),
            ("photos", shownPhotos), ("texts", texts), ("files", files), ("sources", statuses), ("template", shownTemplate),
        ] + (content.fixture.map { [("fixture", [UInt8]($0))] } ?? []))
        guard !isApart else { (summary, contents) = (Data(), Data()); return }
        let index = Self.text(.record(told.photos)), shownTaken = Self.text(.record(taken)), shownSizes = Self.text(.record(sizes)), shownSheets = Self.text(.list(content.sheets.map(Value.string)))
        let shownFacts = Self.text(.record(provided))
        // The sites the template may reach change its pictures (a map draws its tiles or not), so previews drawn before the user trusted the book are not the ones to show after.
        let sites = Self.text(.list(content.network.sorted().map(Value.string)))
        contents = Data(SHA256.hash(data: Data([project, index, shownTaken, shownSizes, texts, shownSheets, shownFacts, sites].joined(separator: [0]))))
        var known: [(String, [UInt8])] = [
            ("id", Self.text(.string(id))), ("folder", Self.text(.string(book.folder.lastPathComponent))), ("viewKey", Self.text(.string(Self.viewKey(book)))), ("project", project),
            ("photoIndex", index), ("photos", Self.text(.record(thumbs))), ("photoRevisions", Self.text(.record(keys))),
            ("photoSizes", shownSizes), ("texts", texts), ("sources", statuses),
            // What its pages draw besides the project. Of two books with the same project and the same of this, one is drawn like the other.
            ("looks", Self.text(.string(BookPageServer.digest(Data([shownPhotos, texts, files, shownTemplate, Self.text(network)].joined(separator: [0])))))),
            ("network", Self.text(network)),
            ("history", Self.text(.record([("undo", content.undo), ("redo", content.redo)].compactMap { key, label in label.map { (key, .string($0)) } }))),
            ("followed", Self.text(.record([("revision", .string(book.revision.id)), ("order", .number(Double(content.number)))]))),
        ]
        if !provided.isEmpty { known.append(("photoProvided", shownFacts)) }
        if let hash = content.template.hash { known.append(("templateHash", Self.text(.string(hash)))) }
        summary = Self.object(known)
    }

    /// Whether both are drawn with the same code.
    public func hasTemplate(of other: PageBook) -> Bool { template === other.template }
    /// The sheets whose own settings name one of these photos, texts or files; nil, which is all of them, if the book names one elsewhere. Not for the main thread.
    public func sheets(naming ids: Set<String>) -> Set<String>? {
        func names(_ value: Value) -> Bool {
            switch value {
            case .text(let text): return ids.contains { text.text == $0 || text.text.hasSuffix(":" + $0) }
            case .list(let list): return list.contains(where: names)
            case .record(let record): return record.entries.contains { ids.contains($0.key.text) || names($0.value) }
            case .null, .bool, .number: return false
            }
        }
        var found: Set<String> = []
        for entry in project.entries {
            switch entry.key {
            case "spreads":
                guard case .list(let spreads) = entry.value else { continue }
                for spread in spreads { if let id = spread.record?["id"]?.text, names(spread) { found.insert(id.text) } }
            case "cover": if names(entry.value) { found.insert(".cover") }
            default: if ids.contains(entry.key.text) || names(entry.value) { return nil }
            }
        }
        return found
    }

    /// Whether the pages draw this photo, or the placeholder of one without a picture, as those of `other` do.
    public func draws(photo id: String, as other: PageBook) -> Bool {
        guard let now = shown[id], let then = other.shown[id] else { return shown[id] == nil && other.shown[id] == nil && awaited.contains(id) == other.awaited.contains(id) }
        return JSONText.compact(now) == JSONText.compact(then)
    }

    private static func template(_ template: PageTemplate, origin: String, base: String) -> Value {
        let bundle = template.bundle
        // Named by the template and not by the book: the pages of later books load the same module, styles and pictures.
        let base = (template.hash.map { origin + "/render/" + $0 } ?? base) + "/template/"
        func texts(_ all: [String: String]) -> Value { .record(all.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) }) }
        var fields: [(String, Value)] = [("script", .string(base + "template.js"))]
        if bundle.files["template.css"] != nil { fields.append(("css", .string(base + "template.css"))) }
        fields.append(("assets", texts(bundle.urls.mapValues { base + $0 })))
        if !bundle.warnings.isEmpty { fields.append(("warnings", .list(bundle.warnings.map(Value.string)))) }
        fields.append(("fonts", .record(template.fonts.map { font in
            (font.file, .list(font.ranges.map { .list([.number(Double($0.lowerBound)), .number(Double($0.upperBound))]) }))
        })))
        if let hash = template.hash { fields.append(("hash", .string(hash))) }
        fields.append(("pictureScopes", texts(bundle.pictureScopes)))
        return .record(fields)
    }

    /// What the editor keeps the view of this book under.
    public static func viewKey(_ book: BookSnapshot) -> String {
        SHA256.hash(data: Data((book.bookID ?? book.folder.path).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func text(_ value: Value) -> [UInt8] { JSONText.compact(value) }
    private static func object(_ fields: [(String, [UInt8])]) -> Data {
        var out = Data("{".utf8)
        for (at, (key, value)) in fields.enumerated() { out.append(contentsOf: "\(at > 0 ? "," : "")\"\(key)\":".utf8); out.append(contentsOf: value) }
        out.append(UInt8(ascii: "}"))
        return out
    }
}

/// The parameter files in the folders of books, which the session keeps no contents of: read when they are others.
public final class OwnFiles: Sendable {
    private let known = Mutex<[URL: (stamp: FileStamp, contents: Data)]>([:])
    public init() {}
    func contents(of file: URL, _ stamp: FileStamp) -> Data? {
        let before: (stamp: FileStamp, contents: Data)? = known.withLock { $0[file] }
        if let before, before.stamp == stamp { return before.contents }
        guard let contents = try? Data(contentsOf: file) else { return nil }
        known.withLock { $0[file] = (stamp, contents) }
        return contents
    }
}
