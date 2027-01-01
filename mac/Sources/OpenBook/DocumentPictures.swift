import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowEditing
import ImageFlowPictures
import ImageFlowSyncSchedule

/// What a window is told of the pictures of its book (`DocumentPictures.observe`).
@MainActor
public struct PicturesObserver {
    /// Something that a list of them shows is another one, a thumbnail included.
    public var onStripChange: (() -> Void)?
    /// How many of the previews on their way are here; nil once there are none.
    public var onProgress: ((PictureProgress?) -> Void)?

    public init() {}
}

/// The pictures of an open book, in a library or in files, and its linked texts and parameter files. They follow the book as it is edited, and what is learned of
/// them is written into it.
@MainActor
public final class DocumentPictures {
    nonisolated public static let factsFile = "assets-meta.json"

    public let libraries: PictureLibraries
    /// These are others than they were, or shown differently.
    public var onChange: ((Set<String>) -> Void)?
    /// These linked texts and parameter files hold something else now, or cannot be read any more, or can again: by key, as `markdown:<id>`.
    public var onLinkedChange: ((Set<String>) -> Void)?
    private let observers = Observers<PicturesObserver>()
    /// Attaches a list of them, or what shows how many are on their way. Each is told until its token is cancelled or gone, and how far they are at once.
    public func observe(_ observer: PicturesObserver) -> ObservationToken {
        observer.onProgress?(progress)
        return observers.add(observer)
    }
    /// These linked texts and files have another name in their folder now.
    public var onRenamed: (([FoundOriginal]) -> Void)?
    /// The pictures and files of the book that was just opened, or of a version that came from outside, were looked for.
    public var onFollowed: (() -> Void)?
    /// How many of the previews on their way are here; nil once there are none.
    public private(set) var progress: PictureProgress?

    private let own: OpenBookPictures
    private var following: [Task<Void, Never>] = []
    private var haveAnswered = false, hasLooked = false

