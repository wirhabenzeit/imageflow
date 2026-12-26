import Foundation

/// A picture of an open book as its pages draw it.
public struct PagePicture: Equatable, Sendable {
    /// How it is, and its fact.
    public let report: PictureReport
    /// The digest in its fact, which is also the name of its preview. Nil for a picture that is pending: that fact describes nothing that is stored.
    public let digest: String?
    /// What it is drawn from; nil where there is no preview.
    public let preview: PictureSource?
    /// Its file, if it is one and is there.
    public let original: URL?
    /// The marks its library keeps of it (ADR 0014), as a JSON object; nil without any.
    public let marks: Data?

    init(report: PictureReport, digest: String?, preview: PictureSource?, original: URL?, marks: Data?) {
        (self.report, self.digest, self.preview, self.original, self.marks) = (report, digest, preview, original, marks)
    }
    /// A file that is no photo of the book, but stands for one (`SyntheticPhotos`). Nil when it is not there.
    init?(standIn file: URL, width: Int, height: Int) {
        guard let source = PictureSource(original: file) else { return nil }
        self.init(report: PictureReport(standInOf: width, height), digest: nil, preview: source, original: file, marks: nil)
    }
}

/// The file a picture is drawn from.
public struct PictureSource: Hashable, Sendable {
    let source: PictureRenditions.Source
    /// Another one for another picture.
    public var key: String { source.key }
    public var file: URL { source.file }

    init(_ source: PictureRenditions.Source) { self.source = source }
    /// An original for print. Nil when it is not there.
    public init?(original: URL) {
        guard let source = PictureRenditions.Source(original: original) else { return nil }
        self.source = source
    }
}

/// The pictures as files a page can load, made when they are first asked for.
public struct PagePictureFiles: Sendable {
    /// As a photo box turns its picture: mirrored first, then turned clockwise.
    public struct Turn: Hashable, Sendable {
        public var rotation: Int, mirror: Bool
        public init(rotation: Int = 0, mirror: Bool = false) { (self.rotation, self.mirror) = (rotation, mirror) }
    }
    public enum Size: Hashable, Sendable {
        case thumb, preview
        /// For print: every pixel, or `width` of them across the turned picture where it has more.
        case print(width: Int?)
    }
    let renditions: PictureRenditions

    public func file(_ picture: PictureSource, _ size: Size, turn: Turn = Turn()) async throws -> URL {
        let own = PictureRenditions.Turn(rotation: turn.rotation, mirror: turn.mirror)
        switch size {
        case .thumb: return try await renditions.rendition(picture.source, .thumb, turn: own, priority: 1)
        case .preview: return try await renditions.rendition(picture.source, .preview, turn: own, priority: 0)
        case .print(let width): return try await renditions.print(picture.source, width: width, turn: own)
        }
    }
}

extension PictureLibraries {
    public var pageFiles: PagePictureFiles { PagePictureFiles(renditions: renditions) }
}

extension OpenBookPictures {
    /// Every picture as the pages of the book draw it.
    public func forPages() async -> [String: PagePicture] {
        let reports = await reports(), originals = await originals(), providers = providers()
        var all: [String: PagePicture] = [:]
        for (id, report) in reports {
            let fact = report.state == .pending ? nil : report.fact.flatMap { try? PictureJSON(parsing: $0) }.flatMap(PictureFact.init(json:))
            let marks = providers[id].map { PictureFact.marks(fact?.facts.extra, $0) } ?? [:]
            all[id] = PagePicture(report: report, digest: fact?.digest, preview: fact.flatMap { PictureRenditions.Source(preview: $0.digest, in: store) }.map(PictureSource.init),
                                  original: originals[id], marks: marks.isEmpty ? nil : try? PictureJSON.object(marks).data())
        }
        return all
    }
}

/// Whether a JPEG or PNG goes on to its end. ImageIO draws one that was cut off with a grey rest, and calls it complete.
public func isWholePicture(_ data: Data) -> Bool { PicturePreview.isWhole(data) }
