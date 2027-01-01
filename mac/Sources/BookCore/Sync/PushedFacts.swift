import Foundation

/// What a library shows of the marks of a photo now (ADR 0014): the keys of `extra` that are marks there, with the values of those it has.
public struct PhotoMarks: Sendable {
    /// Of the marks, as `SyncedCommit.localMarks` has it.
    public let digest: String
    let keys: [String], values: Record
    public init(digest: String, keys: [String], values: Record) { (self.digest, self.keys, self.values) = (digest, keys, values) }

    /// `withDeclaredExtra`: the fact with these marks in place of its own.
    func applied(to fact: Record) -> Record {
        var copy = fact, extra = fact["extra"]?.record ?? Record()
        for key in keys { extra[key] = values[key] }
        copy["extra"] = extra.isEmpty ? nil : .record(extra)
        return copy
    }
}

/// What a snapshot says of the photos of a book, made from what this Mac knows and from the snapshots it follows (`push` of desktop/sync-engine.ts).
public enum PushedFacts {
    /// The entries of `assets-meta.json` that are valid, by photo; none of a file that is damaged or of a newer version.
    public static func read(_ file: [UInt8]?) -> Record {
        guard let root = file.flatMap({ try? Value(parsing: $0) })?.record, root.number("version") == 1, let written = root["assets"]?.record else { return Record() }
        var facts = Record()
        for (id, entry) in written.fields {
            let alone = Record([("version", .number(1)), ("assets", .record([(id, entry)]))])
            if let fact = try? SyncSchema.assetsMeta(.record(alone)).record?["assets"]?.record?[id]?.record { facts[id] = .record(fact) }
        }
        return facts
    }

    /// By photo of the book. The fact of the snapshot before stays, but for a photo whose original changed here: an original that is merely left at an older
    /// version never goes back over another Mac's. Marks that changed here go up alone.
    public static func merged(photos: Record, here: Record, before: Record, changed: Set<ExactString>, marks: [ExactString: PhotoMarks], changedMarks: Set<ExactString>) -> Record {
        var facts = Record()
        for key in photos.keys {
            let mine = here[key]?.record, theirs = before[key]?.record
            if let theirs, !changed.contains(key) || mine == nil {
                let fact = CaptureTime.merged(theirs, with: mine)
                facts[key] = .record(changedMarks.contains(key) ? marks[key]?.applied(to: fact) ?? fact : fact)
            } else if let mine { facts[key] = .record(marks[key]?.applied(to: mine) ?? mine) }
        }
        return facts
    }
    /// Whether this Mac knows the time zone of a photo better than the snapshot does.
    public static func areTimesAhead(here: Record, of snapshot: Record) -> Bool {
        here.fields.contains { id, fact in CaptureTime.isAhead(fact.record, of: snapshot[id]?.record) }
    }
    /// The facts of two versions together, by photo, each compared with what both began with (`before`: every version that is their past). What only one side changed counts,
    /// whenever it was seen; of what both changed, the one verified later. The keys of `extra`, a library's marks among them, are compared one by one.
    public static func joined(_ a: Record, _ b: Record, since before: [Record]) -> Record {
        var facts = Record()
        for id in unionKeys(a, b) {
            guard let mine = a[id]?.record, let theirs = b[id]?.record else { facts[id] = a[id] ?? b[id]; continue }
            func core(_ fact: Record) -> Record { Record(fact.fields.filter { !["verified", "extra"].contains($0.key) }) }
            let earlier = before.compactMap { $0[id]?.record }
            /// Whether the first of two is the one to take.
            func takesMine(_ value: (Record) -> Value?) -> Bool {
                func isOld(_ fact: Record) -> Bool { earlier.contains { same(value($0), value(fact)) } }
                return isOld(mine) == isOld(theirs) ? !precedes(mine.string("verified") ?? "", theirs.string("verified") ?? "") : isOld(theirs)
            }
            let isMine = takesMine { .record(core($0)) }, (one, other) = isMine ? (mine, theirs) : (theirs, mine)
            var fact = one, extra = Record()
            for key in unionKeys(one["extra"]?.record, other["extra"]?.record) { extra[key] = (takesMine { $0["extra"]?.record?[key] } ? mine : theirs)["extra"]?.record?[key] }
            fact["extra"] = extra.isEmpty ? nil : .record(extra)
            let isSame = sameBytes(one.string("digest") ?? "", other.string("digest") ?? "")
            facts[id] = .record(isSame ? CaptureTime.merged(fact, with: other) : fact)
        }
        return facts
    }
    /// Whether two versions have the same content of a photo in a library (#587). Each Mac makes its own preview of an edit, and names it by its own bytes, so the digests say nothing: the
    /// content revision of the library does. That is only comparable for one picture, as with Apple Photos it holds little more than the time of the last edit. A fact without a revision is
    /// known by its digest. `a` and `b`: what `photos.json` has of the photo, and its fact.
    public static func haveSameContent(_ a: (photo: Record?, fact: Record?), _ b: (photo: Record?, fact: Record?)) -> Bool {
        guard let mine = a.fact, let theirs = b.fact, let one = a.photo.flatMap(LegacyLocator.init), let other = b.photo.flatMap(LegacyLocator.init), one.isSamePicture(as: other) else { return false }
        func revision(_ fact: Record) -> String? { fact["revisions"]?.record?.string("contentRevision") }
        if let one = revision(mine), let other = revision(theirs) { return sameBytes(one, other) }
        guard let one = mine.string("digest"), let other = theirs.string("digest") else { return false }
        return sameBytes(one, other)
    }
    public static func digests(_ facts: Record) -> [ExactString: String] {
        Dictionary(facts.fields.compactMap { id, fact in fact.record?.string("digest").map { (ExactString(id), $0) } }) { one, _ in one }
    }

