extension Merger {
    func mergeSourceRefs(_ kind: MergeConflict.Kind, _ section: String, _ noun: String, _ base: JObject?, _ local: JObject?, _ remote: JObject?, removed: inout Set<ExactString>) -> JObject {
        func ownedPath(_ ref: JSON) -> JSON? {
            if ref.string != nil { return ref }
            guard let o = ref.object, !o.isLinkedReference, let path = o["path"], path.string != nil else { return nil }
            return path
        }
        let result = JObject()
        for id in unionKeys(base, local, remote) {
            // Where a linked source is on one Mac, and what it is called, is left out of the comparison.
            func portable(_ ref: JSON) -> JSON { (ref.object?.object("linked") != nil ? StateRevision.unnamed(Value(ref)) : StateRevision.reference(Value(ref))).json }
            let l = local?[id], r = remote?[id], bp = base?[id].map(portable), lp = l.map(portable), rp = r.map(portable)
            if same(lp, rp) { result[id] = prefer == .local ? l ?? r : r ?? l; continue }
            if same(lp, bp) { result[id] = r; continue }
            if same(rp, bp) { result[id] = l; continue }
            let place = "\(noun) “\(id)”"
            guard let l, let r else {
                let winner = chooseSide(kind, [section, id], l != nil ? .local : .remote), chosen = winner == .local ? l : r
                record(kind, [section, id], place, label: "\(place) (deleted on one Mac, changed on the other; \(chosen != nil ? "kept" : "deleted"))",
                       l != nil ? "Edited on this Mac" : "Deleted", r != nil ? "Edited on other Mac" : "Deleted", winner)
                if let chosen { result[id] = chosen } else { removed.insert(ExactString(id)) }
                continue
            }
            let winner = chooseSide(kind, [section, id])
            record(kind, [section, id], "\(place) source", summarizeSource(ownedPath(l), "Linked on this Mac"), summarizeSource(ownedPath(r), "Linked on other Mac"), winner)
            result[id] = winner == .local ? l : r
        }
        return result
    }

    /// A photo as it is compared.
    private func portable(_ entry: JObject, _ format: SyncVersion) -> JObject { (format == .two ? LegacyLocator.portable(Record(entry)) : StateRevision.unnamed(.record(Record(entry))).record)?.object ?? entry }
    private func split(_ entry: JObject, _ format: SyncVersion) -> (locator: JObject, portable: JObject, meta: JObject) {
        let own = format == .two ? LegacyLocator(entry)?.fields : SourceLocator(entry)?.fields
        let fields = own ?? ["path", "linked"], locator = JObject(), compared = JObject(), meta = JObject()
        for (key, value) in entry.entries { if fields.contains(ExactString(key)) { locator[key] = value } else { meta[key] = value } }
        for (key, value) in portable(entry, format).entries where !meta.has(key) { compared[key] = value }
        return (locator, compared, meta)
    }

    func mergePhotos(_ base: JObject, _ local: JObject, _ remote: JObject, _ format: SyncVersion) -> JObject {
        let result = JObject()
        for id in unionKeys(base, local, remote) {
            let b = base[id]?.object, l = local[id]?.object, r = remote[id]?.object
            let bp = b.map { portable($0, format) }, lp = l.map { portable($0, format) }, rp = r.map { portable($0, format) }, place = "Photo “\(id)”"
            func put(_ entry: JObject?) { if let entry { result[id] = .object(entry) } }
            if same(lp, rp) { put(prefer == .local ? l ?? r : r ?? l); continue }
            if same(lp, bp) { put(r); continue }
            if same(rp, bp) { put(l); continue }
            guard let l, let r else {
                let kept = removedOrEdited(.photo, ["photos", id], place, l, r)
                if kept == nil { removedPhotos.insert(ExactString(id)) }
                put(kept)
                continue
            }
            let bSplit = b.map { split($0, format) }, lSplit = split(l, format), rSplit = split(r, format)
            let locator: JObject
            if same(lSplit.portable, rSplit.portable) { locator = prefer == .local ? lSplit.locator : rSplit.locator }
            else if same(lSplit.portable, bSplit?.portable) { locator = rSplit.locator }
            else if same(rSplit.portable, bSplit?.portable) { locator = lSplit.locator }
            else {
                let winner = chooseSide(.photo, ["photos", id, "locator"])
                record(.photo, ["photos", id, "locator"], "\(place) source", summarizeSource(lSplit.locator["path"], "This Mac’s source"), summarizeSource(rSplit.locator["path"], "Other Mac’s source"), winner)
                locator = winner == .local ? lSplit.locator : rSplit.locator
            }
            let entry = JObject(locator.entries.map { ($0.key, $0.value) })
            mergeOtherKeys(into: entry, .photo, ["photos", id], place, except: [], bSplit?.meta, lSplit.meta, rSplit.meta)
            put(entry)
        }
        return result
    }
}
