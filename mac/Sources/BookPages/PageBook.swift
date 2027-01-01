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

/// A book as its pages load it: `RenderProject` and `ProjectSummary` of src/desktop.ts. It never changes; an edit makes another one.
public final class PageBook: Sendable {
    /// Part of the address of its pages.
    public let id: String
    /// What a page draws the book from (`renderData` of desktop/project.ts).
    public let data: Data
    /// What the editor knows of it (`projectSummary`); empty of a book for print or a check.
    public let summary: Data
    public let network: [String]
    public let isForPrint: Bool
    /// For one page that is loaded once: the editor is never given it.
    let isApart: Bool
    /// Which book it is of, and which of its states.
    public let revision: BookRevision, number: Int
    /// The IDs of its sheets, and `project.json` as it is saved, for Swift alone: its pages get `data` and `summary`, whose linked sources are in the form that they read (`BookManifests.forPages`).
    public let sheets: [String], project: Data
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
        (revision, number, sheets, self.project) = (book.revision, content.number, content.sheets, book.project)
        let told = manifests.forPages, statusRecord = Record(JObject(sources.statuses)), project = JSONText.compact(Value(.object(told.project))), texts = Self.text(.record(sources.texts)), statuses = JSONText.compact(.record(statusRecord))
        let origin = origins.render, base = origin + "/render/" + id, network = JSON.list(content.network.map(JSON.string))

        var drawn: [String: PictureSource] = [:], photos: [(String, JSON)] = [], thumbs: [(String, JSON)] = [], keys: [(String, JSON)] = []
        var dates: [(String, JSON)] = [], sizes: [(String, JSON)] = [], provided: [(String, JSON)] = [], marks: [(String, JSON)] = []
        for (photo, entry) in manifests.photos.entries {
            guard let picture = content.pictures[photo], let fact = picture.report.fact.flatMap({ try? JSONParser.parse($0) })?.object else { continue }
            let given = fact.object("provided")
            if let date = Self.date(fact, picture.report.modified) { dates.append((photo, date)) }
            sizes.append((photo, .record(["width", "height"].compactMap { key in fact[key].map { (key, $0) } })))
            if let given { provided.append((photo, .object(given))) }
            if let own = picture.marks.flatMap({ try? JSONParser.parse($0) }) { marks.append((photo, own)) }
            let original = content.originals?[photo]
            guard picture.report.state != .pending, let source = original?.source ?? picture.preview else { continue }
            drawn[photo] = source
            var fields: [(String, JSON)] = [("width", original.map { .number(Double($0.width)) } ?? fact["width"] ?? .null), ("height", original.map { .number(Double($0.height)) } ?? fact["height"] ?? .null)]
            // What the book itself says of it counts, also where that is nothing.
            for key in ["caption", "title", "credit", "altText"] { if let value = entry.object?[key] ?? given?[key] { fields.append((key, value)) } }
            for key in ["captured", "location", "camera"] { if let value = fact[key] { fields.append((key, value)) } }
            let place = origin + "/render/photos/" + scope + "/\(content.epoch)-" + source.key
            fields.append(("src", .string((isForPrint ? base : place) + "/photo/" + photo)))
            photos.append((photo, .record(fields)))
            thumbs.append((photo, .string(place + "/thumb/" + photo)))
            keys.append((photo, .string(source.key)))
        }
        pictures = drawn
        shown = Dictionary(photos.map { ($0, Value($1)) }) { $1 }
        awaited = Set(content.pictures.lazy.filter { $0.value.report.state == .pending }.map(\.key))