    /// `facts`: the book's `assets-meta.json` as it is now.
    public init(_ session: BookSession, _ queue: EditQueue, facts: Data?, libraries: PictureLibraries) {
        self.libraries = libraries
        self.session = session
        let own = libraries.open(facts: facts, mirror: { [weak session] readings, linked in
            await session?.record(mirror: readings.map { MirrorReading(key: $0.key, path: $0.path, contents: $0.contents) }, linked: linked)
        }) { [weak session] in await session?.record(pictureFacts: $0) }
        self.own = own
        session.waitBeforeClosing { [weak own] in await own?.flush() }
        let books = queue.follow()
        following = [
            Task { [weak self] in
                for await book in books {
                    guard let self, !Task.isCancelled else { return }
                    latest = book
                    await follow()
                    if !haveAnswered {
                        haveAnswered = true
                        // Its previews are known to be in use now.
                        Task(priority: .background) { await offMain(priority: .background) { libraries.prune() } }
                    }
                }
            },
            Task { [weak self, events = own.events] in
                for await event in events {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .changed(let changed): told(changed)
                    case .linked(let keys):
                        onLinkedChange?(keys)
                        stripChanged()
                    case .thumbnails: stripChanged()
                    case .renamed(let found): onRenamed?(found)
                    case .progress(let next):
                        progress = next
                        observers.each { $0.onProgress?(next) }
                    }
                }
            },
            // The book is elsewhere, or other files are allowed to it.
            Task { [weak self] in
                for await _ in session.durability {
                    let place = await Self.place(of: session)
                    guard let self, !Task.isCancelled else { return }
                    if self.place != nil, place != self.place { await follow() }
                }
            },
            Task { [weak self] in
                for await event in session.events {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .moved, .found: await follow()
                    case .pictureFacts: await takeFacts()
                    case .mirror(let keys):
                        onLinkedChange?(keys)
                        stripChanged()
                    default: break
                    }
                }
            },
        ]
    }
    /// A synced version brought facts of its pictures.
    private func takeFacts() async {
        await turn.add { [weak self, own, session] in
            let facts = await Self.facts(in: session.current.snapshot.folder), changed = await own.take(facts: facts)
            self?.told(changed)
        }.value
    }
    public static func facts(in folder: URL) async -> Data? { await offMain { try? Data(contentsOf: folder.appendingPathComponent(factsFile)) } }

    /// For the engine that syncs the book. `cover`: as `AppPictures` has it.
    public func forSync(cover: @escaping @Sendable () async -> Data?) -> AppPictures { AppPictures(own, cover: cover) }

    /// One at a time, each with the latest book.
    private func follow() async {
        await turn.add { [weak self, own, session] in
            let place = await Self.place(of: session)
            guard let self, let latest, !following.isEmpty else { return }
            self.place = place
            let changed = await own.follow(photos: latest.photos, project: latest.project, at: place)
            told(changed)
            // Linked texts and files that were looked for the first time are told of by nobody else.
            if changed.isEmpty { stripChanged() }
            if !hasLooked || latest.needsReload {
                hasLooked = true
                onFollowed?()
            }
        }.value
    }
    private func told(_ changed: Set<String>) {
        guard !changed.isEmpty else { return }
        onChange?(changed)
        stripChanged()
    }
    private var turn = OneByOne()
    private let session: BookSession
    private var latest: FollowerBook?
    private var place: PicturesPlace?
    public static func place(of session: BookSession) async -> PicturesPlace {
        // One that is open read-only has no id, and keeps nothing.
        let state = await session.bookID == nil ? nil : session.stateFolder
        return await PicturesPlace(folder: session.current.snapshot.folder, locations: session.sourceLocations, state: state)
    }

    /// Returns when the libraries have answered and the files were looked for the first time, or after `limit`: until then the pictures are as the book has them.
    public func firstAnswer(within limit: Duration = .seconds(2)) async {
        let end = ContinuousClock.now + limit
        while !haveAnswered, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
    public func reports(_ ids: Set<String>? = nil) async -> [String: PictureReport] { await own.reports(ids) }
    /// Every picture as a list shows it.
    public func details() async -> [String: PictureDetails] {
        // The panels ask with every edit, and all of the pictures' facts are read for it.
        if let known { return known }
        let before = changes, details = await own.details()
        if before == changes { known = details }
        return details
    }
    private var known: [String: PictureDetails]?, changes = 0
    private func stripChanged() {
        (known, changes) = (nil, changes + 1)
        observers.each { $0.onStripChange?() }
    }
    /// Every picture as the pages of the book draw it.
    public func forPages() async -> [String: PagePicture] { await own.forPages() }
    public func printOriginals(of ids: Set<String>, into folder: URL, progress: @escaping @Sendable (Int, Int) -> Void) async -> [String: PrintOriginal] {
        await own.printOriginals(of: ids, into: folder, progress: progress)
    }
    /// The linked texts and parameter files, by key.
    public func linked() async -> [String: LinkedDocument] { await own.linked() }
    /// Returns when the linked texts and parameter files of the book are known as they are now, also one that was linked or written a moment ago, with those of which that cannot be said.
    public func readLinked() async -> [UnreadLinked] {
        await keepUp()
        return await own.readLinked()
    }
    /// Returns when the pictures and files are those of the book as it is now: otherwise they follow an edit a moment later.
    public func keepUp() async {
        await turn.add { [weak self, own, session] in
            let book = await session.current.snapshot, changed = await own.follow(photos: book.photos, project: book.project, at: Self.place(of: session))
            self?.told(changed)
        }.value
    }
    /// What these files would be in the book, as it is now (`FileImport`).
    public func looking(at paths: [String], as kind: FileSource.Kind? = nil, links: Bool, isExplicit: Bool, accept: [String], in book: BookSnapshot) async -> FileImport {
        await own.looking(at: paths, as: kind, links: links, isExplicit: isExplicit, accept: accept, project: book.project, photos: book.photos, place: Self.place(of: session))
    }
    /// The file at `path` for a source, by key. Throws why it cannot be one.
    public func located(_ key: String, at path: String, accept: [String]) async throws -> FoundOriginal { try await own.located(key, at: path, accept: accept, place: Self.place(of: session)) }
    /// The missing originals that are in a folder, and the names of those with several matches.
    public func originals(in folder: String, of book: BookSnapshot) async -> (found: [FoundOriginal], ambiguous: [String]) {
        await own.originals(in: folder, mirrored: BookMirror.digests(in: book.folder), project: book.project, photos: book.photos, place: Self.place(of: session))
    }
    /// The originals of all that is not in the book's folder, for a copy that is to have them (`OpenBookPictures.collect`).
    public func collect(into staging: URL, in book: URL, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [CollectedOriginal] {
        await turn.ended()
        return try await own.collect(into: staging, mirrored: { BookMirror.copy(of: $0, in: book)?.contents }, progress: progress)
    }
    /// Those of the folders chosen for this book before, and which of these are too large to look in (`OpenBookPictures`).
    public func originalsInChosenFolders() async -> (found: [FoundOriginal], tooLarge: [String]) {
        let book = await session.current.snapshot, folder = book.folder
        return await own.originalsInChosenFolders(mirrored: { BookMirror.digests(in: folder) }, project: book.project, photos: book.photos, place: Self.place(of: session))
    }
    /// The originals that Copy into Book copies (`BookCopies`).
    public func copies(of keys: Set<String>?, in book: BookSnapshot, into folder: URL, progress: @escaping @Sendable (Int, Int) -> Void) async -> BookCopies {
        await own.copies(of: keys, project: book.project, photos: book.photos, place: Self.place(of: session), mirrored: { BookMirror.copy(of: $0, in: book.folder)?.contents }, into: folder, progress: progress)
    }
    /// Which of them it could not read now.
    public func unreachable(of keys: Set<String>?, in book: BookSnapshot) async -> [UnreachableOriginal] {
        await own.unreachable(of: keys, project: book.project, photos: book.photos, place: Self.place(of: session), mirrored: { BookMirror.copy(of: $0, in: book.folder)?.contents })
    }
    /// Looks again, and asks again for what could not be had.
    public func retry() { Task { [own] in await own.retry() } }
    /// Has their libraries hand these photos over anew.
    public func refresh(_ ids: Set<String>) { Task { [own] in await own.refresh(ids) } }
    /// Whose pages the user edits in, each window's for itself.
    private var editors: Set<ObjectIdentifier> = []
    public var isEditing: Bool { !editors.isEmpty }
    /// While the user edits in the page of a window, no change is told. `editor`: which one; it says so too when it goes.
    public func setEditing(_ isEditingThere: Bool, in editor: AnyObject) {
        let wasEditing = isEditing
        if isEditingThere { editors.insert(ObjectIdentifier(editor)) } else { editors.remove(ObjectIdentifier(editor)) }
        guard isEditing != wasEditing else { return }
        let editing = isEditing
        editingTold.add { [own] in await own.setEditing(editing) }
    }
    private var editingTold = OneByOne()

    /// The book is closed.
    public func close() {
        for task in following { task.cancel() }
        (following, onChange, onLinkedChange, onRenamed, onFollowed) = ([], nil, nil, nil, nil)
        observers.removeAll()
        Task { [own] in await own.close() }
    }
}
