import Foundation
import ImageFlowBookCore
import ImageFlowPictures
import ImageFlowUI

extension AssetState {
    /// Every asset as the Inspector and the window that manages them show it, the photos first.
    public var items: [AssetItem] { photos.map(AssetItem.init) + texts.map(AssetItem.init) + fileList.map(AssetItem.init) }
}

extension AssetItem {
    init(_ photo: PhotoAsset) {
        self.init(kind: .photo, source: photo.id, name: photo.title, fileName: photo.fileName, provider: photo.provider)
        (isPending, isOutOfDate, thumbnailPath, path) = (photo.sourcePending == true, photo.sourceOutOfDate == true, photo.thumbnailPath, photo.originalPath)
        take(photo.sourceState, photo.sourceProblem, photo.repairs, photo.usage, photo.unused, photo.places)
    }
    init(_ text: TextAsset) {
        self.init(kind: .text, source: text.id, name: text.title.isEmpty ? text.fileName : text.title, fileName: text.fileName, provider: text.provider)
        path = text.originalPath
        take(text.sourceState, text.sourceProblem, text.repairs, text.usage, text.unused, text.places)
    }
    init(_ file: FileAsset) {
        self.init(kind: .file, source: file.id, name: file.fileName, fileName: file.fileName, provider: file.provider)
        path = file.originalPath
        take(file.sourceState, file.sourceProblem, file.repairs, file.usage, file.unused, file.places)
    }
    private mutating func take(_ state: String?, _ problem: String?, _ repairs: [String]?, _ usage: String, _ isUnused: Bool, _ places: [AssetPlace]?) {
        (self.state, self.problem, self.repairs, self.isUnused) = (state, problem, repairs ?? [], isUnused)
        stateLabel = assetStateLabel(state, isPending: isPending, problem: problem, isOutOfDate: isOutOfDate)
        self.usage = usage.isEmpty ? "Not placed" : usage
        self.places = (places ?? []).map { Place($0.label, sheet: $0.sheet) }
    }
    /// With the layouts of the sheets, and with the settings of the whole book, which are on none.
    public mutating func take(_ use: BookSources.Use) {
        places = use.places.map { Place($0.label, layout: $0.layout, sheet: $0.sheet) } + use.aside.map { Place($0.label, layout: $0.layout, sheet: $0.sheet, isAside: true) }
    }
}

extension AssetInspectorModel.Photo {
    public init(_ details: PictureDetails?, own: [String: String], resolution: Double?) {
        self.init()
        (self.own, self.resolution) = (own, resolution)
        guard let details else { return }
        (width, height, captured, isEstimated) = (details.width, details.height, details.captured, details.isEstimated)
        (rating, flag, color, isFavorite) = (details.rating, details.flag, details.color.flatMap(AssetColorLabel.init), details.isFavorite)
        provided = details.provided.filter { !$0.value.isEmpty }
    }
}
