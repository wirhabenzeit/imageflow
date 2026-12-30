/// What came of reading one of the book's files for a snapshot.
public enum FileReading: Equatable, Sendable {
    /// The SHA-256 of its bytes.
    case digest(String)
    /// There is nothing at the path.
    case missing
    /// There is a symbolic link at the path, and nothing where it leads. Emacs keeps one, `.#index.tsx`, beside a file with
    /// unsaved changes.
    case danglingLink
    /// Anything else that gave no bytes: no permission, a link in a circle or out of the book, a text or file over the size
    /// the app reads.
    case unreadable
}

/// A book as it is on this Mac, ready to be compared with a remote and to be sent (`captureBookState` of
/// desktop/revisions.ts, without the disk).
public struct SyncState {
    /// As `LegacySchema` reads them.
    public let project: JObject, photos: JObject
    /// The digest of every text and file in the book that it refers to, and of every template file.
    public let content: JObject
    /// Texts and files the book refers to that are not on this Mac. The revision leaves them out.
    public let missing: [String]
    public let revision: String
    /// The same state in the form a merge of 1.0.0-beta.32 named it (`StateRevision.ofBetaMerge`).
    public let betaMergeRevision: String

    /// The texts and files a book holds itself, each once: strings, or records that are not `linked`. They are what a caller
    /// has to read, with every file of `template/`; what nothing refers to, and Undo may bring back, is no part of the book.
    public static func ownedFiles(of project: JObject) -> [String] {
        let references = ["texts", "files"].flatMap { project.object($0)?.allValues ?? [] }
        let paths = references.compactMap { reference in reference.string ?? reference.object.flatMap { $0["linked"]?.bool == true ? nil : $0.string("path") } }
        return unique(paths.map(ExactString.init)).map(\.text)
    }

    /// `files`: what reading each of `ownedFiles` gave, `template`: every file of the template. Throws when one could not be
    /// read, or was left out: without it the book would look as if it had been removed.
    ///
    /// The caller has to tell a link without a target (`.danglingLink`) from a file that is not there (`.missing`). Such a
    /// link in the template is no part of the book, and the revision is the same without it. A file of the template that is
    /// missing was listed a moment ago, so the template is just being changed: that throws. Of a text or file both mean that
    /// it is missing here.
    public init(_ manifests: LegacyBook, files: [ExactString: FileReading], template: [ExactString: FileReading]) throws {
        project = manifests.project
        photos = manifests.photos
        let content = JObject()
        var missing: [String] = [], unreadable: [String] = []
        for path in Self.ownedFiles(of: manifests.project) {
            switch files[ExactString(path)] {
            case .digest(let digest)?: content[path] = .string(digest)
            case .missing?, .danglingLink?: missing.append(path)
            case .unreadable?, nil: unreadable.append(path)
            }
        }
        for (path, reading) in template {
            switch reading {
            case .digest(let digest): content[path.text] = .string(digest)
            case .danglingLink: break
            case .missing, .unreadable: unreadable.append(path.text)
            }
        }
        if !unreadable.isEmpty { throw SnapshotRefused.unreadable(unreadable.sorted(by: precedes)) }
        self.content = content
        self.missing = missing.sorted(by: precedes)
        revision = try StateRevision.of(project: project, photos: photos, content: content)
        betaMergeRevision = try StateRevision.ofBetaMerge(project: project, photos: photos, content: content)
    }

    /// The state as this Mac's side of a merge.
    public var portable: BookVersion {
        let manifests = PortableManifests.portable(project: LegacySchema.withFormat(project, photos), photos: photos)
        return BookVersion(project: manifests.project, photos: manifests.photos, content: content)
    }

    /// The snapshot to send of this state, checked as `checkPublishable` of desktop/sync-engine.ts does. `parents` are the
    /// snapshots it follows. A text that is missing here is refused where one of them has it; one that no parent has is
    /// missing everywhere already, and refusing it would stop the book from ever syncing.
    public func snapshot(following parents: [StateBlob], assetsMeta: JObject = StateBlob.noFacts, originals: OrderedMap<OriginalBlob> = OrderedMap(), named: OrderedMap<NamedOriginal>? = nil,
                         previews: OrderedMap<PreviewBlob> = OrderedMap(), mirror: JObject? = nil) throws -> (blob: StateBlob, bytes: [UInt8], digest: String) {
        let lost = missing.filter { path in parents.contains { $0.content.has(path) } }
        if !lost.isEmpty { throw SnapshotRefused.missing(lost) }
        let book = portable
        let blob = StateBlob(project: book.project, photos: book.photos, content: content, assetsMeta: assetsMeta, originals: originals, named: named, previews: previews, mirror: mirror)
        let (bytes, digest) = try blob.encoded()
        guard Self.givesBack(bytes, digest, revision) else { throw SnapshotRefused.notReadBack }
        return (blob, bytes, digest)
    }
    /// Whether the stored bytes give the book its commit will name, both as they are and as a Mac writes them that has
    /// nothing of the book: a commit that does not would be refused by every Mac.
    private static func givesBack(_ bytes: [UInt8], _ digest: String, _ revision: String) -> Bool {
        guard let read = try? StateBlob.read(bytes, digest: digest), let own = try? read.revision(named: revision), sameBytes(own, revision) else { return false }
        let adopted = PortableManifests.adopted(project: read.project, photos: read.photos, here: nil)
        guard let photos = try? LegacySchema.parsePhotos(.object(adopted.photos)), let project = try? LegacySchema.parseProject(.object(adopted.project)),
              let written = try? LegacySchema.load(project: JSONText.file(LegacySchema.withFormat(project, photos)), photos: JSONText.file(photos)) else { return false }
        return (try? StateRevision.of(project: written.project, photos: written.photos, content: read.content)).map { sameBytes($0, revision) } ?? false
    }
}
