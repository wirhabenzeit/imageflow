import Foundation

/// What a library shows of the marks of a photo now (ADR 0014): the keys of `extra` that are marks there, with the values of those it has.
public struct PhotoMarks: @unchecked Sendable {
    // Unchecked, since the record is an object. It is a copy that nobody else has, and is only read.
    /// Of the marks, as `SyncedCommit.localMarks` has it.
    public let digest: String
    let keys: [String], values: JObject
    public init(digest: String, keys: [String], values: JObject) { self.digest = digest; self.keys = keys; self.values = values.clone() }

    /// `withDeclaredExtra`: the fact with these marks in place of its own.
    func applied(to fact: JObject) -> JObject {
        let copy = fact.shallowCopy(), extra = fact.object("extra")?.shallowCopy() ?? JObject()
        for key in keys { extra[key] = values[key] }
        copy["extra"] = extra.isEmpty ? nil : .object(extra)
        return copy
    }
}

/// What a snapshot says of the photos of a book, made from what this Mac knows and from the snapshots it follows (`push` of desktop/sync-engine.ts).
public enum PushedFacts {
    /// The entries of `assets-meta.json` that are valid, by photo; none of a file that is damaged or of a newer version.
    public static func read(_ file: [UInt8]?) -> JObject {
        guard let root = file.flatMap({ try? JSONParser.parse($0) })?.object, root.number("version") == 1, let written = root.object("assets") else { return JObject() }
        let facts = JObject()
        for (id, entry) in written.entries {
            let alone = JObject([("version", .number(1)), ("assets", .record([(id, entry)]))])
            if let fact = try? SyncSchema.assetsMeta(.object(alone)).object?.object("assets")?.object(id) { facts[id] = .object(fact) }
        }
        return facts
    }

    /// By photo of the book. The fact of the snapshot before stays, but for a photo whose original changed here: an original that is merely left at an older
    /// version never goes back over another Mac's. Marks that changed here go up alone.
    public static func merged(photos: JObject, here: JObject, before: JObject, changed: Set<ExactString>, marks: [ExactString: PhotoMarks], changedMarks: Set<ExactString>) -> JObject {
        let facts = JObject()
        for id in photos.keys {
            let key = ExactString(id), mine = here.object(id), theirs = before.object(id)
            if let theirs, !changed.contains(key) || mine == nil {
                let fact = CaptureTime.merged(theirs, with: mine)
                facts[id] = .object(changedMarks.contains(key) ? marks[key]?.applied(to: fact) ?? fact : fact)
            } else if let mine { facts[id] = .object(marks[key]?.applied(to: mine) ?? mine) }
        }
        return facts
    }
    /// Whether this Mac knows the time zone of a photo better than the snapshot does.
    public static func areTimesAhead(here: JObject, of snapshot: JObject) -> Bool {
        here.entries.contains { id, fact in CaptureTime.isAhead(fact.object, of: snapshot.object(id)) }
    }
    /// The facts of two versions together, by photo, each compared with what both began with (`before`: every version that is their past). What only one side changed counts,
    /// whenever it was seen; of what both changed, the one verified later. The keys of `extra`, a library's marks among them, are compared one by one.
    public static func joined(_ a: JObject, _ b: JObject, since before: [JObject]) -> JObject {
        let facts = JObject()
        for id in unionKeys(a, b) {
            guard let mine = a.object(id), let theirs = b.object(id) else { facts[id] = a[id] ?? b[id]; continue }
            func core(_ fact: JObject) -> JObject { JObject(fact.entries.filter { !["verified", "extra"].contains($0.key) }) }
            let earlier = before.compactMap { $0.object(id) }
            /// Whether the first of two is the one to take.
            func takesMine(_ value: (JObject) -> JSON?) -> Bool {
                func isOld(_ fact: JObject) -> Bool { earlier.contains { same(value($0), value(fact)) } }
                return isOld(mine) == isOld(theirs) ? !precedes(mine.string("verified") ?? "", theirs.string("verified") ?? "") : isOld(theirs)
            }
            let isMine = takesMine { .object(core($0)) }, (one, other) = isMine ? (mine, theirs) : (theirs, mine)
            let fact = one.shallowCopy(), extra = JObject()
            for key in unionKeys(one.object("extra"), other.object("extra")) { extra[key] = (takesMine { $0.object("extra")?[key] } ? mine : theirs).object("extra")?[key] }
            fact["extra"] = extra.isEmpty ? nil : .object(extra)
            let isSame = sameBytes(one.string("digest") ?? "", other.string("digest") ?? "")
            facts[id] = .object(isSame ? CaptureTime.merged(fact, with: other) : fact)
        }
        return facts
    }
    /// Whether two versions have the same content of a photo in a library (#587). Each Mac makes its own preview of an edit, and names it by its own bytes, so the digests say nothing: the
    /// content revision of the library does. That is only comparable for one picture, as with Apple Photos it holds little more than the time of the last edit. A fact without a revision is
    /// known by its digest. `a` and `b`: what `photos.json` has of the photo, and its fact.
    public static func haveSameContent(_ a: (photo: JObject?, fact: JObject?), _ b: (photo: JObject?, fact: JObject?)) -> Bool {
        guard let mine = a.fact, let theirs = b.fact, let one = a.photo.flatMap(LegacyLocator.init), let other = b.photo.flatMap(LegacyLocator.init), one.isSamePicture(as: other) else { return false }
        func revision(_ fact: JObject) -> String? { fact.object("revisions")?.string("contentRevision") }
        if let one = revision(mine), let other = revision(theirs) { return sameBytes(one, other) }
        guard let one = mine.string("digest"), let other = theirs.string("digest") else { return false }
        return sameBytes(one, other)
    }
    public static func digests(_ facts: JObject) -> [ExactString: String] {
        Dictionary(facts.entries.compactMap { id, fact in fact.object?.string("digest").map { (ExactString(id), $0) } }) { one, _ in one }
    }

