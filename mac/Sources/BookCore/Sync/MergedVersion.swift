/// A merged book as a version that can be merged again, sent or taken in.
extension BookVersion {
    /// Throws when the merge does not hold a book: two versions that are each valid can add up to one that is not.
    public init(merged: MergedBook, content: JObject) throws {
        let photos = try BookSchema.parsePhotos(.object(merged.photos)), project = try BookSchema.parseProject(.object(merged.project))
        let portable = PortableManifests.portable(project: BookSchema.withFormat(project, photos), photos: photos)
        self.init(project: portable.project, photos: portable.photos, content: content)
    }
    /// `computeBookStateRevision` of the version.
    public func revision() throws -> String {
        try StateRevision.of(project: BookSchema.parseProject(.object(project)), photos: BookSchema.parsePhotos(.object(photos)), content: content)
    }
}