    /// The photos whose original is in the book's folder, and syncs with it: the extension of its file, in lower case.
    public static func ownOriginals(_ photos: Record) -> [ExactString: String] {
        var found: [ExactString: String] = [:]
        for (id, entry) in photos.fields {
            guard case .package(let path)? = entry.record.flatMap(LegacyLocator.init) else { continue }
            let name = path.split(separator: "/").last ?? "", ext = name.lastIndex(of: ".").map { name[$0...].lowercased() } ?? ""
            if SyncSchema.isExtension(ext) { found[ExactString(id)] = ext }
        }
        return found
    }

    /// Where in the book's folder the original of a photo belongs; nil for one that is elsewhere, or whose path leads out of `photos`.
    public static func place(of photo: Record?) -> String? {
        guard case .package(let path)? = photo.flatMap(LegacyLocator.init), path.hasPrefix("photos/"), !path.contains("\0"),
              path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }) else { return nil }
        return path
    }

    /// `combineDerivedBlobs`: what several snapshots that one commit follows say together. Of two facts the one verified later counts; the first of these is the book.
    public static func combined(_ blobs: [StateBlob]) -> StateBlob {
        guard blobs.count > 1, let first = blobs.first else { return blobs[0] }
        var facts = Record(), mirror = Record()
        var originals = OrderedMap<OriginalBlob>(), named = OrderedMap<NamedOriginal>(), previews = OrderedMap<PreviewBlob>()
        for blob in blobs {
            for (id, value) in blob.facts.fields {
                guard let fact = value.record else { continue }
                guard let known = facts[id]?.record else { facts[id] = value; continue }
                let isLater = precedes(known.string("verified") ?? "", fact.string("verified") ?? "")
                let isSame = sameBytes(known.string("digest") ?? "", fact.string("digest") ?? "")
                let (newer, older) = isLater ? (fact, known) : (known, fact)
                facts[id] = .record(isSame ? CaptureTime.merged(newer, with: older) : newer)
            }
            for (digest, preview) in blob.previews.entries where previews[digest] == nil { previews[digest] = preview }
            for (key, entry) in blob.mirror?.fields ?? [] where MirrorReadings.isAhead(entry.record, of: mirror[key]?.record) { mirror[key] = entry }
        }
        for blob in blobs {
            for (id, original) in blob.originals.entries where originals[id] == nil && original.digest == facts[id]?.record?.string("digest") ?? original.digest { originals[id] = original }
            for (id, name) in blob.named?.entries ?? [] where originals[id]?.digest == name.digest && precedes(name.at, named[id]?.at ?? "~") { named[id] = name }
        }
        return StateBlob(project: first.project, photos: first.photos, content: first.content, assetsMeta: Record([("version", .number(1)), ("assets", .record(facts))]), originals: originals,
                         named: named.entries.isEmpty ? nil : named, previews: previews, mirror: mirror.isEmpty ? nil : mirror)
    }
}

