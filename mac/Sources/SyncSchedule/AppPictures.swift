import Foundation
import ImageFlowBookCore
import ImageFlowPictures
import ImageFlowSync

/// The pictures of an open book, for the engine that syncs it (`SyncPictures`).
///
/// The app supplies two things more:
/// - `cover`: the cover of the book as it is now, as a JPEG of at most `SyncRemote.maximumCoverSize`, or nil when none is drawn, or the book was edited since. It is not waited for.
/// - `OpenBookPictures` that follow the book: `follow` after every change, a pull's too.
public struct AppPictures: SyncPictures {
    private let pictures: OpenBookPictures, cover: @Sendable () async -> Data?
    public init(_ pictures: OpenBookPictures, cover: @escaping @Sendable () async -> Data? = { nil }) { (self.pictures, self.cover) = (pictures, cover) }

    public func here() async -> SyncPicturesHere {
        let known = await pictures.forSync()
        var here = SyncPicturesHere()
        here.files = known.files.mapValues { .init(digest: $0.digest, url: $0.url) }
        here.keys = known.keys
        here.marks = known.marks.compactMapValues { marks in
            guard let values = try? JSONParser.parse(marks.values).object else { return nil }
            return PhotoMarks(digest: marks.digest, keys: PicturesForSync.Marks.keys, values: values)
        }
        here.cover = await cover()
        return here
    }
    public func preview(of digest: String) async -> SyncPreview? { pictures.previews.preview(of: digest) }
    public func keep(_ preview: SyncPreview, of digest: String) async { try? pictures.previews.put(preview.bytes, of: digest) }
    public func withoutPreview(_ digests: Set<String>) async -> Set<String> {
        let files = Set(await pictures.forSync().files.values.map(\.digest))
        return digests.filter { !files.contains($0) && !pictures.previews.has($0) }
    }
}

/// The previews alone, for a book that is downloaded and not open yet (`SyncScheduler.download`).
public struct AppPreviews: SyncPictures {
    private let previews: PicturePreviews
    public init(_ previews: PicturePreviews) { self.previews = previews }
    public func here() async -> SyncPicturesHere { SyncPicturesHere() }
    public func preview(of digest: String) async -> SyncPreview? { previews.preview(of: digest) }
    public func keep(_ preview: SyncPreview, of digest: String) async { try? previews.put(preview.bytes, of: digest) }
    public func withoutPreview(_ digests: Set<String>) async -> Set<String> { digests.filter { !previews.has($0) } }
}
private extension PicturePreviews {
    func preview(of digest: String) -> SyncPreview? { bytes(digest).map { SyncPreview(bytes: $0, type: $0.starts(with: [0xFF, 0xD8]) ? .jpeg : .png) } }
}
