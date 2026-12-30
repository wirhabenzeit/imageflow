import Foundation
import ImageFlowAgents
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowLocations
import ImageFlowPictures

/// A photo of a book as the app knows it, besides what the book says of it.
public struct AgentPicture: Sendable {
    /// Its entry of `assets-meta.json`.
    public let fact: Data?
    /// The file, or the preview that stands in for it, and a small picture of up to 240 pixels.
    public let file: URL?, thumbnail: URL?
    /// Why it cannot be had now.
    public let problem: String?
    public init(fact: Data?, file: URL?, thumbnail: URL?, problem: String?) { (self.fact, self.file, self.thumbnail, self.problem) = (fact, file, thumbnail, problem) }
}

/// `inspect_book`, but for elements: the part of desktop/authoring-service.ts that looks at the saved book and its declarations.
struct BookInspector: Sendable {
    let asked: InspectBookArguments, reading: BookReading, pictures: [String: AgentPicture], locations: SourceLocations
    private var inspection: BookInspection { reading.inspection }

    func result() throws -> InspectBookResult {
        let number = { (count: Int) in AgentValue(.number(Double(count))) }
        var result = InspectBookResult(project: asked.project, revision: reading.revision, diagnostics: reading.findings, checks: reading.checks, templateIdentity: reading.identity)
        var more: [(String, AgentValue)] = [("title", AgentValue(.text(inspection.title)))]
        if let format = inspection.format { more.append(("format", AgentValue(.text(format)))) }
        if let pages = inspection.pageCount { more.append(("pages", number(pages))) }

        let cover = asked.view == .summary || asked.view == .cover ? inspection.coverSummary(artwork: asked.view == .cover) : nil
        if asked.view == .cover, cover == nil { throw AgentFailure("COVER_UNAVAILABLE", "The active format has no exterior cover.") }
        result.cover = cover.map { AgentMap($0) }

        let offset = asked.offset, limit = asked.limit ?? asked.photos?.count ?? 30
        /// `total`: how many there are; `items`: the records of a range of them.
        func list(_ total: Int, _ items: (Range<Int>) -> [Record]) {
            result.total = Double(total)
            guard asked.view != .summary else { return }
            let end = min(total, offset + limit)
            result.items = items(min(offset, end)..<end).map { AgentMap($0) }
            result.nextOffset = offset + limit < total ? .value(Double(offset + limit)) : .null
            more.append(("offset", number(offset)))
        }
        switch asked.view {
        case .cover:
            let covers = inspection.coverRecord.map { [$0] } ?? []
            list(covers.count) { Array(covers[$0]) }
        case .sources:
            let (records, counts) = try sources()
            list(records.count) { Array(records[$0]) }
            more.append(("counts", AgentValue(.record(counts))))
            if let sheet = asked.sheet { result.image = try image(sheet, of: Array(records.dropFirst(offset).prefix(limit))) }
        default:
            let ids = inspection.spreadIDs
            let chosen = try asked.spread.map { [try Self.index(of: $0, in: ids)] } ?? Array(ids.indices)
            list(chosen.count) { range in chosen[range].map { inspection.spread(at: $0, declarations: asked.view == .parameters) } }
        }
        if asked.view == .parameters { more.append(("document", AgentValue(.record(inspection.document)))) }
        more.append(("history", try AgentValue(encoding: AgentHistory(undo: reading.history.undo, redo: reading.history.redo))))
        result.more = AgentMap(more)
        return result
    }

    /// `spreadByPrefix` of src/preview.ts: an ID, or how only one begins.
    private static func index(of id: String, in ids: [String]) throws -> Int {
        let known = ids.map(ExactString.init)
        if let index = known.firstIndex(of: ExactString(id)) { return index }
        let matches = id.utf16.count >= 6 ? ids.indices.filter { ids[$0].utf8.starts(with: id.utf8) } : []
        if matches.count == 1 { return matches[0] }
        let several = "Several spreads start with \(id): \(matches.prefix(5).map { ids[$0] }.joined(separator: ", "))."
        throw AgentFailure("SPREAD_NOT_FOUND", matches.isEmpty ? "Spread \(id) does not exist in this book. List spreads with inspect_book view spreads." : several)
    }

    // MARK: Sources

