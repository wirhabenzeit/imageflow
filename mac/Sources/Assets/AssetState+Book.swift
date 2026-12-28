import Foundation
import ImageFlowBookCore
import ImageFlowPictures
import ImageFlowUI

/// A text or a parameter file of the book, as the strip shows it.
public struct AssetDocument: Equatable {
    /// As of a photo (`PictureReport.State`); nil while it is not known.
    var state: String?
    var problem: String?
    /// The file, where it can be read.
    var file: URL?
    /// Of a text: what it holds, or what the book's copy of it held last.
    var excerpt: TextExcerpt?

    public init(state: String? = nil, problem: String? = nil, file: URL? = nil, excerpt: TextExcerpt? = nil) {
        self.state = state
        self.problem = problem
        self.file = file
        self.excerpt = excerpt
    }
}

extension AssetState {
    /// The strip of a book that the app edits itself: what the book says of its sources, how the pictures are, and what the texts hold. `documents` are by key, as `markdown:<id>`.
    public init(_ sources: BookSources, pictures: [String: PictureDetails], documents: [String: AssetDocument]) {
        let photos = sources.photos.enumerated().map { index, photo in
            let own = pictures[photo.id] ?? PictureDetails(.unreadable, problem: "ImageFlow does not know yet how this photo is.")
            let isPending = own.state == .pending
            // One that came from another Mac, which only that Mac can find.
            let isElsewhere = photo.provider == "linked" && own.state == .unapproved && own.isDrawn && photo.path?.hasPrefix("/imageflow-unlocated/") == true
            let repairs = photo.provider == "lightroom" && own.state == .offline ? ["launch"] : photo.provider == "photos" && own.state == .denied ? ["allow"]
                : photo.provider == "linked" || photo.provider == "package" ? Self.fileRepairs : []
            let named = [photo.title ?? own.title, photo.fileName].compactMap { $0 }.first { !$0.isEmpty } ?? photo.id
            return PhotoAsset(
                id: photo.id, title: named, fileName: photo.fileName, thumbnailPath: own.thumbnail?.path, originalPath: own.original?.path, rating: own.rating, flag: own.flag,
                usage: photo.use.label, unused: photo.use.isUnused, aspectRatio: own.width.flatMap { width in own.height.flatMap { $0 > 0 && width > 0 ? Double(width) / Double($0) : nil } },
                color: own.color, favorite: own.isFavorite, provider: photo.provider, sourceState: isPending ? "unreadable" : own.state.rawValue,
                sourceProblem: isPending ? "The preview is still loading." : isElsewhere ? "Original on another Mac" : own.problem, repairs: repairs, sourcePending: isPending ? true : nil, sourceOutOfDate: own.isOutOfDate ? true : nil,
                properties: photo.provider == "lightroom" ? ["stars", "flag", "color"] : photo.provider == "photos" ? ["heart"] : [], keywords: own.keywords,
                caption: own.caption.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
                captured: own.captured, capturedEstimated: own.isEstimated, importIndex: index, places: Self.places(photo.use))
        }
        let texts = sources.texts.enumerated().map { index, text in
            let own = documents["markdown:" + text.id] ?? AssetDocument()
            return TextAsset(
                id: text.id, title: own.excerpt?.heading ?? text.fileName, fileName: text.fileName, excerpt: own.excerpt?.body(below: own.excerpt?.heading ?? text.fileName) ?? "", words: own.excerpt?.words ?? 0,
                originalPath: own.file?.path, usage: text.use.label, unused: text.use.isUnused, provider: text.isLinked ? "linked" : "package",
                sourceState: own.state, sourceProblem: own.problem, repairs: Self.fileRepairs, importIndex: index, places: Self.places(text.use))
        }
        let files = sources.files.map { file in
            let own = documents["file:" + file.id] ?? AssetDocument()
            return FileAsset(
                id: file.id, fileName: file.fileName, originalPath: own.file?.path, usage: file.use.places.map(\.label).joined(separator: ", "), unused: file.use.isUnused,
                provider: file.isLinked ? "linked" : "package", sourceState: own.state, sourceProblem: own.problem, repairs: Self.fileRepairs, places: Self.places(file.use))
        }
        // In the order of the strip before anybody chose another: by the camera's clock.
        self.init(photos: AssetListing.sorted(photos, by: .capture), texts: texts, files: files, fileTypes: sources.fileTypes, book: sources.bookID, importMode: sources.importMode)
    }

    /// `fileRepairs` of desktop/providers/files.ts
    private static let fileRepairs = ["locate", "locate-folder"]
    private static func places(_ use: BookSources.Use) -> [AssetPlace] {
        use.places.compactMap { place in place.sheet.map { AssetPlace(label: place.label, sheet: $0) } }
            + use.aside.compactMap { place in place.sheet.map { AssetPlace(label: place.label + " (Set Aside)", sheet: $0) } }
    }
}

// MARK: - What a tile says of its state

/// In a word or two, as the Electron strip's label; nil for a source that is as it should be.
public func assetStateLabel(_ state: String?, isPending: Bool, problem: String? = nil, isOutOfDate: Bool = false) -> String? {
    if isPending { return "Loading" }
    if isOutOfDate, state == nil || state == "available" { return "Out of date" }
    switch state {
    case nil, "available": return nil
    case "missing": return "Missing"
    case "offline": return "Offline"
    case "denied": return "No access"
    case "unapproved": return problem == "Original on another Mac" ? "On another Mac" : "Not approved"
    default: return "Unavailable"
    }
}