    /// The photos whose original is in the book's folder, and syncs with it: the extension of its file, in lower case.
    public static func ownOriginals(_ photos: JObject) -> [ExactString: String] {
        var found: [ExactString: String] = [:]
        for (id, entry) in photos.entries {
            guard case .package(let path)? = entry.object.flatMap(LegacyLocator.init) else { continue }
            let name = path.split(separator: "/").last ?? "", ext = name.lastIndex(of: ".").map { name[$0...].lowercased() } ?? ""
            if SyncSchema.isExtension(ext) { found[ExactString(id)] = ext }
        }
        return found
    }

    /// Where in the book's folder the original of a photo belongs; nil for one that is elsewhere, or whose path leads out of `photos`.
    public static func place(of photo: JObject?) -> String? {
        guard case .package(let path)? = photo.flatMap(LegacyLocator.init), path.hasPrefix("photos/"), !path.contains("\0"),
              path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8) }) else { return nil }
        return path
    }

    /// `combineDerivedBlobs`: what several snapshots that one commit follows say together. Of two facts the one verified later counts; the first of these is the book.
    public static func combined(_ blobs: [StateBlob]) -> StateBlob {
        guard blobs.count > 1, let first = blobs.first else { return blobs[0] }
        let facts = JObject(), mirror = JObject()
        var originals = OrderedMap<OriginalBlob>(), named = OrderedMap<NamedOriginal>(), previews = OrderedMap<PreviewBlob>()
        for blob in blobs {
            for (id, value) in blob.facts.entries {
                guard let fact = value.object else { continue }
                guard let known = facts.object(id) else { facts[id] = value; continue }
                let isLater = precedes(known.string("verified") ?? "", fact.string("verified") ?? "")
                let isSame = sameBytes(known.string("digest") ?? "", fact.string("digest") ?? "")
                let (newer, older) = isLater ? (fact, known) : (known, fact)
                facts[id] = .object(isSame ? CaptureTime.merged(newer, with: older) : newer)
            }
            for (digest, preview) in blob.previews.entries where previews[digest] == nil { previews[digest] = preview }
            for (key, entry) in blob.mirror?.entries ?? [] where MirrorReadings.isAhead(entry.object, of: mirror.object(key)) { mirror[key] = entry }
        }
        for blob in blobs {
            for (id, original) in blob.originals.entries where originals[id] == nil && original.digest == facts.object(id)?.string("digest") ?? original.digest { originals[id] = original }
            for (id, name) in blob.named?.entries ?? [] where originals[id]?.digest == name.digest && precedes(name.at, named[id]?.at ?? "~") { named[id] = name }
        }
        return StateBlob(project: first.project, photos: first.photos, content: first.content, assetsMeta: JObject([("version", .number(1)), ("assets", .object(facts))]), originals: originals,
                         named: named.entries.isEmpty ? nil : named, previews: previews, mirror: mirror.isEmpty ? nil : mirror)
    }
}