    /// Those asked for, and how many there are of each kind.
    private func sources() throws -> (records: [Record], counts: Record) {
        var records = inspection.sources { pictures[$0.text].map { Self.facts($0) } }
        // Where the linked ones are is no part of the book.
        let places = placesOfLinked()
        records = records.map { record in
            guard let id = Self.text(record, "id"), let place = places[(Self.text(record, "kind") ?? "") + ":" + id] else { return record }
            var record = record
            record.set("location", .record(place))
            return record
        }
        var counts = Record()
        for kind in InspectBookArguments.Kind.allCases { counts.set(ExactString(kind.rawValue), .number(Double(records.filter { Self.text($0, "kind") == kind.rawValue }.count))) }
        let isChoice = asked.photos != nil || asked.unplaced || asked.captured != nil || asked.sheet != nil
        if let kind = isChoice ? .photo : asked.kind { records = records.filter { Self.text($0, "kind") == kind.rawValue } }
        return (isChoice ? try chosen(from: records) : records, counts)
    }
    /// `location` of the linked sources that this Mac knows a place for, by kind and ID.
    private func placesOfLinked() -> [String: Record] {
        var places: [String: Record] = [:]
        for source in FileSource.all(project: reading.book.project, photos: reading.book.photos, locations) where source.isLinked && !source.isUnlocated {
            let file = try? source.original(in: reading.book.folder, locations)
            let state = file != nil ? "available" : FileManager.default.fileExists(atPath: source.path) ? "not-allowed" : "missing"
            let kind = switch source.kind { case .photo: "photo"; case .markdown: "text"; case .file: "file" }
            places[kind + ":" + source.id] = Record(["path": .text(ExactString(file?.path ?? source.path)), "state": .text(ExactString(state))])
        }
        return places
    }
    private static func text(_ record: Record, _ key: ExactString) -> String? { record[key]?.text?.text }
    private static func capturedAt(_ photo: Record) -> String? { photo["captured"]?.record?["dateTime"]?.text?.text }

    /// `captureOf`, `pixelsOf` and `offsetGuessOf`.
    private static func facts(_ picture: AgentPicture) -> Record {
        guard let fact = picture.fact.flatMap({ try? JSONParser.parse($0) }).flatMap({ Value($0).record }) else { return Record() }
        func known(_ key: ExactString) -> Value? { fact[key].flatMap { $0 == .null ? nil : $0 } }
        var facts = Record(["captured": known("captured"), "location": known("location"), "camera": known("camera")])
        if let size = size(fact) {
            facts.set("width", .number(size.width))
            facts.set("height", .number(size.height))
        }
        if fact["extra"]?.record?["offsetGuessed"]?.isTrue == true { facts.set("capturedOffsetGuessed", .bool(true)) }
        return facts
    }
    private static func size(_ photo: Record) -> CGSize? {
        guard case .number(let width)? = photo["width"], case .number(let height)? = photo["height"], width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// `chosenPhotos`: those named, in that order, or else by capture time, those without one last.
    private func chosen(from photos: [Record]) throws -> [Record] {
        var chosen: [Record] = []
        if let named = asked.photos {
            let byID = Dictionary(photos.map { (ExactString(Self.text($0, "id") ?? ""), $0) }, uniquingKeysWith: { first, _ in first })
            var seen: Set<ExactString> = []
            for id in named where seen.insert(ExactString(id)).inserted {
                guard let photo = byID[ExactString(id)] else {
                    let likely = closestIDs(to: id, among: photos.compactMap { Self.text($0, "id") }, limit: 3)
                    let hint = likely.isEmpty ? " List them with inspect_book view sources." : " Did you mean \(likely.joined(separator: ", "))?"
                    throw AgentFailure("SOURCE_NOT_FOUND", "The book has no photo \(id)." + hint)
                }
                chosen.append(photo)
            }
        } else {
            chosen = photos.sorted { a, b in
                let (x, y) = (Self.capturedAt(a) ?? "~", Self.capturedAt(b) ?? "~")
                if x.utf16.elementsEqual(y.utf16) { return (Self.text(a, "id") ?? "").utf16.lexicographicallyPrecedes((Self.text(b, "id") ?? "").utf16) }
                return x.utf16.lexicographicallyPrecedes(y.utf16)
            }
        }
        return chosen.filter { photo in
            (!asked.unplaced || photo["usage"]?.list?.isEmpty != false) && (asked.captured.map { Self.isWithin($0, Self.capturedAt(photo)) } ?? true)
        }
    }
    /// `capturedWithin` of src/photo-sheet.ts. The texts are dates: ASCII.
    private static func isWithin(_ range: InspectBookArguments.Captured, _ time: String?) -> Bool {
        guard let time else { return false }
        return (range.from.map { time >= $0 } ?? true) && (range.to.map { time.prefix($0.count) <= $0 } ?? true)
    }

    /// The photos of the list in one image; nil when it is empty.
    private func image(_ sheet: InspectBookArguments.Sheet, of photos: [Record]) throws -> InspectBookResult.Image? {
        guard !photos.isEmpty else { return nil }
        return try PhotoSheet(photos.map { photo in
            let id = Self.text(photo, "id") ?? "", picture = pictures[id]
            return .init(id: id, captured: Self.capturedAt(photo), size: Self.size(photo), file: picture?.file, thumbnail: picture?.thumbnail, problem: picture?.problem)
        }, sheet).image()
    }
}
