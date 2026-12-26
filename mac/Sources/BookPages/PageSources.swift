import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowPictures

/// How the photos, texts and parameter files of a book are, as its pages are told (`sources`, `texts` and `files` of desktop/project.ts).
struct PageSources {
    private(set) var statuses: [(String, JSON)] = [], texts: [(String, JSON)] = [], files: [(String, JSON)] = []

    init(_ manifests: BookManifests, _ content: PageContent, _ own: OwnFiles) {
        for source in SourceEntry.all(of: manifests) {
            if source.kind == .photo {
                statuses.append((source.key, .record(source.fields + Self.photo(source, content))))
            } else {
                add(source, content, own)
            }
        }
    }

    private static func photo(_ source: SourceEntry, _ content: PageContent) -> [(String, JSON)] {
        guard let picture = content.pictures[source.id] else { return failed(.unreadable, "The app has not said yet how this photo is.", source) + [("cached", .bool(false))] }
        let report = picture.report, digest: [(String, JSON)] = picture.digest.map { [("digest", .string($0))] } ?? []
        switch report.state {
        case .available:
            // Print marks what it has only a preview of.
            let isPreview = content.originals.map { $0[source.id] == nil } ?? false
            return [("state", .string("available"))] + (isPreview ? [("previewOnly", .bool(true))] : report.isOutOfDate && content.originals == nil ? [("outOfDate", .bool(true))] : []) + digest
        case .pending:
            return [("state", .string("unreadable")), ("pending", .bool(true)), ("problem", .string("The preview is still loading.")), ("repairs", .list())]
        default:
            let isDrawn = picture.preview != nil, away = isDrawn ? away(source, report.state, picture.digest, content.synced) : nil
            // `awayProblem` (src/away-originals.ts)
            let problem = away == "other-mac" ? "Original on another Mac" : away == "not-downloaded" ? "Original not downloaded yet" : report.problem ?? "Original unavailable."
            return failed(report.state, problem, source) + [("cached", .bool(isDrawn))] + (away.map { [("away", .string($0))] } ?? [])
        }
    }
    /// `awayOriginal`: why it is no fault that the original is not here; nil when it is one.
    private static func away(_ source: SourceEntry, _ state: PictureReport.State, _ digest: String?, _ synced: PageContent.Synced?) -> String? {
        switch source.provider {
        // One the sync record names that this Mac never had in that version. One it had, and that is gone, went missing here.
        case "package":
            guard state == .missing, let named = synced?.photos[source.id], synced?.local[source.id] == nil, digest != named else { return nil }
            return "not-downloaded"
        // The place that a synced book gives a photo it cannot find on this Mac (src/source-locator.ts).
        case "linked": return state == .unapproved && source.path?.hasPrefix("/imageflow-unlocated/") == true ? "other-mac" : nil
        case "lightroom": return state == .offline ? "catalog" : nil
        case "photos": return [.offline, .missing, .denied].contains(state) ? "photos" : nil
        default: return nil
        }
    }
    /// With what the user can do about it.
    private static func failed(_ state: PictureReport.State, _ problem: String, _ source: SourceEntry) -> [(String, JSON)] {
        let repairs: [String]
        switch source.provider {
        case "lightroom": repairs = state == .offline ? ["launch"] : []
        case "photos": repairs = state == .denied ? ["allow"] : []
        default: repairs = state == .offline ? [] : ["locate", "locate-folder"]
        }
        return [("state", .string(state.rawValue)), ("problem", .string(problem)), ("repairs", .list(repairs.map(JSON.string)))]
    }

    private mutating func add(_ source: SourceEntry, _ content: PageContent, _ own: OwnFiles) {
        let path = source.path ?? "", book = content.book, limit = source.kind == .markdown ? 5 : 20
        var contents: Data?, failure: (state: PictureReport.State, problem: String)?, copy: (contents: Data, observed: String)?
        if source.isLinked {
            let linked = content.linked[source.key]
            contents = linked?.contents
            if linked?.state != .available {
                failure = (linked?.state ?? .unreadable, linked?.problem ?? "Original unavailable.")
                copy = BookMirror.copy(of: source.key, in: book.folder)
            }
        } else {
            contents = book.documents[path] ?? book.resources[path].flatMap { own.contents(of: book.url(of: path), $0) }
            if contents == nil { failure = (.missing, "Missing book file: " + path) }
        }
        if let size = contents?.count, size > limit << 20 { (contents, failure) = (nil, (.unreadable, "Original unavailable: Expected a regular file up to \(limit) MB.")) }

        var status = source.fields
        if let failure {
            status += Self.failed(failure.state, failure.problem, source) + [("cached", .bool(copy != nil))]
            if let copy { status += [("away", .string("mirror")), ("mirrored", .string(copy.observed))] }
        } else {
            status.append(("state", .string("available")))
            if let contents { status.append(("digest", .string(BookPageServer.digest(contents)))) }
            // The program that a linked text belongs to offers to open it (ADR 0015).
            if source.kind == .markdown, source.isLinked, Obsidian.address(of: path) != nil { status.append(("openIn", .record([("id", .string("obsidian")), ("label", .string("Obsidian"))]))) }
        }
        statuses.append((source.key, .record(status)))

        let text = (copy?.contents ?? contents).map { String(decoding: $0, as: UTF8.self) }
        if source.kind == .markdown {
            if let text { texts.append((source.id, .string(text))) }
            return
        }
        // `extname` and `fileName` of desktop/project.ts.
        let name = path.split(separator: "/").last.map(String.init) ?? path, dot = name.lastIndex(of: ".").flatMap { $0 > name.startIndex ? $0 : nil }
        let prefix = name.range(of: "^fl-[0-9a-f-]{12}-", options: .regularExpression)
        var file: [(String, JSON)] = [("name", .string(prefix.map { String(name[$0.upperBound...]) } ?? name)), ("extension", .string(dot.map { name[$0...].lowercased() } ?? ""))]
        if let text { file.append(("text", .string(text))) }
        if let failure, copy == nil { file.append(("problem", .string(failure.problem))) }
        files.append((source.id, .record(file)))
    }
}
