import Foundation
import ImageFlowBook
import ImageFlowBookTemplate
import ImageFlowOpenBook
import ImageFlowPageChannel
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowTemplateCompiler

/// For the files of the app that need nothing else of `ImageFlowOpenBook`.
typealias BookEditing = ImageFlowOpenBook.BookEditing
typealias BookParts = ImageFlowOpenBook.BookParts
typealias BookText = ImageFlowOpenBook.BookText

/// What a window of the app shows of its book beside the pages.
@MainActor
private final class WindowViews: BookEditingViews {
    let panels: SwiftPanels, assets: StripAssets
    init(_ panels: SwiftPanels, _ assets: StripAssets) { (self.panels, self.assets) = (panels, assets) }

    func take(_ marks: PageMarks) { panels.take(marks) }
    func take(_ names: PageNames) { panels.take(names) }
    func templateChanged() {
        assets.templateChanged()
        panels.templateChanged()
    }
}

/// The book of a window on a Mac: with the compiler, the type check and the packages of the app, and its folders in ~/Library/Caches.
extension BookEditing {
    convenience init(_ session: BookSession, _ parts: BookParts, isCopy: Bool, pictures: PictureLibraries?, facts: Data?) {
        let template = BookTemplate(session, compiler: EsbuildTemplateCompiler.inApp(), checker: NativeTypeChecker.inApp(),
                                    packages: NpmTemplatePackages.inApp(cache: PreviewCache.folder("template-dependencies", ofTests: "template-dependencies")),
                                    sdk: .inApp(),
                                    cache: TemplateBundleCache(folder: PreviewCache.folder("templates", ofTests: "templates")))
        self.init(session, parts, template: template, syntheticPhotos: PreviewCache.folder("synthetic-photos", ofTests: "synthetic-photos"), isCopy: isCopy, pictures: pictures, facts: facts)
        let panels = SwiftPanels(queue, self.pictures, declarations, sites, drawings)
        panels.isReadOnly = session.isReadOnly
        views = WindowViews(panels, StripAssets(queue, self.pictures))
    }

    /// Every one that the app makes has them, by the initializer above.
    private var windowViews: WindowViews { views as! WindowViews }
    var panels: any BookPanels { windowViews.panels }
    /// What the asset strip shows.
    var assets: StripAssets { windowViews.assets }

    /// As `importFiles` of the module, onto the place of a drop.
    func importFiles(_ paths: [String], mode: String, dragged: [DraggedPhoto], onto place: DropPlace) async throws -> (words: String, sources: [String], isPlaced: Bool) {
        try await importFiles(paths, mode: mode, dragged: dragged, onto: place.destination)
    }

    /// Selects photos of the book in Lightroom Classic, which only a Mac has.
    func showInLightroom(_ ids: [String]) async throws -> String? {
        guard let libraries = pictures?.libraries else { throw SourceFailure(errorDescription: Self.unsupported) }
        struct Photo: Decodable { struct Place: Decodable { let catalog: String, uuid: String }; let lightroom: Place? }
        let photos = (try? JSONDecoder().decode([String: Photo].self, from: await session.current.snapshot.photos)) ?? [:]
        return try await libraries.showInLightroom(ids.compactMap { photos[$0]?.lightroom.map { ($0.catalog, $0.uuid) } })
    }
}
