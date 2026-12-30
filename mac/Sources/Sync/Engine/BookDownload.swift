import Foundation
import ImageFlowBook
import ImageFlowBookCore
import ImageFlowBookRules

/// Makes a book of this Mac of one that is only on the remote (`cloneFromRemote` of desktop/sync-engine.ts). It is a synced book from its first moment: opened, it goes on where
/// the remote is. Its originals stay there until they are asked for (`SyncEngine.fetchOriginals`).
///
/// `SyncRemote.library` lists the books, with `cover(of:)` and `mac(of:)`.
public struct BookDownload: Sendable {
    public enum Failure: Error, Equatable, LocalizedError {
        /// The remote has no such book, or its versions have not arrived.
        case notThere
        /// A commit or a file has not arrived, or another Mac is still sending it. Trying later helps, and goes on with what was downloaded.
        case arriving
        case nameTaken(URL)
        /// What was downloaded is not the book that the version names.
        case differs

        public var errorDescription: String? {
            switch self {
            case .notThere: return "The book is not in the sync storage."
            case .arriving: return "The book has not arrived in the sync storage completely. Try again later."
            case .nameTaken(let place): return "“\(place.lastPathComponent)” exists already. Choose another name."
            case .differs: return "The book could not be downloaded correctly. Try again."
            }
        }
    }
    let remote: SyncRemote, account: String?, locations: BookLocations, staging: URL

    /// `staging`: a folder of the app's own, for what is downloaded before there is a book. It is kept when a download fails, so that the next one goes on with it.
    public init(from remote: SyncRemote, account: String? = nil, locations: BookLocations, staging: URL) { (self.remote, self.account, self.locations, self.staging) = (remote, account, locations, staging) }

