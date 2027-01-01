/// The portable revision of a book: a hash of what the user made, the same on every Mac for the same book. What is known of the photos does not count, nor where a linked source is, nor what a
/// source is called.
///
/// Each version of the sync format has its own (docs/decisions/0020-sync-format-3.md, section 4). To ask whether a book is the one a commit names, its revision is made by the rule of that commit's
/// version. The two are never compared with each other, and no text is a revision of both.
public enum StateRevision {
    /// By the version that the book syncs in, of parsed manifests. `content` has the digest of every text and file the book holds and refers to, and of every template file, by its path.
    public static func of(project: Record, photos: Record, content: Record) throws -> String {
        SyncVersion(ofBook: project) == .two ? try inVersion2(project: project, photos: photos, content: content) : try inVersion3(project: project, photos: photos, content: content)
    }

    // MARK: Version 3

    /// A book of an older format counts as what its conversion makes of it. That is the same on every Mac.
    static func inVersion3(project: Record, photos: Record, content: Record) throws -> String {
        var (project, photos) = (project, photos)
        if SyncVersion(ofBook: project) == .two {
            let converted = try LegacyConversion.converted(LegacyBook(project: project, photos: photos))
            (project, photos) = (converted.project, converted.photos)
        }
        var portable = project
        // The rules that wrote the book are nothing the user made.
        portable["schemaVersion"] = nil
        for key in ["texts", "files"] { portable[key] = .record((project[key]?.record?.fields ?? []).map { ($0.key, unnamed($0.value)) }) }
        return try hash("imageflow-book-state-2", portable, .record(photos.fields.map { ($0.key, unnamed($0.value)) }), content)
    }
    /// An entry of a photo, a text or a file without what its source is called.
    static func unnamed(_ entry: Value) -> Value {
        guard let entry = entry.record else { return entry }
        var copy = entry
        for key in ["linked", "lightroom", "photos"] {
            guard let source = entry[key]?.record, source.has("name") else { continue }
            copy[key] = .record(Record(source.fields.filter { !sameBytes($0.key, "name") }))
        }
        return .record(copy)
    }

    // MARK: Version 2

    /// `computeBookStateRevision`. A book of the newest format counts as what it would be in an older one.
    static func inVersion2(project: Record, photos: Record, content: Record) throws -> String {
        try inVersion2(project, format: LegacySchema.format(of: project), photos, content)
    }
    /// `computeLegacyMergeRevision`: the form 1.0.0-beta.32 wrote into the header of a merge, which counts the photos for the format of the book. Only ever compared with.
    static func ofBetaMerge(project: Record, photos: Record, content: Record) throws -> String {
        // A linked photo had a path.
        let index = Record(photos.fields.filter { $0.value.record?["linked"]?.record == nil })
        return try inVersion2(project, format: LegacySchema.format(of: project, photos: index), photos, content)
    }
    private static func inVersion2(_ project: Record, format: Int, _ photos: Record, _ content: Record) throws -> String {
        var portable = project
        portable["schemaVersion"] = .number(Double(format))
        for key in ["texts", "files"] { portable[key] = .record((project[key]?.record?.fields ?? []).map { ($0.key, reference($0.value)) }) }
        let entries = photos.fields.map { id, photo in (id, photo.record.map { Value.record(self.photo($0)) } ?? photo) }
        return try hash("imageflow-book-state-1", portable, .record(entries), content)
    }
    /// `portableEntry`. Of a linked photo of either form only that it is linked counts.
    private static func photo(_ entry: Record) -> Record {
        guard entry["linked"]?.record != nil else { return LegacyLocator.portable(entry) }
        var portable = entry
        portable["linked"] = .bool(true)
        return portable
    }
    /// `portableReference`: of a linked text or file only that it is linked counts, and the dialect it is written in.
    static func reference(_ reference: Value) -> Value {
        guard let linked = reference.record, linked.isLinkedReference else { return reference }
        var portable = Record([("linked", .bool(true))])
        if let dialect = linked.string("dialect"), !dialect.isEmpty { portable["dialect"] = .string(dialect) }
        return .record(portable)
    }

    private static func hash(_ tag: String, _ project: Record, _ photos: Value, _ content: Record) throws -> String {
        ContentDigest.of(try CanonicalJSON.bytes(.record([("version", .string(tag)), ("project", .record(project)), ("photos", photos), ("content", .record(content))])))
    }
}
