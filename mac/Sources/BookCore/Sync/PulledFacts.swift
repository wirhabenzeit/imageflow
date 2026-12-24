/// What becomes of a book's `assets-meta.json` with a pull (`mergePulledFacts` and `readAssetFacts` of desktop/).
public enum PulledFacts {
    /// By photo, of those in `photos` and of those the file has now; nil for a fact that goes. The fact of a photo whose original changed here (`keepLocal`) stays.
    /// Else the snapshot's counts, with the time of this Mac's where that knows the time zone better.
    ///
    /// `here`: the file. One that is damaged, or was written by a newer version, says nothing, and neither does an entry that is not valid.
    public static func merged(photos: JObject, here: [UInt8]?, remote: JObject, keepLocal: Set<String>) -> [(id: String, fact: JObject?)] {
        let file = here.flatMap { try? JSONParser.parse($0) }?.object
        let written = file?.number("version") == 1 ? file?.object("assets") ?? JObject() : JObject(), local = JObject()
        for (id, entry) in written.entries {
            let alone = JObject([("version", .number(1)), ("assets", .record([(id, entry)]))])
            if let fact = try? SyncSchema.assetsMeta(.object(alone)).object?.object("assets")?.object(id) { local[id] = .object(fact) }
        }
        let kept = Set(keepLocal.map(ExactString.init))
        let facts = photos.entries.compactMap { id, _ -> (id: String, fact: JObject?)? in
            let mine = local.object(id), theirs = remote.object(id)
            if let mine, kept.contains(ExactString(id)) || theirs == nil { return (id, mine) }
            return theirs.map { (id, CaptureTime.merged($0, with: mine)) }
        }
        let known = Set(facts.map { ExactString($0.id) })
        return facts + written.entries.filter { !known.contains(ExactString($0.0)) }.map { ($0.0, nil) }
    }
}
