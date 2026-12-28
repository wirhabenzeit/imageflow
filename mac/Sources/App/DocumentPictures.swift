import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookDocument
import ImageFlowEditing
import ImageFlowPhotosLibrary
import ImageFlowPictures
import ImageFlowSyncSchedule

extension PictureLibraries {
    /// The libraries of the app, for all its books. The previews and the plugin's bridge file are where 1.0 keeps them; checks name another folder for both.
    /// A check that names none gets one of its own, never the user's.
    @MainActor
    static func ofApp(_ launch: DocumentLaunch, work: URL) throws -> PictureLibraries {
        let isCheck = CheckMode.isOn, other = isCheck ? CheckMode.environment["IMAGEFLOW_USER_DATA"].flatMap { $0.isEmpty ? nil : $0 } : nil
        let userData = other.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? (isCheck ? work.appendingPathComponent("user", isDirectory: true) : nil) ?? launch.userData
        let staging = work.appendingPathComponent("pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "native"
        // What can be made again is the system's to clear and no part of a backup. An app that was given a folder keeps all of it there.
        let caches = isCheck || launch.hasOwnFolder ? nil : PreviewCache.folder("pictures", ofTests: "")
        if let caches { adopt(["renditions", "originals"], of: userData, in: caches) }
        return try PictureLibraries(Options(userData: userData, staging: staging, version: version, looksUpPlaces: !isCheck, caches: caches), photos: PhotosLibrarySource(PhotosLibraries.shared))
    }

    /// Until 1.2 these were in `<userData>/Cache`, where the Electron app has them. The release build, which replaces that app, takes them along once, so the
    /// thumbnails and what was fetched for print are there at once. A development build leaves them to the Electron app beside it.
    private static func adopt(_ names: [String], of userData: URL, in caches: URL) {
        guard CheckMode.isRelease else { return }
        let files = FileManager.default
        for name in names {
            let old = userData.appendingPathComponent("Cache/" + name, isDirectory: true), new = caches.appendingPathComponent(name, isDirectory: true)
            guard files.fileExists(atPath: old.path) else { continue }
            try? files.createDirectory(at: caches, withIntermediateDirectories: true)
            // On another volume this would copy gigabytes at launch: there they are made again.
            let volume = { (url: URL) in try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject }
            if !files.fileExists(atPath: new.path), let one = volume(old), one == volume(caches), (try? files.moveItem(at: old, to: new)) != nil { continue }
            // Some gigabytes, at worst: not while the app starts.
            Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }
        }
    }
}

/// The pictures of an open book, in a library or in files, and its linked texts and parameter files. They follow the book as it is edited, and what is learned of
/// them is written into it.
@MainActor
final class DocumentPictures {
    nonisolated static let factsFile = "assets-meta.json"

    let libraries: PictureLibraries
    /// These are others than they were, or shown differently.
    var onChange: ((Set<String>) -> Void)?
    /// These linked texts and parameter files hold something else now, or cannot be read any more, or can again: by key, as `markdown:<id>`.
    var onLinkedChange: ((Set<String>) -> Void)?
    /// Something that a list of them shows is another one, a thumbnail included.
    var onStripChange: (() -> Void)?
    /// These linked texts and files have another name in their folder now.
    var onRenamed: (([FoundOriginal]) -> Void)?
    /// The pictures and files of the book that was just opened, or of a version that came from outside, were looked for.
    var onFollowed: (() -> Void)?
    /// How many of the previews on their way are here; nil once there are none.
    var onProgress: ((PictureProgress?) -> Void)? { didSet { onProgress?(progress) } }
    private(set) var progress: PictureProgress?

    private let own: OpenBookPictures
    private var following: [Task<Void, Never>] = []
    private var haveAnswered = false, hasLooked = false

    /// `facts`: the book's `assets-meta.json` as it is now.
    init(_ session: BookSession, _ queue: EditQueue, facts: Data?, libraries: PictureLibraries) {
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
                        Task.detached(priority: .background) { libraries.prune() }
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
                        onProgress?(next)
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
        let before = turn
        let task = Task { [weak self, own, session] in
            await before?.value
            let facts = await Self.facts(in: session.current.snapshot.folder), changed = await own.take(facts: facts)
            self?.told(changed)
        }
        turn = task
        await task.value
    }
    static func facts(in folder: URL) async -> Data? { await Task.detached { try? Data(contentsOf: folder.appendingPathComponent(factsFile)) }.value }

    /// For the engine that syncs the book. `cover`: as `AppPictures` has it.
    func forSync(cover: @escaping @Sendable () async -> Data?) -> AppPictures { AppPictures(own, cover: cover) }

    /// One at a time, each with the latest book.
    private func follow() async {
        let before = turn
        let task = Task { [weak self, own, session] in
            await before?.value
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
        }
        turn = task
        await task.value
    }
    private func told(_ changed: Set<String>) {
        guard !changed.isEmpty else { return }
        onChange?(changed)
        stripChanged()
    }
    private var turn: Task<Void, Never>?
    private let session: BookSession
    private var latest: FollowerBook?
    private var place: PicturesPlace?
    static func place(of session: BookSession) async -> PicturesPlace {
        // One that is open read-only has no id, and keeps nothing.
        let state = await session.bookID == nil ? nil : session.stateFolder
        return await PicturesPlace(folder: session.current.snapshot.folder, approvals: session.approvals, state: state)
    }