/// The copies a book keeps of linked texts and files, in a snapshot (src/mirror.ts, ADR 0015): of each the one read last counts, on whatever Mac.
public enum MirrorReadings {
    /// The `sources` of `mirror.json`; none of a file that is damaged or of another version.
    public static func read(_ file: [UInt8]?) -> JObject {
        guard let root = file.flatMap({ try? JSONParser.parse($0) })?.object, root.number("version") == 1 else { return JObject() }
        // An entry that no snapshot may hold would stop every push.
        return JObject((root.object("sources")?.entries ?? []).filter { _, value in
            guard let entry = value.object, let ext = entry.string("ext") else { return false }
            return isHash(entry.string("digest") ?? "") && (ext.isEmpty || SyncSchema.isExtension(ext)) && SyncSchema.isInstant(entry.string("observed") ?? "")
        })
    }
    /// The keys of the texts and files that a book links.
    public static func keys(of project: JObject) -> [String] {
        [("texts", "markdown:"), ("files", "file:")].flatMap { section, kind in
            (project.object(section)?.entries ?? []).filter { $0.value.object?.isLinkedReference == true }.map { kind + $0.key }.filter(SyncSchema.isMirrorKey)
        }
    }
    /// The same, each with where the book has its original.
    public static func paths(of project: JObject) -> [String: String] {
        let sections = [("markdown:", project.object("texts")), ("file:", project.object("files"))]
        let paths = sections.flatMap { kind, section in (section?.entries ?? []).compactMap { id, reference in reference.object?.string("path").map { (kind + id, $0) } } }
        let linked = Set(keys(of: project))
        return Dictionary(paths.filter { linked.contains($0.0) }) { one, _ in one }
    }
    /// `mirrorWinner`: whether a reading is to replace the other. One of the same bytes is not, and neither is one made at the same time.
    public static func isAhead(_ entry: JObject?, of other: JObject?) -> Bool {
        guard let entry, let digest = entry.string("digest") else { return false }
        guard let other, let theirs = other.string("digest") else { return true }
        return !sameBytes(digest, theirs) && (CaptureTime.instant(entry.string("observed") ?? "") ?? .min) > (CaptureTime.instant(other.string("observed") ?? "") ?? .min)
    }
    /// The keys of those that this Mac read later than the snapshot has them, or that it lacks.
    public static func ahead(_ here: JObject, of snapshot: JObject?, keys: [String]) -> [String] { keys.filter { isAhead(here.object($0), of: snapshot?.object($0)) } }
    /// What a snapshot carries: `mine` as this Mac has them, the others as before. nil for a book without any, so that older versions can read it.
    public static func merged(_ here: JObject, before: JObject?, keys: [String], mine: Set<String>) -> JObject? {
        let merged = JObject()
        for key in keys { merged[key] = mine.contains(key) ? here[key] : before?[key] }
        return merged.isEmpty ? nil : merged
    }
}
