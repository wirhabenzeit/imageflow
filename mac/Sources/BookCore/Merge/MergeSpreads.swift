extension Merger {
    // MARK: Boxes

    enum Assignment: Equatable {
        case empty, photo(String), text(String)
        init(_ box: JObject?) {
            if let id = box?.string("photo") { self = .photo(id) } else if let id = box?.string("text") { self = .text(id) } else { self = .empty }
        }
        static func == (a: Assignment, b: Assignment) -> Bool {
            switch (a, b) { case (.empty, .empty): return true; case (.photo(let x), .photo(let y)), (.text(let x), .text(let y)): return sameBytes(x, y); default: return false }
        }
        var summary: String { switch self { case .empty: return "Empty"; case .photo(let id): return "Photo “\(id)”"; case .text(let id): return "Text “\(id)”" } }
    }
    static let boxDisplayKeys = ["crops", "focus", "rotation", "mirror"]
    static let boxKnownKeys: Set<ExactString> = ["photo", "text", "crops", "focus", "rotation", "mirror", "params"]
    func displaySlice(_ box: JObject?) -> JObject? {
        let slice = JObject()
        for key in Merger.boxDisplayKeys { slice[key] = box?[key] }
        return slice.isEmpty ? nil : slice
    }

    func mergeBox(_ path: [String], _ label: String, _ base: JObject?, _ local: JObject, _ remote: JObject) -> JObject {
        let result = JObject()
        let bAssign = Assignment(base), lAssign = Assignment(local), rAssign = Assignment(remote)
        func assignContent(_ side: MergeSide) {
            let box = side == .local ? local : remote
            if box.string("photo") != nil { result["photo"] = box["photo"]; for key in Merger.boxDisplayKeys { result[key] = box[key] } }
            else if box.string("text") != nil { result["text"] = box["text"] }
        }
        func challenged(_ label2: String, _ l: String, _ r: String) {
            let winner = chooseSide(.box, path)
            record(.box, path, label, label: label2, l, r, winner)
            assignContent(winner)
        }
        if lAssign == rAssign {
            if case .photo = lAssign {
                result["photo"] = local["photo"]
                let bCrops = base?.object("crops"), lCrops = local.object("crops"), rCrops = remote.object("crops"), crops = JObject()
                for layout in unionKeys(bCrops, lCrops, rCrops) {
                    if let chosen = mergeAtomic(.box, path + ["crops", layout], "\(label) → crop (\(layout))", bCrops?[layout], lCrops?[layout], rCrops?[layout]) { crops[layout] = chosen }
                }
                if !crops.isEmpty { result["crops"] = .object(crops) }
                for field in ["focus", "rotation", "mirror"] {
                    if let chosen = mergeAtomic(.box, path + [field], "\(label) → \(field)", base?[field], local[field], remote[field]) { result[field] = chosen }
                }
            } else if case .text = lAssign { result["text"] = local["text"] }
        } else if lAssign == bAssign {
            if same(displaySlice(local), displaySlice(base)) { assignContent(.remote) }
            else { challenged("\(label) (replaced on other Mac, adjusted here)", lAssign.summary + " (adjusted)", rAssign.summary) }
        } else if rAssign == bAssign {
            if same(displaySlice(remote), displaySlice(base)) { assignContent(.local) }
            else { challenged("\(label) (replaced here, adjusted on other Mac)", lAssign.summary, rAssign.summary + " (adjusted)") }
        } else {
            challenged(conflictDetail(label, .string(lAssign.summary), .string(rAssign.summary), chooseSide(.box, path)), lAssign.summary, rAssign.summary)
        }
        result["params"] = mergeValues(.boxParam, path + ["params"], label, base?.object("params"), local.object("params"), remote.object("params"))
        mergeOtherKeys(into: result, .box, path, label, except: Merger.boxKnownKeys, base, local, remote)
        return result
    }

    // MARK: Layout states

    static let layoutKnownKeys: Set<ExactString> = ["definition", "params", "boxes", "elements", "sets"]
    func mergeLayoutState(_ path: [String], _ scope: String, field: MergeConflict.Kind, param: MergeConflict.Kind, _ base: JObject?, _ local: JObject, _ remote: JObject, skip: Set<ExactString> = []) -> JObject {
        let result = JObject()
        if let def = mergeAtomic(field, path + ["definition"], "\(scope) → layout", base?["definition"], local["definition"], remote["definition"]) { result["definition"] = def }
        result["params"] = mergeValues(param, path + ["params"], scope, base?.object("params"), local.object("params"), remote.object("params"))

        let bBoxes = base?.object("boxes"), lBoxes = local.object("boxes"), rBoxes = remote.object("boxes")
        let boxes = JObject()
        for id in unionKeys(bBoxes, lBoxes, rBoxes) {
            let b = bBoxes?.object(id), l = lBoxes?.object(id), r = rBoxes?.object(id)
            let boxPath = path + ["boxes", id], label = "\(scope) → box “\(id)”"
            let merged: JObject?
            if let value = unchallenged(b, l, r) { merged = value }
            else if let l, let r { merged = mergeBox(boxPath, label, b, l, r) }
            else { merged = removedOrEdited(.box, boxPath, label, l, r) }
            if let merged { boxes[id] = .object(merged) }
        }
        result["boxes"] = .object(boxes)

        // Photo sets: each set's order of item keys, over the items whose box survived with a photo.
        let bSets = base?.object("sets"), lSets = local.object("sets"), rSets = remote.object("sets"), sets = JObject()
        func members(_ sets: JObject?, _ set: String) -> [String] { sets?.array(set)?.items.compactMap(\.string) ?? [] }
        var placed = Set<ExactString>()
        for set in unionKeys(bSets, lSets, rSets) {
            let b = members(bSets, set), l = members(lSets, set), r = members(rSets, set)
            for key in b + l + r { if let box = boxes[key]?.object, (box.string("photo") ?? "").isEmpty { boxes[key] = nil } }
            let setPath = path + ["sets", set], winner = chooseSide(field, setPath)
            let order = mergeIDSequence(b, l, r, prefer: winner) { boxes.has($0) && !placed.contains(ExactString($0)) }
            if order.conflicted { recordOrder(field, setPath, "\(scope) → photo set “\(set)” order", winner) }
            for key in order.ids { placed.insert(ExactString(key)) }
            if !order.ids.isEmpty { sets[set] = .list(order.ids.map(JSON.string)) }
        }
        if !sets.isEmpty { result["sets"] = .object(sets) }

        let bElements = base?.object("elements"), lElements = local.object("elements"), rElements = remote.object("elements"), elements = JObject()
        for id in unionKeys(bElements, lElements, rElements) {
            let b = bElements?.object(id), l = lElements?.object(id), r = rElements?.object(id), elementPath = path + ["elements", id]
            if let value = unchallenged(b, l, r) { if let value { elements[id] = .object(value) }; continue }
            guard let l, let r else {
                if let kept = removedOrEdited(.elementParam, elementPath, "\(scope) → element “\(id)”", l, r) { elements[id] = .object(kept) }
                continue
            }
            let merged = JObject([("params", mergeValues(.elementParam, elementPath + ["params"], "\(scope) → \(id)", b?.object("params"), l.object("params"), r.object("params")))])
            mergeOtherKeys(into: merged, .elementParam, elementPath, "\(scope) → \(id)", except: ["params"], b, l, r)
            elements[id] = .object(merged)
        }
        result["elements"] = .object(elements)
        mergeOtherKeys(into: result, field, path, scope, except: Merger.layoutKnownKeys.union(skip), base, local, remote)
        return result
    }

    /// `mergeDisplaced`: what a layout change set aside, merged as multisets. What both began with goes first and the rest in an order of its own, so that it does not
    /// matter which side is which: two Macs that decide the same make the same book.
    func mergeDisplaced(_ path: [String], _ scope: String, _ base: JSON?, _ local: JSON?, _ remote: JSON?) -> JSON? {
        // In dispute there is nothing to count from.
        if let base, base.array == nil || hasDispute(Value(base)) { return mergeAtomic(.spreadField, path + ["displaced"], "\(scope) → set aside", base, local, remote) }
        let b = base?.array?.items ?? [], l = local?.array?.items ?? [], r = remote?.array?.items ?? []
        func result(_ items: [JSON]) -> JSON? { items.isEmpty ? nil : .list(items) }
        if same(.list(l), .list(r)) || same(.list(r), .list(b)) { return result(l) }
        if same(.list(l), .list(b)) { return result(r) }
        /// Equal for equal content, whatever the order of the keys (`canonicalJson`).
        func sorted(_ value: JSON) -> JSON {
            if let object = value.object { return .record(object.entries.sorted { precedes($0.key, $1.key) }.map { ($0.key, sorted($0.value)) }) }
            return value.array.map { .list($0.items.map(sorted)) } ?? value
        }
        func keys(_ items: [JSON]) -> [[UInt8]] { items.map { JSONText.compact(Value(sorted($0))) } }
        func count(_ keys: [[UInt8]]) -> [[UInt8]: Int] { keys.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
        let bKeys = keys(b), lKeys = keys(l), rKeys = keys(r), bCount = count(bKeys), lCount = count(lKeys), rCount = count(rKeys)
        var emitted: [[UInt8]: Int] = [:], out: [JSON] = []
        let added = zip(l + r, lKeys + rKeys).sorted { $0.1.lexicographicallyPrecedes($1.1) }
        for (item, key) in Array(zip(b, bKeys)) + added {
            let want = lCount[key, default: 0] + rCount[key, default: 0] - bCount[key, default: 0]
            if emitted[key, default: 0] < want { out.append(item); emitted[key, default: 0] += 1 }
        }
        return result(out)
    }

    func mergeSpread(_ id: String, _ base: JObject?, _ local: JObject, _ remote: JObject) -> JObject {
        let scope = "Spread “\(id)”", path = ["spreads", id]
        let result = JObject([("id", .string(id))])
        for (key, value) in mergeLayoutState(path, scope, field: .spreadField, param: .spreadParam, base, local, remote, skip: ["id", "pages", "split", "displaced"]).entries { result[key] = value }
        let bPages = base?.object("pages"), lPages = local.object("pages"), rPages = remote.object("pages"), pages = JObject()
        for side in ["left", "right"] {
            let b = bPages?.object(side), l = lPages?.object(side), r = rPages?.object(side), pagePath = path + ["pages", side]
            let merged: JObject?
            if let value = unchallenged(b, l, r) { merged = value }
            else if let l, let r { merged = mergeLayoutState(pagePath, "\(scope) (\(side) page)", field: .spreadField, param: .spreadParam, b, l, r) }
            else { merged = removedOrEdited(.spreadField, pagePath, "\(scope) (\(side) page)", detail: "\(scope) (\(side) page", l, r) }
            if let merged { pages[side] = .object(merged) }
        }
        mergeOtherKeys(into: pages, .spreadField, path + ["pages"], "\(scope) → pages", except: ["left", "right"], bPages, lPages, rPages)
        if !pages.isEmpty { result["pages"] = .object(pages) }
        let split = mergeAtomic(.spreadField, path + ["split"], "\(scope) → page layout mode", base?["split"], local["split"], remote["split"])
        if split?.bool == true, pages.has("left") || pages.has("right") { result["split"] = .bool(true) }
        if let displaced = mergeDisplaced(path, scope, base?["displaced"], local["displaced"], remote["displaced"]) { result["displaced"] = displaced }
        return result
    }
}
