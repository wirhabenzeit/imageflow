/// The original of a photo the book holds: `books/<bookId>/originals/<digest><ext>`.
public struct OriginalBlob: Equatable, Sendable {
    public let digest: String, ext: String
    public init(digest: String, ext: String) { self.digest = digest; self.ext = ext }
}
/// When a commit first named this version of an original, and from which Mac: one that never arrives can then be reported.
public struct NamedOriginal: Equatable, Sendable {
    public let digest: String, at: String, by: ExactString?
    public init(digest: String, at: String, by: ExactString?) { self.digest = digest; self.at = at; self.by = by }
}
public enum PreviewType: String, Sendable { case jpeg = ".jpg", png = ".png" }
/// A photo's preview, stored under the digest of its original, with a digest of its own.
public struct PreviewBlob: Equatable, Sendable {
    public let sha256: String, type: PreviewType
    public init(sha256: String, type: PreviewType) { self.sha256 = sha256; self.type = type }
}

/// One saved state of a book as a remote keeps it: its two manifests, what is known of its photos, and the digests of everything else, each a blob of its own.
///
/// It is immutable once made and named by the digest of its bytes, so the same state has to give the same bytes in every version of the app that writes it. It has version 2 with a book of the
/// newest format, and version 1 with an older one (`SyncVersion`).
public struct StateBlob {
    /// project.json and photos.json. In the newest format they are those of the book; in an older one they are without what is this Mac's own (`PortableManifests`), and not validated as a book.
    public let project: Record, photos: Record
    /// The digest of each text, file and template file, by its path in the book.
    public let content: Record
    /// assets-meta.json, with what this version does not know of it.
    public let assetsMeta: Record
    /// By photo ID.
    public let originals: OrderedMap<OriginalBlob>, named: OrderedMap<NamedOriginal>?
    /// By the digest of the original.
    public let previews: OrderedMap<PreviewBlob>
    /// The `sources` of mirror.json, by source key; nil for a book that never had any. Version 2 has an empty record for that, as for `named`.
    public let mirror: Record?

    public init(project: Record, photos: Record, content: Record, assetsMeta: Record = StateBlob.noFacts, originals: OrderedMap<OriginalBlob> = OrderedMap(),
                named: OrderedMap<NamedOriginal>? = nil, previews: OrderedMap<PreviewBlob> = OrderedMap(), mirror: Record? = nil) {
        self.project = project; self.photos = photos; self.content = content; self.assetsMeta = assetsMeta
        self.originals = originals; self.named = named; self.previews = previews; self.mirror = mirror
    }
    /// An assets-meta.json that knows no photo.
    public static var noFacts: Record { Record([("version", .number(1)), ("assets", .record(Record()))]) }

    var version: SyncVersion { SyncVersion(ofBook: project) }
    /// What the header of its commit says of the format of the book: nothing for formats 1 to 7.
    public var bookFormat: Int? { version == .two ? nil : BookSchema.newestFormat }
    /// The state as the merge takes it.
    public var book: BookVersion { BookVersion(project: project, photos: photos, content: content) }
    /// The facts of the photos, by photo ID.
    public var facts: Record { assetsMeta["assets"]?.record ?? Record() }

    // MARK: Bytes

    /// `encodeStateBlob`: the bytes as stored, and the digest they are stored under. Throws for what no version may store.
    public func encoded() throws -> (bytes: [UInt8], digest: String) {
        let bytes = try CanonicalJSON.bytes(SyncSchema.object(.refused, SyncSchema.stateBlob(version))(json))
        return (bytes, ContentDigest.of(bytes))
    }
    private var json: Value {
        func record<T>(_ map: OrderedMap<T>, _ fields: (T) -> [(String, String?)]) -> Value {
            .record(map.entries.map { key, value in (key, .record(fields(value).compactMap { name, text in text.map { (name, .string($0)) } })) })
        }
        var blob = Record([("version", .number(Double(version.blob))), ("project", .record(project)), ("photos", .record(photos)), ("assetsMeta", .record(assetsMeta)), ("content", .record(content)),
                            ("originals", record(originals) { [("digest", $0.digest), ("ext", $0.ext)] }), ("proxies", record(previews) { [("sha256", $0.sha256), ("ext", $0.type.rawValue)] })])
        if let named = named ?? (version == .two ? nil : OrderedMap()) { blob["named"] = record(named) { [("digest", $0.digest), ("at", $0.at), ("by", $0.by?.text)] } }
        if let mirror = mirror ?? (version == .two ? nil : Record()) { blob["mirror"] = .record(mirror) }
        return .record(blob)
    }

