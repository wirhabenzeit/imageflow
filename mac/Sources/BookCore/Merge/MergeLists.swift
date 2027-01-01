/// A list of items with unique, non-empty string IDs.
func idItems(_ value: JSON?) -> [(id: String, item: JObject)]? {
    guard let a = value?.array else { return nil }
    var seen = Set<ExactString>(), out: [(id: String, item: JObject)] = []
    for item in a.items {
        guard let o = item.object, let id = o.string("id"), !id.isEmpty, seen.insert(ExactString(id)).inserted else { return nil }
        out.append((id, o))
    }
    return out
}

func idItems(_ value: Value?) -> [(id: String, item: Record)]? {
    guard let list = value?.list else { return nil }
    var seen = Set<ExactString>()
    let items = list.compactMap { item in item.record.flatMap { record in record.string("id").flatMap { !$0.isEmpty && seen.insert(ExactString($0)).inserted ? (id: $0, item: record) : nil } } }
    return items.count == list.count ? items : nil
}

extension Merger {
    /// List items and spreads: records by ID, of which one side may have deleted some, and their order.
    func mergeByID(_ base: [(id: String, item: JObject)], _ local: [(id: String, item: JObject)], _ remote: [(id: String, item: JObject)],
                   deleteKind: MergeConflict.Kind, orderKind: MergeConflict.Kind, path: [String], location: (String) -> String,
                   merge: (String, JObject?, JObject, JObject) -> JObject) -> (items: [JSON], order: MergedSequence, winner: MergeSide) {
        func map(_ items: [(id: String, item: JObject)]) -> OrderedMap<JObject> { var m = OrderedMap<JObject>(); for (id, item) in items { m[id] = item }; return m }
        let bMap = map(base), lMap = map(local), rMap = map(remote)
        var merged = OrderedMap<JObject>(), seen = Set<ExactString>()
        for id in bMap.keys + lMap.keys + rMap.keys where seen.insert(ExactString(id)).inserted {
            let b = bMap[id], l = lMap[id], r = rMap[id]
            if let l, let r { merged[id] = merge(id, b, l, r); continue }
            guard let edited = l ?? r else { continue }
            guard let b else { merged[id] = edited; continue }
            if same(edited, b) { continue }
            let mine: MergeSide = l != nil ? .local : .remote, winner = chooseSide(deleteKind, path + [id], mine)
            if winner == mine { merged[id] = edited }
            let place = location(id), fate = winner == mine ? "kept" : "deleted"
            record(deleteKind, path + [id], place, label: l != nil ? "\(place) (deleted on other Mac, edited here; \(fate))" : "\(place) (deleted here, edited on other Mac; \(fate))",
                   l != nil ? "Edited on this Mac" : "Deleted", r != nil ? "Edited on other Mac" : "Deleted", winner)
        }
        let winner = chooseSide(orderKind, path)
        let order = mergeIDSequence(base.map(\.id), local.map(\.id), remote.map(\.id), prefer: winner) { merged.has($0) }
        return (order.ids.compactMap { merged[$0].map(JSON.object) }, order, winner)
    }
    func recordOrder(_ kind: MergeConflict.Kind, _ path: [String], _ location: String, _ winner: MergeSide) { record(kind, path, location, "This Mac’s order", "Other Mac’s order", winner) }

    func mergeListParameter(_ kind: MergeConflict.Kind, _ path: [String], _ label: String, _ base: [(id: String, item: JObject)], _ local: [(id: String, item: JObject)], _ remote: [(id: String, item: JObject)]) -> JSON {
        let merged = mergeByID(base, local, remote, deleteKind: kind, orderKind: kind, path: path, location: { "\(label) [\($0)]" }) { id, b, l, r in
            mergeRecords(b, l, r, choose: { self.chooseSide(kind, path + [id] + $0) }) { field, lv, rv, winner in
                let place = "\(label) [\(id)] → \(field.joined(separator: "."))"
                self.record(kind, path + [id] + field, place, label: conflictDetail(place, lv, rv, winner), summarizeValue(lv, "This Mac’s value"), summarizeValue(rv, "Other Mac’s value"), winner)
            }
        }
        if merged.order.conflicted { recordOrder(kind, path, "\(label) order", merged.winner) }
        return .list(merged.items)
    }

    func mergeValues(_ kind: MergeConflict.Kind, _ path: [String], _ scope: String, _ base: JObject?, _ local: JObject?, _ remote: JObject?) -> JSON {
        let result = JObject()
        for key in unionKeys(base, local, remote) {
            let b = base?[key], l = local?[key], r = remote?[key]
            if same(l, r) || same(r, b) { result[key] = l; continue }
            if same(l, b) { result[key] = r; continue }
            if let li = idItems(l), let ri = idItems(r), let bi = b == nil ? [] : idItems(b) { result[key] = mergeListParameter(kind, path + [key], "\(scope) → \(key)", bi, li, ri) }
            else { result[key] = mergeAtomic(kind, path + [key], "\(scope) → \(key)", b, l, r) }
        }
        return .object(result)
    }
    /// Keys this version does not know, and others that merge as a whole.
    func mergeOtherKeys(into result: JObject, _ kind: MergeConflict.Kind, _ path: [String], _ scope: String, except known: Set<ExactString>, _ base: JObject?, _ local: JObject?, _ remote: JObject?) {
        for key in unionKeys(base, local, remote) where !known.contains(ExactString(key)) {
            if let chosen = mergeAtomic(kind, path + [key], "\(scope) → \(key)", base?[key], local?[key], remote?[key]) { result[key] = chosen }
        }
    }
}
