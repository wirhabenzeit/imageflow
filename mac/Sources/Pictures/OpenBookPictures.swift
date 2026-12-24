import Foundation

/// How a picture of an open book is now, for whoever shows the book.
public struct PictureReport: Equatable, Sendable {
    public enum State: String, Sendable {
        case available
        /// Its first preview, or one of other content, is on its way.
        case pending
        /// Why it cannot be read now. The last preview shows it, where there is one.
        case missing, unreadable, denied, offline
    }
    public var state: State
    /// Its entry of `assets-meta.json`, whose `digest` names its preview in the store. Of a picture that is `pending` it only lays the picture out.
    public var fact: Data?
    public var problem: String?
    /// The preview is from before the picture's latest edit.
    public var isOutOfDate = false

    init(_ state: PictureState) {
        fact = state.fact.flatMap { try? $0.json.data() }
        switch state {
        case .shown(let shown): (self.state, problem, isOutOfDate) = (.available, shown.problem, shown.isOutOfDate)
        case .pending: self.state = .pending
        case .unavailable(let reason, _): (self.state, problem) = (State(rawValue: reason.state.rawValue)!, reason.text)
        }
    }
    /// Of a picture whose library was not heard yet.
    init(recorded fact: PictureFact, isStored: Bool) {
        (state, self.fact) = (isStored ? .available : .pending, try? fact.json.data())
    }
}

public enum OpenBookEvent: Equatable, Sendable {
    /// These are other ones now, or are shown differently.
    case changed(Set<String>)
    /// The previews on their way; nil once there are none.
    case progress(PictureProgress?)
}

/// The pictures of one open book that are in a library: `BookPictures` with the facts of the book, for the app.
public final class OpenBookPictures: Sendable {
    private let pictures: BookPictures
    private let facts: PictureFactJournal
    private let store: PicturePreviewStore
    private let references = References()

    init(_ pictures: BookPictures, _ facts: PictureFactJournal, _ store: PicturePreviewStore) { (self.pictures, self.facts, self.store) = (pictures, facts, store) }

    private final class References: @unchecked Sendable {
        let lock = NSLock()
        var all: [PictureReference] = []
        var file: Data?
    }

    /// The library pictures of a `photos.json`, by ID in order.
    static func references(in photos: Data) -> [PictureReference] {
        let entries = (try? PictureJSON(parsing: photos))?.object ?? [:]
        return entries.compactMap { id, entry in PictureLocator(entry: entry).map { PictureReference(id: id, locator: $0) } }.sorted { $0.id < $1.id }
    }

    /// The book has these photos now (`photos.json`): called at its opening and after every change, one call after the other. Returns when the libraries have
    /// answered, with the pictures that are others than before.
    @discardableResult
    public func follow(photos: Data) async -> Set<String> {
        let before: [PictureReference]? = references.lock.withLock {
            guard references.file != photos else { return nil }
            references.file = photos
            return references.all
        }
        guard let before else { return [] }
        let now = Self.references(in: photos)
        guard now != before else { return [] }
        references.lock.withLock { references.all = now }
        let places = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0.locator) })
        for picture in now { if let old = places[picture.id], !old.isSamePicture(as: picture.locator) { facts.forget(picture.id) } }
        let shown = await pictures.states.mapValues(PictureReport.init)
        return Set(await pictures.open(now).filter { shown[$0.key] != PictureReport($0.value) }.keys)
    }

    /// Every picture of a library, or of those asked for the ones the book still has.
    public func reports(_ ids: Set<String>? = nil) async -> [String: PictureReport] {
        let states = await pictures.states, all = references.lock.withLock { references.all }
        return all.reduce(into: [:]) { reports, picture in
            guard ids?.contains(picture.id) ?? true else { return }
            reports[picture.id] = states[picture.id].map(PictureReport.init)
                ?? facts.fact(picture.id).map { PictureReport(recorded: $0, isStored: store.path($0.digest) != nil) }
        }
    }

    /// For one consumer. Ends with `close`.
    public var events: AsyncStream<OpenBookEvent> {
        let events = pictures.events
        return AsyncStream {
            for await event in events {
                switch event {
                case .changed(let changes): return .changed(changes.pictures)
                case .progress(let progress): return .progress(progress)
                case .status: continue
                }
            }
            return nil
        }
    }

    public func retry() async { await pictures.retry() }
    /// While the user drags or types, the pages stay as they are.
    public func setEditing(_ editing: Bool) async { await pictures.setEditing(editing) }
    /// Returns when all that was learned is with the book.
    public func flush() async { await facts.flush() }
    public func close() async {
        await pictures.close()
        await facts.flush()
    }

    /// Whether the book is drawn from this preview.
    func shows(_ digest: String) -> Bool { facts.has(digest) }
}

extension PictureLocator {
    /// Whether both name one picture: what else an entry says of it, as its file name, may differ.
    func isSamePicture(as other: PictureLocator) -> Bool {
        switch (self, other) {
        case (.photos(let mine, _, _), .photos(let theirs, _, _)): return mine == theirs
        case (.lightroom(let catalog, let uuid, _), .lightroom(let otherCatalog, let otherUUID, _)): return catalog == otherCatalog && uuid.lowercased() == otherUUID.lowercased()
        default: return false
        }
    }
}
