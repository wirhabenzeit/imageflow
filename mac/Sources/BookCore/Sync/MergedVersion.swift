extension BookVersion {
    var version: SyncVersion { SyncVersion(ofBook: project) }
    /// Of one of the formats 1 to 7: a commit of it has version 2.
    public var isLegacy: Bool { version == .two }
    public static func isLegacy(_ project: JSON) -> Bool { BookSchema.isLegacy(project) }
    /// The two manifests, checked by the rules of their format.
    func parsed() throws -> (project: JObject, photos: JObject) {
        version == .two ? (try LegacySchema.parseProject(.object(project)), try LegacySchema.parsePhotos(.object(photos)))
            : (try BookSchema.parseProject(.object(project)), try BookSchema.parsePhotos(.object(photos)))
    }
    /// The two files as a Mac writes them that has nothing of the book.
    public func files() throws -> (project: [UInt8], photos: [UInt8]) {
        guard version == .two else {
            let manifests = try BookSchema.load(project: JSONText.file(project), photos: JSONText.file(photos))
            return (JSONText.file(manifests.project), JSONText.file(manifests.photos))
        }
        let made = PortableManifests.adopted(project: project, photos: photos, here: nil)
        let manifests = try LegacySchema.load(project: JSONText.file(made.project), photos: JSONText.file(made.photos))
        return (JSONText.file(manifests.project), JSONText.file(manifests.photos))
    }
    /// The version in the newest format. It is the same from a snapshot as from a book, whatever Mac that is on. What it holds is not checked, as the base of a merge need not be a book.
    public func converted() -> BookVersion {
        guard version == .two else { return self }
        let (project, photos) = (try? parsed()) ?? (self.project, self.photos), new = LegacyConversion.converted(project: project, photos: photos)
        return BookVersion(project: new.project, photos: new.photos, content: content)
    }
    /// Versions as they can be merged: all in the newest format if one of them is, as a converted book stays converted.
    public static func alike(_ versions: [BookVersion]) -> [BookVersion] { versions.contains { $0.version == .three } ? versions.map { $0.converted() } : versions }

    /// A merged book as a version that can be merged again, sent or taken in. Throws when the merge does not hold a book: two versions that are each valid can add up to one that is not.
    public init(merged: MergedBook, content: JObject) throws {
        let (project, photos) = try BookVersion(project: merged.project, photos: merged.photos, content: content).parsed()
        let isLegacy = SyncVersion(ofBook: project) == .two
        let portable = isLegacy ? PortableManifests.portable(project: LegacySchema.withFormat(project, photos), photos: photos) : (project: project, photos: photos)
        self.init(project: portable.project, photos: portable.photos, content: content)
    }
    /// The revision by the version that it syncs in.
    public func revision() throws -> String {
        let (project, photos) = try parsed()
        return try StateRevision.of(project: project, photos: photos, content: content)
    }
}
extension SyncState {
    /// The same of a `project.json`, in whatever format it is.
    public static func ownedFiles(ofProject bytes: [UInt8]) throws -> [String] {
        let project = try BookSchema.readFile(bytes, "project.json")
        return ownedFiles(of: try BookSchema.isLegacy(project) ? LegacySchema.parseProject(project) : BookSchema.parseProject(project))
    }
    /// Of the files of a book, as they are: what is read is in the format that it has.
    public static func read(project: [UInt8], photos: [UInt8], files: [ExactString: FileReading], template: [ExactString: FileReading]) throws -> SyncState {
        let isLegacy = try BookSchema.isLegacy(BookSchema.readFile(project, "project.json"))
        return isLegacy ? try SyncState(LegacySchema.load(project: project, photos: photos), files: files, template: template)
            : try SyncState(BookSchema.load(project: project, photos: photos), files: files, template: template)
    }
    /// A version that is on no disk, as a state to send: a merge.
    public init(_ version: BookVersion) throws {
        let manifests = try version.parsed()
        var files: [ExactString: FileReading] = [:], template: [ExactString: FileReading] = [:]
        for path in Self.ownedFiles(of: manifests.project) { files[ExactString(path)] = version.content.string(path).map(FileReading.digest) ?? .missing }
        for (path, digest) in version.content.entries where path.hasPrefix("template/") { template[ExactString(path)] = digest.string.map(FileReading.digest) }
        try self.init(manifests, files: files, template: template)
    }
}
