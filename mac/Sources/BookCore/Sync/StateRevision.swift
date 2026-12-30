/// The portable revision of a book (src/book-revision.ts): a hash of what the user made, the same on every Mac for the
/// same book. The paths of linked sources, the photos' originals and what is known of them do not count.
public enum StateRevision {
    /// `computeBookStateRevision`, of parsed manifests. `content` has the digest of every text and file the book holds and
    /// refers to, and of every template file, by its path.
    public static func of(project: JObject, photos: JObject, content: JObject) throws -> String {
        try hash(project, format: LegacySchema.format(of: project), photos, content)
    }
    /// `computeLegacyMergeRevision`: the form 1.0.0-beta.32 wrote into the header of a merge, which counts the photos for the
    /// format of the book. Only ever compared with.
    public static func ofBetaMerge(project: JObject, photos: JObject, content: JObject) throws -> String {
        try hash(project, format: LegacySchema.format(of: project, photos: photos), photos, content)
    }
    private static func hash(_ project: JObject, format: Int, _ photos: JObject, _ content: JObject) throws -> String {
        let portable = project.shallowCopy()
        portable["schemaVersion"] = .number(Double(format))
        for key in ["texts", "files"] { portable[key] = .record((project.object(key)?.entries ?? []).map { ($0.key, reference($0.value)) }) }
        let entries = photos.entries.map { id, photo in (id, photo.object.map { JSON.object(LegacyLocator.portable($0)) } ?? photo) }
        return ContentDigest.of(try CanonicalJSON.bytes(.record([("version", .string("imageflow-book-state-1")), ("project", .object(portable)), ("photos", .record(entries)), ("content", .object(content))])))
    }

    /// `portableReference`: of a linked text or file only that it is linked counts, and the dialect it is written in.
    static func reference(_ reference: JSON) -> JSON {
        guard let linked = reference.object, linked["linked"]?.bool == true else { return reference }
        let portable = JObject([("linked", .bool(true))])
        if let dialect = linked.string("dialect"), !dialect.isEmpty { portable["dialect"] = .string(dialect) }
        return .object(portable)
    }
}
