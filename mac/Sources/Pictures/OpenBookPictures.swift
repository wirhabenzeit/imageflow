import Foundation
import ImageFlowLocations
import Synchronization

/// How a picture of an open book is now, for whoever shows the book.
public struct PictureReport: Equatable, Sendable {
    public enum State: String, Sendable {
        case available
        /// Its first preview, or one of other content, is on its way.
        case pending
        /// Why it cannot be read now. The last preview shows it, where there is one.
        case missing, unreadable, denied, offline
        /// A file outside the book that the user has not chosen on this Mac.
        case unapproved
    }
    public var state: State
    /// Its entry of `assets-meta.json`, whose `digest` names its preview in the store. Of a picture that is `pending` it only lays the picture out.
    public var fact: Data?
    public var problem: String?
    /// The preview is from before the picture's latest edit.
    public var isOutOfDate = false
    /// When the file was last changed, of a photo that is one: its date where it does not say when it was taken.
    public var modified: Date?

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
    init(standInOf width: Int, _ height: Int) { (state, fact) = (.available, Data(#"{"width":\#(width),"height":\#(height)}"#.utf8)) }
}

public enum OpenBookEvent: Equatable, Sendable {
    /// These are other ones now, or are shown differently.
    case changed(Set<String>)
    /// The previews on their way; nil once there are none.
    case progress(PictureProgress?)
    /// Linked texts and parameter files that are others now, or cannot be read any more, or can again (`OpenBookPictures.linked`).
    case linked(Set<String>)
    /// `details` has thumbnails now that it had not before.
    case thumbnails
    /// Linked texts and files that got another name in their folder. The book has them under the old one still.
    case renamed([FoundOriginal])
}

/// The pictures of one open book, with the facts of the book, for the app: those in a library (`BookPictures`) and those that are files (`BookFileSources`), with
/// the texts and parameter files that are linked.
public final class OpenBookPictures: Sendable {
    private let pictures: BookPictures
    private let files: BookFileSources
    private let facts: PictureFactJournal
    let store: PicturePreviewStore
    let originalStore: PictureOriginalStore
    private let thumbnails: BookThumbnails
    private let references = Mutex(References())
    let chosen = ChosenFolders()

    init(_ pictures: BookPictures, _ files: BookFileSources, _ facts: PictureFactJournal, _ store: PicturePreviewStore, _ renditions: PictureRenditions, _ originals: PictureOriginalStore) {
        (self.pictures, self.files, self.facts, self.store, originalStore) = (pictures, files, facts, store, originals)
        thumbnails = BookThumbnails(renditions) { [mailbox = pictures.mailbox] in mailbox.put(.thumbnails) }
    }

    private struct References {
        var all: [PictureReference] = []
        var files: [FileSource] = []
        var seen: Seen?
        struct Seen: Equatable { var photos: Data, project: Data?, place: PicturesPlace? }
    }

    /// The library pictures of a `photos.json`, by ID in order.
    static func references(in photos: Data, _ locations: SourceLocations? = nil) -> [PictureReference] {
        let entries = (try? PictureJSON(parsing: photos))?.object ?? [:]
        return entries.compactMap { id, entry in PictureLocator(entry: entry).map { PictureReference(id: id, locator: $0.on(thisMac: locations?.photos[id])) } }.sorted { $0.id < $1.id }
    }

    /// The book has these sources now (`photos.json` and `project.json`), and is there: called at its opening and after every change, one call after the other.
    /// Without a place, nothing is known of the files. Returns when the libraries have answered and the files were looked for, with the pictures that are others than before.
    @discardableResult
    public func follow(photos: Data, project: Data? = nil, at place: PicturesPlace? = nil) async -> Set<String> {
        let now = References.Seen(photos: photos, project: project, place: place)
        let before: (all: [PictureReference], files: [FileSource], seen: References.Seen?)? = references.withLock { references in
            guard references.seen != now else { return nil }
            defer { references.seen = now }
            return (references.all, references.files, references.seen)
        }
        guard let before else { return [] }
        if photos != before.seen?.photos, let entries = (try? PictureJSON(parsing: photos))?.object { facts.keep(only: Set(entries.keys)) }
        let all = photos == before.seen?.photos && place?.locations.photos == before.seen?.place?.locations.photos ? before.all : Self.references(in: photos, place?.locations)
        let files = place.map { FileSource.all(project: project, photos: photos, $0.locations) } ?? []
        async let ofLibraries = libraries(have: all, before: before.all)
        async let ofFiles = self.files(are: files, at: place, isSame: files == before.files && place == before.seen?.place)
        return await ofLibraries.union(ofFiles)
    }
    /// A synced version has been put in place, and with it other facts (`assets-meta.json`): those of pictures the book had are shown by them now. Called before `follow` is given the
    /// book that came with them. Returns the pictures that are others than before.
    @discardableResult
    public func take(facts file: Data?) async -> Set<String> {
        let others = facts.take(PictureFactJournal.read(file))
        guard !others.isEmpty else { return [] }
        let before = await reports(others)
        // Only what has become another picture asks its library or its file again.
        async let ofLibraries: Void = pictures.retry(others)
        async let ofFiles: Void = files.retry()
        _ = await (ofLibraries, ofFiles)
        return Set(await reports(others).filter { before[$0.key] != $0.value }.keys)
    }
    private func libraries(have now: [PictureReference], before: [PictureReference]) async -> Set<String> {
        guard now != before else { return [] }
        references.withLock { $0.all = now }
        let places = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0.locator) })
        for picture in now { if let old = places[picture.id], !old.isSamePicture(as: picture.locator) { facts.forget(picture.id) } }
        let shown = await pictures.states.mapValues(PictureReport.init)
        return Set(await pictures.open(now).filter { shown[$0.key] != PictureReport($0.value) }.keys)
    }
    private func files(are now: [FileSource], at place: PicturesPlace?, isSame: Bool) async -> Set<String> {
        guard !isSame, let place else { return [] }
        references.withLock { $0.files = now }
        let photos = now.filter { $0.kind == .photo }.map(\.id)
        let shown = await fileReports(photos)
        await files.open(now, at: place)
        return Set(await fileReports(photos).filter { shown[$0.key] != $0.value }.keys)
    }
    private func fileReports(_ ids: [String]) async -> [String: PictureReport] {
        await files.reports(ids)
    }

