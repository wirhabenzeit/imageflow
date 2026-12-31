import Foundation
import ImageFlowBookCore
import ImageFlowPictures

/// A text or a parameter file of the book, as the strip shows it.
public struct AssetDocument: Equatable {
    /// Nil while it is not known.
    var state: PictureReport.State?
    var problem: String?
    /// The file, where it can be read.
    var file: URL?
    /// Of a text: what it holds, or what the book's copy of it held last.
    var excerpt: TextExcerpt?

    public init(state: PictureReport.State? = nil, problem: String? = nil, file: URL? = nil, excerpt: TextExcerpt? = nil) {
        self.state = state
        self.problem = problem
        self.file = file
        self.excerpt = excerpt
    }
}

extension AssetState {
    /// The strip of a book that the app edits itself: what the book says of its sources, how the pictures are, and what the texts hold.
    public init(_ sources: BookSources, pictures: [String: PictureDetails], documents: [AssetKey: AssetDocument]) {
        let photos = sources.photos.enumerated().map { index, photo in
            let own = pictures[photo.id] ?? PictureDetails(.unreadable, problem: "ImageFlow does not know yet how this photo is.")
            // One that came from another Mac, which only that Mac can find.
            let isElsewhere = photo.provider == .linked && own.state == .unapproved && own.isDrawn && FileSource.isElsewhere(own.problem)
            let repairs: [AssetRepair] = switch photo.provider {
            case .lightroom: own.state == .offline ? [.launch] : []
            case .photos: own.state == .denied ? [.allow] : []
            case .linked, .package: Self.fileRepairs
            case nil: []
            }
            let caption = own.caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AssetItem(
                .photo(.init(
                    aspectRatio: own.width.flatMap { width in own.height.flatMap { $0 > 0 && width > 0 ? Double(width) / Double($0) : nil } }, rating: own.rating, flag: own.flag.flatMap(PhotoFlag.init),
                    color: own.color.flatMap(AssetColorLabel.init), isFavorite: own.isFavorite, marks: photo.provider == .lightroom ? [.stars, .flag, .color] : photo.provider == .photos ? [.heart] : [],
                    keywords: own.keywords, caption: caption.isEmpty ? nil : caption, captured: own.captured, isEstimated: own.isEstimated)),
                source: photo.id, name: [photo.title ?? own.title, photo.fileName].compactMap { $0 }.first { !$0.isEmpty } ?? photo.id, fileName: photo.fileName, provider: photo.provider,
                state: own.state, problem: own.state == .pending ? "The preview is still loading." : isElsewhere ? AssetItem.isOnAnotherMac : own.problem, isOutOfDate: own.isOutOfDate, repairs: repairs,
                usage: photo.use.label, places: Self.places(photo.use), isUnused: photo.use.isUnused, thumbnailPath: own.thumbnail?.path, path: own.original?.path, importIndex: index)
        }
        func item(_ content: AssetItem.Content, _ document: BookSources.Document, _ own: AssetDocument, name: String, usage: String, _ index: Int) -> AssetItem {
            AssetItem(content, source: document.id, name: name, fileName: document.fileName, provider: document.isLinked ? .linked : .package, state: own.state, problem: own.problem,
                      repairs: Self.fileRepairs, usage: usage, places: Self.places(document.use), isUnused: document.use.isUnused, path: own.file?.path, importIndex: index)
        }
        let texts = sources.texts.enumerated().map { index, text in
            let own = documents[AssetKey(.text, text.id)] ?? AssetDocument(), name = own.excerpt?.heading ?? text.fileName
            return item(.text(.init(excerpt: own.excerpt?.body(below: name) ?? "", words: own.excerpt?.words ?? 0)), text, own, name: name, usage: text.use.label, index)
        }
        let files = sources.files.enumerated().map { index, file in
            item(.file, file, documents[AssetKey(.file, file.id)] ?? AssetDocument(), name: file.fileName, usage: file.use.places.map(\.label).joined(separator: ", "), index)
        }
        // In the order of the strip before anybody chose another: by the camera's clock.
        self.init(photos: AssetListing.sorted(photos, by: .capture), texts: texts, files: files, fileTypes: sources.fileTypes, book: sources.bookID, importMode: sources.importMode)
    }

    private static let fileRepairs: [AssetRepair] = [.locate, .locateFolder]
    private static func places(_ use: BookSources.Use) -> [AssetItem.Place] {
        use.places.map { .init($0.label, layout: $0.layout, sheet: $0.sheet) } + use.aside.map { .init($0.label, layout: $0.layout, sheet: $0.sheet, isAside: true) }
    }
}

extension AssetInspectorModel.Photo {
    public init(_ details: PictureDetails?, own: [String: String], resolution: Double?) {
        self.init()
        (self.own, self.resolution) = (own, resolution)
        guard let details else { return }
        (width, height, captured, isEstimated) = (details.width, details.height, details.captured, details.isEstimated)
        (rating, flag, color, isFavorite) = (details.rating, details.flag.flatMap(PhotoFlag.init), details.color.flatMap(AssetColorLabel.init), details.isFavorite)
        provided = details.provided.filter { !$0.value.isEmpty }
    }
}
