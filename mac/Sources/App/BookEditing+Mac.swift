import Foundation
import ImageFlowBookCore
import ImageFlowBook
import ImageFlowBookPages
import ImageFlowOpenBook
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowTemplateCompiler

/// For the files of the app that need nothing else of `ImageFlowOpenBook`.
typealias BookEditing = ImageFlowOpenBook.BookEditing
typealias BookParts = ImageFlowOpenBook.BookParts
typealias BookText = ImageFlowOpenBook.BookText

/// The book of a window on a Mac: with the compiler, the type check and the packages of the app, and its folders in ~/Library/Caches.
extension BookEditing {
    convenience init(_ session: BookSession, _ parts: BookParts, isCopy: Bool, pictures: PictureLibraries?, facts: Data?, drafts: BookDrafts = BookDrafts(folder: nil)) {
        let template = BookTemplate(session, compiler: EsbuildTemplateCompiler.inApp(), checker: NativeTypeChecker.inApp(),
                                    packages: NpmTemplatePackages.inApp(cache: PreviewCache.folder("template-dependencies", ofTests: "template-dependencies")),
                                    sdk: .inApp(),
                                    cache: TemplateBundleCache(folder: PreviewCache.folder("templates", ofTests: "templates")))
        self.init(session, parts, template: template, syntheticPhotos: PreviewCache.folder("synthetic-photos", ofTests: "synthetic-photos"), isCopy: isCopy, pictures: pictures, facts: facts, drafts: drafts)
    }

    /// As `importFiles` of the module, onto the place of a drop.
    func importFiles(_ paths: [String], mode: ImportMode, dragged: [DraggedPhoto], onto place: DropPlace) async throws -> (words: String, sources: [String], isPlaced: Bool) {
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