/// The copies a book keeps of linked texts and files, in a snapshot (src/mirror.ts, ADR 0015): of each the one read last counts, on whatever Mac.
public enum MirrorReadings {
    /// The `sources` of `mirror.json`; none of a file that is damaged or of another version.
    public static func read(_ file: [UInt8]?) -> Record {
        guard let root = file.flatMap({ try? Value(parsing: $0) })?.record, root.number("version") == 1 else { return Record() }
        // An entry that no snapshot may hold would stop every push.
        return Record((root["sources"]?.record?.fields ?? []).filter { _, value in
            guard let entry = value.record, let ext = entry.string("ext") else { return false }
            return isHash(entry.string("digest") ?? "") && (ext.isEmpty || SyncSchema.isExtension(ext)) && SyncSchema.isInstant(entry.string("observed") ?? "")
        })
    }
    /// The keys of the texts and files that a book links.
    public static func keys(of project: Record) -> [String] {
        [("texts", "markdown:"), ("files", "file:")].flatMap { section, kind in
            (project[section]?.record?.fields ?? []).filter { $0.value.record?.isLinkedReference == true }.map { kind + $0.key }.filter(SyncSchema.isMirrorKey)
        }
    }
    /// The same, each with where the book has its original.
    public static func paths(of project: Record) -> [String: String] {
        let sections = [("markdown:", project["texts"]?.record), ("file:", project["files"]?.record)]
        let paths = sections.flatMap { kind, section in (section?.fields ?? []).compactMap { id, reference in reference.record?.string("path").map { (kind + id, $0) } } }
        let linked = Set(keys(of: project))
        return Dictionary(paths.filter { linked.contains($0.0) }) { one, _ in one }
    }
    /// `mirrorWinner`: whether a reading is to replace the other. One of the same bytes is not, and neither is one made at the same time.
    public static func isAhead(_ entry: Record?, of other: Record?) -> Bool {
        guard let entry, let digest = entry.string("digest") else { return false }
        guard let other, let theirs = other.string("digest") else { return true }
        return !sameBytes(digest, theirs) && (CaptureTime.instant(entry.string("observed") ?? "") ?? .min) > (CaptureTime.instant(other.string("observed") ?? "") ?? .min)
    }
    /// The keys of those that this Mac read later than the snapshot has them, or that it lacks.
    public static func ahead(_ here: Record, of snapshot: Record?, keys: [String]) -> [String] { keys.filter { isAhead(here[$0]?.record, of: snapshot?[$0]?.record) } }
    /// What a snapshot carries: `mine` as this Mac has them, the others as before. nil for a book without any, so that older versions can read it.
    public static func merged(_ here: Record, before: Record?, keys: [String], mine: Set<String>) -> Record? {
        var merged = Record()
        for key in keys { merged[key] = mine.contains(key) ? here[key] : before?[key] }
        return merged.isEmpty ? nil : merged
    }
}
