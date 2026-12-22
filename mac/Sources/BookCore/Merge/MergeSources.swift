extension Merger {
    func mergeSourceRefs(_ kind: MergeConflict.Kind, _ section: String, _ noun: String, _ base: JObject?, _ local: JObject?, _ remote: JObject?, removed: inout Set<ExactString>) -> JObject {
        // A linked path is one Mac's own, so it is left out of the comparison.
        func portable(_ ref: JSON?) -> JSON? {
            guard let o = ref?.object, o["linked"]?.bool == true else { return ref }
            let out = JObject([("linked", .bool(true))])
            if let dialect = o.string("dialect"), !dialect.isEmpty { out["dialect"] = .string(dialect) }
            return .object(out)
        }
        func ownedPath(_ ref: JSON) -> JSON? {
            if ref.string != nil { return ref }
            guard let o = ref.object, o["linked"]?.bool != true, let path = o["path"], path.string != nil else { return nil }
            return path
        }
        let result = JObject()
        for id in unionKeys(base, local, remote) {
            let l = local?[id], r = remote?[id], bp = portable(base?[id]), lp = portable(l), rp = portable(r)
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

    /// `portableEntry`: a photo's entry without what is this Mac's own.
    func portableEntry(_ entry: JObject) -> JObject {
        guard let locator = SourceLocator(entry) else { return entry }
        let written = Set(locator.written.map { ExactString($0.0) }), out = JObject()
        for (key, value) in entry.entries where !written.contains(ExactString(key)) { out[key] = value }
        switch locator {
        case .package(let path): out["path"] = .string(path)
        case .linked: out["linked"] = .bool(true)
        case .lightroom(let catalog, let uuid, _): out["lightroom"] = .record([("catalog", .string(catalog)), ("uuid", .string(uuid))])
        case .photos(let cloud, _, _): out["photos"] = .record([("cloud", .string(cloud))])
        }
        return out
    }
    func splitPhotoEntry(_ entry: JObject) -> (locator: JObject, portable: JObject, meta: JObject) {
        let fields = SourceLocator(entry)?.fields ?? ["path", "linked"], locator = JObject(), portable = JObject(), meta = JObject()
        for (key, value) in entry.entries { if fields.contains(ExactString(key)) { locator[key] = value } else { meta[key] = value } }
        for (key, value) in portableEntry(entry).entries where !meta.has(key) { portable[key] = value }
        return (locator, portable, meta)
    }

    func mergePhotos(_ base: JObject, _ local: JObject, _ remote: JObject) -> JObject {
        let result = JObject()
        for id in unionKeys(base, local, remote) {
            let b = base[id]?.object, l = local[id]?.object, r = remote[id]?.object
            let bp = b.map(portableEntry), lp = l.map(portableEntry), rp = r.map(portableEntry), place = "Photo “\(id)”"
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
            let bSplit = b.map(splitPhotoEntry), lSplit = splitPhotoEntry(l), rSplit = splitPhotoEntry(r)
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
