import Foundation
import ImageFlowLocations

/// An original outside the book that cannot be read now, and where it is.
public struct UnreachableOriginal: Equatable, Sendable {
    public enum Place: Hashable, Sendable { case lightroom, photos, folder(String) }
    /// As `FileSource.key`.
    public let key: String, name: String, place: Place
}

/// What Copy into Book is about to copy (`collectSources` of desktop/source-actions.ts): the originals of sources that are not in the book's folder.
public struct BookCopies: Sendable {
    public struct Item: Sendable {
        public let kind: FileSource.Kind, id: String
        /// What to copy: the original, or for a photo of a library what the library made of it, or for a text or file whose original is away the copy that the book keeps of it.
        public let file: URL
        /// What the copy is to be called.
        public let name: String
        /// What the library says of the photo, as title, caption, credit and altText.
        public let provided: [String: String]
        /// Whether it is the book's own copy of a text or file, as the original is away. It may be older than the original.
        public var isOwnCopy = false
        public var key: String { kind.rawValue + ":" + id }
        /// The folder of the book for it.
        public var folder: String { kind.folder }
    }
    public internal(set) var items: [Item] = []
    /// Those that cannot be read now: nothing is copied then.
    public internal(set) var missing: [UnreachableOriginal] = []
    /// The names of the photos of which their library could not make the original. They stay where they are.
    public internal(set) var unproduced: [String] = []
}

extension OpenBookPictures {
    /// Where the book says that each of its sources is, by key: another answer means that it was located or replaced since.
    public nonisolated static func places(project: Data, photos: Data, _ locations: SourceLocations) -> [String: String] {
        let files = FileSource.all(project: project, photos: photos, locations).map { ($0.key, ($0.isLinked ? "linked " : "own ") + $0.path) }
        return Dictionary(files + references(in: photos).map { ("photo:" + $0.id, String(describing: $0.locator)) }, uniquingKeysWith: { first, _ in first })
    }
    /// Which originals `copies` could not read now, by the same rules. Nothing is made, and no library is asked for one.
    public func unreachable(of keys: Set<String>?, project: Data, photos: Data, place: PicturesPlace, mirrored: @escaping @Sendable (String) -> Data?) async -> [UnreachableOriginal] {
        let (files, provided, reports) = await outside(keys, project: project, photos: photos, place.locations)
        let locations = place.locations, book = place.folder.realPath?.path ?? place.folder.path
        return files.filter { Self.original(of: $0, in: book, locations, reports) == nil && ($0.kind == .photo || mirrored($0.key) == nil) }.map(Self.unreachable)
            + Self.unreachable(provided, reports)
    }
    /// The sources that are not in the book's folder, files and those of a library, and what is known of the photos among them.
    private func outside(_ keys: Set<String>?, project: Data, photos: Data, _ locations: SourceLocations) async -> (files: [FileSource], provided: [PictureReference], reports: [String: PictureReport]) {
        let files = FileSource.all(project: project, photos: photos, locations).filter { $0.isLinked && keys?.contains($0.key) != false }
        let provided = Self.references(in: photos).filter { keys?.contains("photo:" + $0.id) != false }
        return (files, provided, await reports(Set(files.filter { $0.kind == .photo }.map(\.id) + provided.map(\.id))))
    }
    /// Where the file is now, as nothing has been heard of a change of the last moment.
    private static func original(of source: FileSource, in book: String, _ locations: SourceLocations, _ reports: [String: PictureReport]) -> URL? {
        guard case .success(let found) = source.find(in: book, locations), access(found.file.path, R_OK) == 0,
              source.kind != .photo || reports[source.id].map({ [.available, .pending].contains($0.state) }) == true else { return nil }
        return found.file
    }
    private static func unreachable(_ source: FileSource) -> UnreachableOriginal {
        .init(key: source.key, name: source.name, place: .folder((source.path as NSString).deletingLastPathComponent))
    }
    /// An older preview, or none that is on its way, is no original.
    private static func unreachable(_ provided: [PictureReference], _ reports: [String: PictureReport]) -> [UnreachableOriginal] {
        provided.filter { reports[$0.id]?.state != .available }.map { .init(key: "photo:" + $0.id, name: name($0), place: $0.locator.provider == .photos ? .photos : .lightroom) }
    }
    private static func name(_ picture: PictureReference) -> String { picture.locator.fileName ?? picture.id }

    /// Finds the originals of the sources with these keys, or of all, but for those in the book's folder. `mirrored`: what the book keeps of a linked text or file. `folder` is for what is being
    /// made, and is the caller's to delete when the copies are in the book. `progress`: of the photos that the libraries make. Nothing is made if one is missing.
    public func copies(of keys: Set<String>?, project: Data, photos: Data, place: PicturesPlace, mirrored: @escaping @Sendable (String) -> Data?, into folder: URL,
                       progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async -> BookCopies {
        let locations = place.locations, book = place.folder.realPath?.path ?? place.folder.path
        let (files, provided, reports) = await outside(keys, project: project, photos: photos, place.locations)
        var copies = BookCopies()
        for (at, source) in files.enumerated() {
            let name = FileName.stored(source.name)
            func add(_ file: URL, isOwnCopy: Bool = false) { copies.items.append(.init(kind: source.kind, id: source.id, file: file, name: name, provided: [:], isOwnCopy: isOwnCopy)) }
            if let original = Self.original(of: source, in: book, locations, reports) { add(original) }
            else if source.kind != .photo, let contents = mirrored(source.key) {
                let copy = folder.appendingPathComponent("mirrored-\(at)")
                if (try? contents.write(to: copy)) != nil { add(copy, isOwnCopy: true) } else { copies.missing.append(Self.unreachable(source)) }
            } else { copies.missing.append(Self.unreachable(source)) }
        }
        copies.missing += Self.unreachable(provided, reports)
        guard copies.missing.isEmpty, !provided.isEmpty else { return copies }
        let originals = await printOriginals(of: Set(provided.map(\.id)), into: folder, progress: progress)
        for picture in provided {
            guard let original = originals[picture.id] else { copies.unproduced.append(Self.name(picture)); continue }
            let stem = FileName.stem(FileName.stored(Self.name(picture)))
            copies.items.append(.init(kind: .photo, id: picture.id, file: original.source.file, name: (stem.isEmpty ? picture.id : stem) + FileName.dotted(original.source.file.lastPathComponent), provided: self.provided(picture.id)))
        }
        return copies
    }
}

extension PictureLocator {
    /// What the library calls its file.
    fileprivate var fileName: String? {
        switch self { case .photos(_, _, let name), .lightroom(_, _, let name): return name }
    }
}
