/// What becomes of a book's `assets-meta.json` with a pull (`mergePulledFacts` and `readAssetFacts` of desktop/).
public enum PulledFacts {
    /// By photo, of those in `photos` and of those the file has now; nil for a fact that goes. The fact of a photo whose original changed here (`keepLocal`) stays.
    /// Else the snapshot's counts, with the time of this Mac's where that knows the time zone better.
    ///
    /// `here`: the file. One that is damaged, or was written by a newer version, says nothing, and neither does an entry that is not valid.
    public static func merged(photos: Record, here: [UInt8]?, remote: Record, keepLocal: Set<String>) -> [(id: String, fact: Record?)] {
        let file = here.flatMap { try? Value(parsing: $0) }?.record
        let written = file?.number("version") == 1 ? file?["assets"]?.record ?? Record() : Record(), local = PushedFacts.read(here)
        let kept = Set(keepLocal.map(ExactString.init))
        let facts = photos.fields.compactMap { id, _ -> (id: String, fact: Record?)? in
            let mine = local[id]?.record, theirs = remote[id]?.record
            if let mine, kept.contains(ExactString(id)) || theirs == nil { return (id, mine) }
            return theirs.map { (id, CaptureTime.merged($0, with: mine)) }
        }
        let known = Set(facts.map { ExactString($0.id) })
        return facts + written.fields.filter { !known.contains(ExactString($0.0)) }.map { ($0.0, nil) }
    }
}
