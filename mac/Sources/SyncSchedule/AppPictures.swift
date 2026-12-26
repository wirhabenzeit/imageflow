import Foundation
import ImageFlowBook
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

    /// The pictures of a book that is open without a window, with the facts it has now. They go on for as long as the session is open, through any number of versions that it takes in,
    /// and end with it. `facts` reads the book's `assets-meta.json`, `place` is where its files are.
    public static func following(_ session: BookSession, in libraries: PictureLibraries, facts: @escaping @Sendable () async -> Data?,
                                 place: @escaping @Sendable (BookSession) async -> PicturesPlace) async -> AppPictures {
        let pictures = libraries.open(facts: await facts(), mirror: { [weak session] readings, linked in
            await session?.record(mirror: readings.map { MirrorReading(key: $0.key, path: $0.path, contents: $0.contents) }, linked: linked)
        }) { [weak session] in await session?.record(pictureFacts: $0) }
        // Asked before every version that is taken in, too, so nothing ends here.
        session.waitBeforeClosing { [weak pictures] in await pictures?.flush() }
        // Listened to before the book is looked at: what comes in between is not missed.
        let (updates, events) = (session.updates, session.events), now = await session.current.snapshot
        await pictures.follow(photos: now.photos, project: now.project, at: place(session))
        Task {
            for await update in updates { await pictures.follow(photos: update.snapshot.photos, project: update.snapshot.project, at: place(session)) }
            await pictures.close()
        }
        Task { for await event in events where event == .pictureFacts { await pictures.take(facts: await facts()) } }
        return AppPictures(pictures)
    }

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
    public func unreadable(_ linked: [String: String]) async -> Set<String> { await pictures.unreadable(linked) }
}

/// The previews alone, for a book that is downloaded and not open yet (`SyncScheduler.download`).
public struct AppPreviews: SyncPictures {
    private let previews: PicturePreviews
    public init(_ previews: PicturePreviews) { self.previews = previews }
    public func here() async -> SyncPicturesHere { SyncPicturesHere() }
    public func preview(of digest: String) async -> SyncPreview? { previews.preview(of: digest) }
    public func keep(_ preview: SyncPreview, of digest: String) async { try? previews.put(preview.bytes, of: digest) }
    public func withoutPreview(_ digests: Set<String>) async -> Set<String> { digests.filter { !previews.has($0) } }
    /// Nobody looks for them.
    public func unreadable(_ linked: [String: String]) async -> Set<String> { [] }
}
private extension PicturePreviews {
    func preview(of digest: String) -> SyncPreview? { bytes(digest).map { SyncPreview(bytes: $0, type: $0.starts(with: [0xFF, 0xD8]) ? .jpeg : .png) } }
}