        let shownPhotos = Self.text(.record(photos)), files = Self.text(.record(sources.files)), shownTemplate = Self.text(Self.template(content.template, origin: origin, base: base))
        self.sources = Data(statuses)
        self.statuses = statusRecord
        (title, templateID, templateVersion) = (told.project.string("title") ?? "", told.project.object("template")?.string("id") ?? "", told.project.object("template")?.string("version") ?? "")
        data = Self.object([
            ("project", project), ("mode", Self.text(.string(isApart ? "export" : "edit"))), ("without", Self.text(.list(Self.without.map(JSON.string)))), ("network", Self.text(network)),
            ("photos", shownPhotos), ("texts", texts), ("files", files), ("sources", statuses), ("template", shownTemplate),
        ] + (content.fixture.map { [("fixture", [UInt8]($0))] } ?? []))
        guard !isApart else { (summary, contents) = (Data(), Data()); return }
        let index = Self.text(.object(told.photos)), shownDates = Self.text(.record(dates)), shownSizes = Self.text(.record(sizes)), shownSheets = Self.text(.list(content.sheets.map(JSON.string)))
        let shownFacts = Self.text(.record(provided)), shownMarks = Self.text(.record(marks))
        // The sites the template may reach change its pictures (a map draws its tiles or not), so previews drawn before the user trusted the book are not the ones to show after.
        let sites = Self.text(.list(content.network.sorted().map(JSON.string)))
        contents = Data(SHA256.hash(data: Data([project, index, shownDates, shownSizes, texts, shownSheets, shownFacts, shownMarks, sites].joined(separator: [0]))))
        var known: [(String, [UInt8])] = [
            ("id", Self.text(.string(id))), ("folder", Self.text(.string(book.folder.lastPathComponent))), ("viewKey", Self.text(.string(Self.viewKey(book)))), ("project", project),
            ("photoIndex", index), ("photos", Self.text(.record(thumbs))), ("photoRevisions", Self.text(.record(keys))),
            ("photoDates", shownDates), ("photoSizes", shownSizes), ("texts", texts), ("sources", statuses),
            // What its pages draw besides the project. Of two books with the same project and the same of this, one is drawn like the other.
            ("looks", Self.text(.string(BookPageServer.digest(Data([shownPhotos, texts, files, shownTemplate, Self.text(network)].joined(separator: [0])))))),
            ("handle", Self.text(.string(scope))), ("network", Self.text(network)), ("sheets", shownSheets),
            ("history", Self.text(.record([("undo", content.undo), ("redo", content.redo)].compactMap { key, label in label.map { (key, .string($0)) } }))),
            ("followed", Self.text(.record([("revision", .string(book.revision.id)), ("order", .number(Double(content.number)))]))),
        ]
        if !provided.isEmpty { known.append(("photoProvided", shownFacts)) }
        if !marks.isEmpty { known.append(("photoExtra", shownMarks)) }
        if let hash = content.template.hash { known.append(("templateHash", Self.text(.string(hash)))) }
        summary = Self.object(known)
    }

    /// Whether both are drawn with the same code.
    public func hasTemplate(of other: PageBook) -> Bool { template === other.template }

    /// Whether the pages draw this photo, or the placeholder of one without a picture, as those of `other` do.
    public func draws(photo id: String, as other: PageBook) -> Bool {
        guard let now = shown[id], let then = other.shown[id] else { return shown[id] == nil && other.shown[id] == nil && awaited.contains(id) == other.awaited.contains(id) }
        return JSONText.compact(now) == JSONText.compact(then)
    }

    private static func template(_ template: PageTemplate, origin: String, base: String) -> JSON {
        let bundle = template.bundle
        // Named by the template and not by the book: the pages of later books load the same module, styles and pictures.
        let base = (template.hash.map { origin + "/render/" + $0 } ?? base) + "/template/"
        func texts(_ all: [String: String]) -> JSON { .record(all.sorted { $0.key < $1.key }.map { ($0.key, .string($0.value)) }) }
        var fields: [(String, JSON)] = [("script", .string(base + "template.js"))]
        if bundle.files["template.css"] != nil { fields.append(("css", .string(base + "template.css"))) }
        fields.append(("assets", texts(bundle.urls.mapValues { base + $0 })))
        if !bundle.warnings.isEmpty { fields.append(("warnings", .list(bundle.warnings.map(JSON.string)))) }
        fields.append(("fonts", .record(template.fonts.map { font in
            (font.file, .list(font.ranges.map { .list([.number(Double($0.lowerBound)), .number(Double($0.upperBound))]) }))
        })))
        if let hash = template.hash { fields.append(("hash", .string(hash))) }
        fields.append(("pictureScopes", texts(bundle.pictureScopes)))
        return .record(fields)
    }

    /// `photoDate`: when it was taken, else when its file was last changed.
    private static func date(_ fact: JObject, _ modified: Date?) -> JSON? {
        if let captured = fact.object("captured"), let time = captured.string("dateTime") { return .record([("captured", .string(time + (captured.string("offset") ?? "")))]) }
        guard let modified else { return nil }
        return .record([("captured", .string(iso(modified))), ("capturedEstimated", .bool(true))])
    }
    /// As JavaScript's `toISOString`.
    private static func iso(_ date: Date) -> String {
        let all = Int64((date.timeIntervalSince1970 * 1000).rounded()), thousandths = ((all % 1000) + 1000) % 1000
        return Date(timeIntervalSince1970: Double((all - thousandths) / 1000)).formatted(.iso8601).dropLast() + String(format: ".%03dZ", thousandths)
    }
    /// What the editor keeps the view of this book under.
    public static func viewKey(_ book: BookSnapshot) -> String {
        SHA256.hash(data: Data((book.bookID ?? book.folder.path).utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func text(_ value: JSON) -> [UInt8] { JSONText.compact(Value(value)) }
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