    /// A name for the folder of a book with this title, without what a file name cannot have (`downloadName`).
    public static func name(for title: String) -> String {
        var name = String(String.UnicodeScalarView(title.precomposedStringWithCanonicalMapping.unicodeScalars.map { scalar -> Unicode.Scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || "/:\\".unicodeScalars.contains(scalar) ? "-" : scalar
        }))
        name = String(name.drop { $0.isWhitespace || $0 == "." || $0 == "-" })
        // As short as the names of a volume need it, which count bytes.
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? "Untitled" : name) + ".imageflow"
    }

    /// Downloads the latest version of a book and makes it a book at `folder`, where nothing is yet. At any time there is no book at `folder`, or a whole one that syncs. If the remote has
    /// several versions, the first sync of the book joins them.
    ///
    /// Throws `SyncRemoteError.bookDeleted` for one that was deleted from sync, `BookError.stillThere` with its place when this Mac has the book, and `BookError.mayReturn` when that may
    /// be on a disk that is not connected.
    ///
    /// `templates`: when supplied, the compiled template of the version comes too, so that a device without a compiler can show the book at once.
    public func download(_ bookID: String, to folder: URL, previews: (any SyncPictures)? = nil, templates: (any SyncTemplateBundles)? = nil, progress: (@Sendable (SyncProgress) async -> Void)? = nil) async throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw Failure.nameTaken(folder) }
        let remoteID = try await remote.identity(), commits = try await remote.commits(bookID), tips = CommitHeader.tips(of: commits)
        let deletion = commits.isEmpty ? try await remote.deletionMarker(bookID) : try await remote.tombstone(bookID)
        if deletion != nil { throw SyncRemoteError.bookDeleted }
        guard let tip = tips.last else { throw Failure.notThere }
        if SyncEngine.isArriving(tips, commits) { throw Failure.arriving }
        let blob: StateBlob, revision: String
        do {
            guard let bytes = try await remote.blob(.content(bookID, digest: tip.stateDigest)) else { throw Failure.arriving }
            blob = try StateBlob.read(Array(bytes), digest: tip.stateDigest)
            revision = try blob.revision(for: tip)
        } catch SyncRemoteError.damaged { throw Failure.arriving }

        let own = staging.appendingPathComponent(bookID, isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var files: [String: String] = [:]
        for (path, digest) in blob.content.entries { files[path] = digest.string }
        try await fetch(Set(files.values), of: bookID, to: own, progress)
        // They only make the photos visible at once, also without a network: the first sync gets what is missing.
        if let previews { await fetch(previews, of: blob, bookID) }
        if let templates { await fetchTemplateBundle(TemplateTransfer(templates), of: files, bookID, from: own) }

        let made = PortableManifests.adopted(project: blob.project, photos: blob.photos, here: nil)
        let manifests = try LegacySchema.load(project: JSONText.file(made.project), photos: JSONText.file(made.photos))
        let facts = JObject(PulledFacts.merged(photos: blob.photos, here: nil, remote: blob.facts, keepLocal: []).compactMap { id, fact in fact.map { (id, .object($0)) } })
        var record = SyncedRecord(commitId: tip.commitID, bookId: bookID, bookStateRevision: revision, stateDigest: tip.stateDigest)
        for (id, digest) in PushedFacts.digests(blob.facts) { record.photoDigests[id.text] = digest }
        var book = DownloadedBook(id: bookID, project: Data(JSONText.file(manifests.project)), photos: Data(JSONText.file(manifests.photos)),
                                  facts: facts.isEmpty ? nil : Data(JSONText.file(JObject([("version", .number(1)), ("assets", .object(facts))]))),
                                  files: files, staged: own, remoteID: remoteID, account: account, record: record)
        // Like the previews: a book whose linked texts have not arrived is whole.
        book.mirror = try await MirrorReadings.copies(of: blob, bookID, remote)
        try Task.checkCancellation()
        try await book.make(at: folder, locations: locations, ownedFiles: LocalBook.ownedFiles) { saved in
            guard try LocalBook.state(saved).revision == revision else { throw Failure.differs }
        }
        try? FileManager.default.removeItem(at: own)
    }

    private func fetch(_ digests: Set<String>, of bookID: String, to folder: URL, _ progress: (@Sendable (SyncProgress) async -> Void)?) async throws {
        var done = 0
        await progress?(SyncProgress(done: 0, total: digests.count))
        try await withThrowingTaskGroup(of: Void.self) { group in
            var waiting = digests.sorted().makeIterator()
            func next() {
                guard let digest = waiting.next() else { return }
                group.addTask { [remote] in
                    let place = folder.appendingPathComponent(digest)
                    // Of an earlier try.
                    if FileManager.default.fileExists(atPath: place.path) {
                        if try await SyncDigest.of(file: place) == digest { return }
                        try FileManager.default.removeItem(at: place)
                    }
                    do { guard try await remote.download(.content(bookID, digest: digest), to: place) else { throw Failure.arriving } } catch SyncRemoteError.damaged { throw Failure.arriving }
                }
            }
            for _ in 0..<6 { next() }
            while try await group.next() != nil {
                done += 1
                await progress?(SyncProgress(done: done, total: digests.count))
                next()
            }
        }
    }
    /// `files`: those of the version, by their path, which are in `folder` by their digest. A remote may lack the bundle or have it damaged, and the book is whole without it: then its first sync asks again.
    private func fetchTemplateBundle(_ templates: TemplateTransfer, of files: [String: String], _ bookID: String, from folder: URL) async {
        let prefix = "template/", template = Dictionary(uniqueKeysWithValues: files.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) })
        guard !template.isEmpty, let hash = await templates.hash(of: template, { _, digest in try? Data(contentsOf: folder.appendingPathComponent(digest)) }) else { return }
        try? await templates.fetch(hash, of: bookID, from: remote)
    }
    private func fetch(_ pictures: any SyncPictures, of blob: StateBlob, _ bookID: String) async {
        let previews = blob.previews, wanted = await pictures.withoutPreview(Set(previews.entries.map(\.key))).sorted()
        await withTaskGroup(of: Void.self) { group in
            var waiting = wanted.makeIterator()
            func next() {
                guard !Task.isCancelled, let digest = waiting.next() else { return }
                group.addTask { [remote] in
                    guard let preview = previews[digest], let key = try? BlobKey.proxy(bookID, originalDigest: digest, ext: preview.type.rawValue),
                          let bytes = try? await remote.blob(key, sha256: preview.sha256) else { return }
                    await pictures.keep(SyncPreview(bytes: bytes, type: preview.type), of: digest)
                }
            }
            for _ in 0..<6 { next() }
            while await group.next() != nil { next() }
        }
    }
}