    /// The linked texts and parameter files, by key.
    public func linked() async -> [String: LinkedDocument] { await files.linked() }
    /// Returns when they are known as they are now, with those of which that cannot be said. Otherwise a file that was just written is known when the system has told of it.
    public func readLinked() async -> [UnreadLinked] { await files.readLinked() }

    /// Every picture, or of those asked for the ones the book still has.
    public func reports(_ ids: Set<String>? = nil) async -> [String: PictureReport] {
        let states = await pictures.states
        let all: [PictureReference] = references.withLock { $0.all }
        let given: [FileSource] = references.withLock { $0.files }
        let photos = given.filter { $0.kind == .photo && ids?.contains($0.id) ?? true }.map(\.id)
        return await all.reduce(into: fileReports(photos)) { reports, picture in
            guard ids?.contains(picture.id) ?? true else { return }
            reports[picture.id] = states[picture.id].map(PictureReport.init)
                ?? facts.fact(picture.id).map { PictureReport(recorded: $0, isStored: store.path($0.digest) != nil) }
        }
    }

    /// The files of the photos that are files and were found, by ID.
    func originals() async -> [String: URL] { await files.originals }
    /// The files that the book links.
    func linkedSources() -> [FileSource] { references.withLock { $0.files }.filter(\.isLinked) }
    /// Those of these pictures that are in a library.
    func library(_ ids: [String]) -> [PictureReference] {
        let asked = Set(ids)
        return references.withLock { $0.all }.filter { asked.contains($0.id) }
    }
    func revisions(of all: [PictureReference]) async -> [String: PictureRevisions] { await pictures.revisions(of: all) }
    /// See `PictureProvider.originals`.
    func makeOriginals(of all: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async {
        await pictures.originals(of: all, staging: staging, deliver: deliver)
    }
    /// The library of each picture that is in one.
    func providers() -> [String: PictureProviderKind] {
        let all: [PictureReference] = references.withLock { $0.all }
        return Dictionary(all.map { ($0.id, $0.locator.provider) }, uniquingKeysWith: { first, _ in first })
    }

    /// Every picture as a list shows it. The thumbnails that are not on disk yet are made, and told of (`OpenBookEvent.thumbnails`).
    public func details() async -> [String: PictureDetails] {
        let reports = await reports(), originals = await files.originals
        var details: [String: PictureDetails] = [:], sources: [(id: String, source: PictureRenditions.Source)] = []
        for (id, report) in reports {
            let fact = report.fact.flatMap { try? PictureJSON(parsing: $0) }.flatMap(PictureFact.init(json:))
            var own = PictureDetails(report, fact)
            // Of a picture that is pending the fact is no more than its size.
            if report.state != .pending, let fact, let source = PictureRenditions.Source(preview: fact.digest, in: store) {
                own.isDrawn = true
                own.original = source.file
                sources.append((id, source))
            }
            if report.state == .available, let file = originals[id] { own.original = file }
            details[id] = own
        }
        for (id, file) in await thumbnails.files(sources) { details[id]?.thumbnail = file }
        return details
    }

    /// For a sync that is about to read the book, which has all that was learned when this returns.
    public func forSync() async -> PicturesForSync {
        await flush()
        var all = PicturesForSync()
        all.files = await files.digests()
        let states = await pictures.states
        for picture in references.withLock({ $0.all }) {
            // One whose newer preview is on its way has an older fact, which says nothing of what the library shows.
            guard case .shown(let shown)? = states[picture.id], !shown.isOutOfDate, let fact = facts.fact(picture.id) else { continue }
            all.marks[picture.id] = try? PicturesForSync.Marks(shown.fact.facts.extra, picture.locator.provider)
            guard let key = shown.fact.revisions?.contentKey, fact.revisions?.contentKey == key, store.path(fact.digest) != nil else { continue }
            all.keys[picture.id] = PictureHash.sha256(key)
        }
        return all
    }
    /// Those of these linked texts and parameter files, by key with their path, that were looked for there and cannot be read. A new one is waited for a moment.
    public func unreadable(_ linked: [String: String]) async -> Set<String> { await files.unreadable(linked) }
    public var previews: PicturePreviews { PicturePreviews(store: store) }

    /// For one consumer. Ends with `close`.
    public var events: AsyncStream<OpenBookEvent> {
        let events = pictures.events
        return AsyncStream {
            for await event in events {
                switch event {
                case .changed(let changes): return .changed(changes.pictures)
                case .progress(let progress): return .progress(progress)
                case .linked(let keys): return .linked(keys)
                case .thumbnails: return .thumbnails
                case .renamed(let found): return .renamed(found)
                case .status: continue
                }
            }
            return nil
        }
    }

    public func retry() async {
        async let libraries: Void = pictures.retry()
        async let own: Void = files.retry()
        async let small: Void = thumbnails.retry()
        _ = await (libraries, own, small)
    }
    /// Has their libraries hand these photos over anew, whatever is stored.
    public func refresh(_ ids: Set<String>) async { await pictures.refresh(ids) }
    /// While the user drags or types, the pages stay as they are.
    public func setEditing(_ editing: Bool) async {
        await pictures.setEditing(editing)
        await files.setEditing(editing)
    }
    /// Returns when all that was learned is with the book.
    public func flush() async {
        await files.flush()
        await facts.flush()
    }
    public func close() async {
        await pictures.close()
        await files.close()
        await thumbnails.close()
        await facts.flush()
    }

    /// What its library, or its file, says of a picture: title, caption, credit, altText.
    func provided(_ id: String) -> [String: String] { facts.fact(id)?.facts.provided ?? [:] }
    /// The digest of what a picture held last.
    func known(_ id: String) -> String? { facts.fact(id)?.digest }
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
