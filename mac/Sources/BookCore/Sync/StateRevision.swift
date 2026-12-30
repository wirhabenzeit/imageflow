/// The portable revision of a book: a hash of what the user made, the same on every Mac for the same book. What is known of the photos does not count, nor where a linked source is, nor what a
/// source is called.
///
/// Each version of the sync format has its own (docs/decisions/0020-sync-format-3.md, section 4). To ask whether a book is the one a commit names, its revision is made by the rule of that commit's
/// version. The two are never compared with each other, and no text is a revision of both.
public enum StateRevision {
    /// By the version that the book syncs in, of parsed manifests. `content` has the digest of every text and file the book holds and refers to, and of every template file, by its path.
    public static func of(project: JObject, photos: JObject, content: JObject) throws -> String {
        SyncVersion(ofBook: project) == .two ? try inVersion2(project: project, photos: photos, content: content) : try inVersion3(project: project, photos: photos, content: content)
    }

    // MARK: Version 3

    /// A book of an older format counts as what its conversion makes of it. That is the same on every Mac.
    static func inVersion3(project: JObject, photos: JObject, content: JObject) throws -> String {
        var (project, photos) = (project, photos)
        if SyncVersion(ofBook: project) == .two {
            let converted = try LegacyConversion.converted(LegacyBook(project: project, photos: photos))
            (project, photos) = (converted.project, converted.photos)
        }
        let portable = project.shallowCopy()
        // The rules that wrote the book are nothing the user made.
        portable["schemaVersion"] = nil
        for key in ["texts", "files"] { portable[key] = .record((project.object(key)?.entries ?? []).map { ($0.key, unnamed($0.value)) }) }
        return try hash("imageflow-book-state-2", portable, .record(photos.entries.map { ($0.key, unnamed($0.value)) }), content)
    }
    /// An entry of a photo, a text or a file without what its source is called.
    static func unnamed(_ entry: JSON) -> JSON {
        guard let entry = entry.object else { return entry }
        let copy = entry.shallowCopy()
        for key in ["linked", "lightroom", "photos"] {
            guard let source = entry.object(key), source.has("name") else { continue }
            copy[key] = .object(JObject(source.entries.filter { !sameBytes($0.key, "name") }))
        }
        return .object(copy)
    }

    // MARK: Version 2

    /// `computeBookStateRevision` of src/book-revision.ts. A book of the newest format counts as what it would be in an older one.
    static func inVersion2(project: JObject, photos: JObject, content: JObject) throws -> String {
        try inVersion2(project, format: LegacySchema.format(of: project), photos, content)
    }
    /// `computeLegacyMergeRevision`: the form 1.0.0-beta.32 wrote into the header of a merge, which counts the photos for the format of the book. Only ever compared with.
    static func ofBetaMerge(project: JObject, photos: JObject, content: JObject) throws -> String {
        // A linked photo had a path.
        let index = JObject(photos.entries.filter { $0.value.object?.object("linked") == nil })
        return try inVersion2(project, format: LegacySchema.format(of: project, photos: index), photos, content)
    }
    private static func inVersion2(_ project: JObject, format: Int, _ photos: JObject, _ content: JObject) throws -> String {
        let portable = project.shallowCopy()
        portable["schemaVersion"] = .number(Double(format))
        for key in ["texts", "files"] { portable[key] = .record((project.object(key)?.entries ?? []).map { ($0.key, reference($0.value)) }) }
        let entries = photos.entries.map { id, photo in (id, photo.object.map { JSON.object(self.photo($0)) } ?? photo) }
        return try hash("imageflow-book-state-1", portable, .record(entries), content)
    }
    /// `portableEntry`. Of a linked photo of either form only that it is linked counts.
    private static func photo(_ entry: JObject) -> JObject {
        guard entry.object("linked") != nil else { return LegacyLocator.portable(entry) }
        let portable = entry.shallowCopy()
        portable["linked"] = .bool(true)
        return portable
    }
    /// `portableReference`: of a linked text or file only that it is linked counts, and the dialect it is written in.
    static func reference(_ reference: JSON) -> JSON {
        guard let linked = reference.object, linked.isLinkedReference else { return reference }
        let portable = JObject([("linked", .bool(true))])
        if let dialect = linked.string("dialect"), !dialect.isEmpty { portable["dialect"] = .string(dialect) }
        return .object(portable)
    }

    private static func hash(_ tag: String, _ project: JObject, _ photos: JSON, _ content: JObject) throws -> String {
        ContentDigest.of(try CanonicalJSON.bytes(.record([("version", .string(tag)), ("project", .object(project)), ("photos", photos), ("content", .object(content))])))
    }
}
