#if os(macOS)
import AppKit
#endif
import Foundation
import ImageFlowPictures

/// A photo of the last drag from Photos, as the system's drag pasteboard names it.
public struct DraggedPhoto: Codable, Equatable, Sendable {
    /// Its identifier on this Mac.
    let local: String
    /// The small JPEG that Photos wrote for it inside its library, which is the file that a window gets.
    var file: String?
    /// False for a video; nil where Photos does not say.
    var isImage: Bool?

    #if os(macOS)
    /// The pasteboard keeps the last drag until the next one.
    static func last() -> [DraggedPhoto] {
        (NSPasteboard(name: .drag).pasteboardItems ?? []).compactMap { item in
            guard let reference = item.propertyList(forType: .init("com.apple.photos.object-reference.asset")) as? [String: Any], let local = reference["localIdentifier"] as? String else { return nil }
            let file = item.string(forType: .fileURL).flatMap(URL.init(string:))?.path
            return DraggedPhoto(local: local, file: file, isImage: (reference["mediaType"] as? NSNumber).map { $0.intValue == 1 })
        }
    }
    #else
    /// Only a Mac has a pasteboard of the last drag.
    static func last() -> [DraggedPhoto] { [] }
    #endif
}

/// Files that were dropped or chosen and are pictures inside a Photos library. They are small copies that Photos keeps for itself, so they are never imported:
/// the drag names the photos themselves, and the book gets those.
public enum PhotosDrop {
    struct Refused: LocalizedError, Equatable { let errorDescription: String? }

    public static func isInLibrary(_ path: String) -> Bool { path.range(of: #"\.photoslibrary(/|$)"#, options: [.regularExpression, .caseInsensitive]) != nil }

    /// The photos among `paths`, and the files that are left. `dragged` is what the pasteboard had when they were dropped. Asks for access where that was never asked.
    public static func split(_ paths: [String], _ dragged: [DraggedPhoto], _ library: (any PhotosLibraryPort)?) async throws -> (photos: [PickedPhoto], files: [String]) {
        let own = paths.filter(isInLibrary), files = paths.filter { !isInLibrary($0) }
        guard !own.isEmpty else { return ([], files) }
        let isOne = own.count == 1, come = isOne ? "This photo comes" : "These photos come"
        let export = " To use them anyway, export them from Photos (File → Export) and import the files."
        guard let library, library.status != "unsupported-build" else { throw Refused(errorDescription: come + " from the Photos library, which this build of ImageFlow cannot read." + export) }
        switch library.status {
        case "unsupported-system": throw Refused(errorDescription: come + " from the Photos library. Linking photos from Photos needs macOS 15.2 or later." + export)
        default: break
        }
        func standard(_ path: String) -> String { URL(fileURLWithPath: path).standardizedFileURL.path }
        let matched = own.compactMap { path in dragged.first { $0.file.map(standard) == standard(path) } }
        guard matched.count == own.count else {
            throw Refused(errorDescription: come + " from inside the Photos library, as small copies Photos keeps for itself. Drag " + (isOne ? "it" : "them") + " from the Photos app instead.")
        }
        let access = library.status == "notDetermined" ? await library.requestAccess() : library.status
        guard PhotosAccess.canRead(access) else {
            throw Refused(errorDescription: "ImageFlow may not read the Photos library, so it cannot link " + (isOne ? "this photo" : "these photos") + ". Allow it in System Settings → Privacy & Security → Photos.")
        }
        var seen: Set<String> = []
        let locals = matched.map(\.local).filter { seen.insert($0).inserted }
        let clouds = try await library.cloudIdentifiers(locals), facts = try await library.facts(locals)
        let photos = locals.enumerated().compactMap { at, local in
            facts[at].flatMap { fact in clouds[at].flatMap { $0.isEmpty ? nil : PickedPhoto(cloud: $0, local: local, name: fact.filename) } }
        }
        if photos.isEmpty {
            // A still picture that this library does not have is one of another library.
            if matched.contains(where: { $0.isImage == true }) {
                throw Refused(errorDescription: come + " from a Photos library other than the System Photo Library, which ImageFlow cannot read. Open the System Photo Library in Photos, or export the photos (File → Export) and import the files.")
            }
            throw Refused(errorDescription: (isOne ? "This item" : "These items") + " from Photos cannot be linked: only still photos can.")
        }
        return (photos, files)
    }
}