    /// The state a remote stored under `digest`. It is not compared with its commit (`revision(for:)`).
    public static func read(_ bytes: [UInt8], digest: String) throws -> StateBlob {
        guard sameBytes(ContentDigest.of(bytes), digest) else { throw SyncFormatError.incomplete }
        let value: Value
        do { value = try Value(parsing: bytes) } catch let error as JSONError {
            // Half a character, or values nested very deeply: whole, but more than a Swift string or this parser holds.
            if case .invalid = error.reason { throw SyncFormatError.incomplete }
            throw SyncFormatError.unreadable
        }
        // The book in it is written just as it is, so nothing in it may be read in two ways.
        if value.record?.number("version") == 2, (try? CanonicalJSON.bytes(value)) != bytes { throw SyncFormatError.unreadable }
        return try read(value)
    }
    static func read(_ value: Value) throws -> StateBlob {
        let version = value.record?.number("version").map { $0 < 2 } ?? true ? SyncVersion.two : .three
        guard let blob = try SyncSchema.read(value, SyncSchema.stateBlob(version), version: version.blob) else { throw SyncFormatError.unreadable }
        let project = blob["project"]?.record ?? Record()
        // A book in a format of a newer version asks for an update too.
        if BookSchema.isFormat(project["schemaVersion"], newerThan: BookSchema.newestFormat) { throw SyncFormatError.newer }
        guard SyncVersion(ofBook: project) == version else { throw SyncFormatError.notItsCommit }
        if version == .three {
            do { _ = (try BookSchema.parseProject(project), try BookSchema.parsePhotos(blob["photos"]?.record ?? Record())) } catch let error as DocumentError {
                if case .unknownFeature = error.reason { throw SyncFormatError.newer }
                throw SyncFormatError.unreadable
            }
        }
        func map<T>(_ key: String, _ item: (Record) -> T?) -> OrderedMap<T>? {
            blob[key]?.record.map { record in
                var map = OrderedMap<T>()
                for (key, value) in record.fields { map[key] = value.record.flatMap(item) }
                return map
            }
        }
        return StateBlob(project: project, photos: blob["photos"]?.record ?? Record(), content: blob["content"]?.record ?? Record(), assetsMeta: blob["assetsMeta"]?.record ?? noFacts,
                         originals: map("originals") { OriginalBlob(digest: $0.string("digest") ?? "", ext: $0.string("ext") ?? "") } ?? OrderedMap(),
                         named: map("named") { NamedOriginal(digest: $0.string("digest") ?? "", at: $0.string("at") ?? "", by: $0.string("by").map(ExactString.init)) },
                         previews: map("proxies") { entry in entry.string("ext").flatMap(PreviewType.init).map { PreviewBlob(sha256: entry.string("sha256") ?? "", type: $0) } } ?? OrderedMap(),
                         mirror: blob["mirror"]?.record)
    }

    // MARK: The book in it

    /// The revision of the book this holds, if it is the one `header` names. It is always what a Mac computes for the same book on disk, also where a merge by 1.0.0-beta.32 wrote an older form
    /// into a header of version 2.
    public func revision(for header: CommitHeader) throws -> String {
        guard header.version == version, header.bookFormat == bookFormat else { throw SyncFormatError.notItsCommit }
        return try revision(named: header.bookStateRevision)
    }
    func revision(named expected: String) throws -> String {
        guard let (project, photos) = try? book.parsed() else { throw SyncFormatError.notItsCommit }
        let revision = try StateRevision.of(project: project, photos: photos, content: content)
        if sameBytes(revision, expected) { return revision }
        if version == .two, try sameBytes(StateRevision.ofBetaMerge(project: project, photos: photos, content: content), expected) { return revision }
        throw SyncFormatError.notItsCommit
    }

    /// `missingOwnedContent`: the texts and files in the book that its snapshot was made without, because they were missing
    /// on that Mac. They are unknown there, not removed: a Mac that has one keeps it.
    public var missingContent: [String] { Self.missingContent(of: project, in: content) }
    static func missingContent(of project: Record, in content: Record) -> [String] {
        SyncState.ownedFiles(of: project).filter { !content.has($0) }.sorted(by: precedes)
    }
}