    /// Returns when the libraries have answered and the files were looked for the first time, or after `limit`: until then the pictures are as the book has them.
    func firstAnswer(within limit: Duration = .seconds(2)) async {
        let end = ContinuousClock.now + limit
        while !haveAnswered, .now < end, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
    func reports(_ ids: Set<String>? = nil) async -> [String: PictureReport] { await own.reports(ids) }
    /// Every picture as a list shows it.
    func details() async -> [String: PictureDetails] {
        // The panels ask with every edit, and all of the pictures' facts are read for it.
        if let known { return known }
        let before = changes, details = await own.details()
        if before == changes { known = details }
        return details
    }
    private var known: [String: PictureDetails]?, changes = 0
    private func stripChanged() {
        (known, changes) = (nil, changes + 1)
        onStripChange?()
    }
    /// Every picture as the pages of the book draw it.
    func forPages() async -> [String: PagePicture] { await own.forPages() }
    func printOriginals(of ids: Set<String>, into folder: URL, progress: @escaping @Sendable (Int, Int) -> Void) async -> [String: PrintOriginal] {
        await own.printOriginals(of: ids, into: folder, progress: progress)
    }
    /// The linked texts and parameter files, by key.
    func linked() async -> [String: LinkedDocument] { await own.linked() }
    /// What these files would be in the book, as it is now (`FileImport`).
    func looking(at paths: [String], as kind: FileSource.Kind? = nil, links: Bool, isExplicit: Bool, accept: [String], in book: BookSnapshot) async -> FileImport {
        await own.looking(at: paths, as: kind, links: links, isExplicit: isExplicit, accept: accept, project: book.project, photos: book.photos, folder: book.folder)
    }
    /// The file at `path` for a source, by key. Throws why it cannot be one.
    func located(_ key: String, at path: String, accept: [String]) async throws -> FoundOriginal { try await own.located(key, at: path, accept: accept, place: Self.place(of: session)) }
    /// The missing originals that are in a folder, and the names of those with several matches.
    func originals(in folder: String, of book: BookSnapshot) async -> (found: [FoundOriginal], ambiguous: [String]) {
        await own.originals(in: folder, mirrored: BookMirror.digests(in: book.folder), project: book.project, photos: book.photos, place: Self.place(of: session))
    }
    /// The originals of all that is not in the book's folder, for a copy that is to have them (`OpenBookPictures.collect`).
    func collect(into staging: URL, in book: URL, progress: @escaping @Sendable (Int, Int) -> Void) async throws -> [CollectedOriginal] {
        await turn?.value
        return try await own.collect(into: staging, mirrored: { BookMirror.copy(of: $0, in: book)?.contents }, progress: progress)
    }
    /// Those of the folders chosen for this book before, and which of these are too large to look in (`OpenBookPictures`).
    func originalsInChosenFolders() async -> (found: [FoundOriginal], tooLarge: [String]) {
        let book = await session.current.snapshot, folder = book.folder
        return await own.originalsInChosenFolders(mirrored: { BookMirror.digests(in: folder) }, project: book.project, photos: book.photos, place: Self.place(of: session))
    }
    /// The originals that Copy into Book copies (`BookCopies`).
    func copies(of keys: Set<String>?, in book: BookSnapshot, into folder: URL, progress: @escaping @Sendable (Int, Int) -> Void) async -> BookCopies {
        await own.copies(of: keys, project: book.project, photos: book.photos, place: Self.place(of: session), mirrored: { BookMirror.copy(of: $0, in: book.folder)?.contents }, into: folder, progress: progress)
    }
    /// Which of them it could not read now.
    func unreachable(of keys: Set<String>?, in book: BookSnapshot) async -> [UnreachableOriginal] {
        await own.unreachable(of: keys, project: book.project, photos: book.photos, place: Self.place(of: session), mirrored: { BookMirror.copy(of: $0, in: book.folder)?.contents })
    }
    /// Looks again, and asks again for what could not be had.
    func retry() { Task { [own] in await own.retry() } }
    /// Has their libraries hand these photos over anew.
    func refresh(_ ids: Set<String>) { Task { [own] in await own.refresh(ids) } }
    private(set) var isEditing = false
    /// While the user edits in the page, no change is told.
    func setEditing(_ editing: Bool) {
        isEditing = editing
        let before = editingTold
        editingTold = Task { [own] in
            await before?.value
            await own.setEditing(editing)
        }
    }
    private var editingTold: Task<Void, Never>?

    /// The book is closed.
    func close() {
        for task in following { task.cancel() }
        (following, onChange, onLinkedChange, onStripChange, onProgress, onRenamed, onFollowed) = ([], nil, nil, nil, nil, nil, nil)
        Task { [own] in await own.close() }
    }
}
