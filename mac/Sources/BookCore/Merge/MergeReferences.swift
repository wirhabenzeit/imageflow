/// What a merged book uses, by ID in the order it is met.
struct BookReferences { var photos = OrderedMap<Bool>(), texts = OrderedMap<Bool>(), files = OrderedMap<Bool>() }

extension Merger {
    /// `referencedIds`: what the boxes place and the parameter values name.
    func referencedIDs(_ project: JObject, photos: Set<ExactString>, texts: Set<ExactString>, files: Set<ExactString>) -> BookReferences {
        var refs = BookReferences()
        func inspect(_ box: JObject?) {
            if let id = box?.string("photo"), !id.isEmpty { refs.photos[id] = true }
            if let id = box?.string("text"), !id.isEmpty { refs.texts[id] = true }
        }
        func states(_ spread: JObject) -> [JObject] { [spread] + ["left", "right"].compactMap { spread.object("pages")?[$0]?.object } }
        func boxes(_ spread: JObject) -> [JObject] {
            states(spread).flatMap { ($0.object("boxes")?.allValues ?? []).compactMap(\.object) } + (spread.array("displaced")?.items ?? []).compactMap { $0.object?.object("state") }
        }
        let cover = project.object("cover"), spreads = (project.array("spreads")?.items ?? []).compactMap(\.object)
        for box in cover?.object("boxes")?.allValues ?? [] { inspect(box.object) }
        for spread in spreads { boxes(spread).forEach(inspect) }
        func name(_ value: JSON) {
            guard let id = value.string else { return }
            let key = ExactString(id)
            if photos.contains(key) { refs.photos[id] = true }
            if texts.contains(key) { refs.texts[id] = true }
            if files.contains(key) { refs.files[id] = true }
        }
        func inspectValues(_ values: JObject?) {
            for value in values?.allValues ?? [] {
                if let list = value.array { for item in list.items { for (key, field) in item.object?.entries ?? [] where !sameBytes(key, "id") { name(field) } } } else { name(value) }
            }
        }
        inspectValues(project.object("params"))
        for sheet in spreads + (cover.map { [$0] } ?? []) {
            for state in states(sheet) {
                inspectValues(state.object("params"))
                for element in state.object("elements")?.allValues ?? [] { inspectValues(element.object?.object("params")) }
            }
            for box in boxes(sheet) { inspectValues(box.object("params")) }
        }
        return refs
    }

    /// A photo, text or file one side deleted while the merged book uses it: kept, and reported.
    func restoreReferenced(_ kind: MergeConflict.Kind, _ section: String, _ noun: String, _ ids: [String], into merged: JObject, _ base: JObject?, _ local: JObject?, _ remote: JObject?, removed: inout Set<ExactString>) {
        func present(_ v: JSON?) -> JSON? { v?.isNull == true ? nil : v }
        for id in ids where !merged.has(id) && !removed.contains(ExactString(id)) {
            guard let restored = present(local?[id]) ?? present(remote?[id]) ?? base?[id].flatMap({ hasDispute(Value($0)) ? nil : $0 }) else { continue }
            let here = local?.has(id) ?? false, there = remote?.has(id) ?? false, path = [section, id, "referenced"], place = "\(noun) “\(id)”"
            let keeping: MergeSide = here ? .local : .remote, winner = chooseSide(kind, path, keeping)
            if winner == keeping { merged[id] = restored } else { removed.insert(ExactString(id)) }
            record(kind, path, place, label: "\(place) (removed on one Mac, used on the other; \(winner == keeping ? "kept" : "removed"))",
                   here ? "Used on this Mac" : "Removed", there ? "Used on other Mac" : "Removed", winner)
        }
    }

    /// `stripDeletedReferences`: takes what was removed by choice out of every box and parameter, in place.
    func stripDeletedReferences(_ project: JObject) {
        if removedPhotos.isEmpty && removedTexts.isEmpty && removedFiles.isEmpty { return }
        func isRemoved(_ value: JSON) -> Bool { value.string.map(ExactString.init).map { removedPhotos.contains($0) || removedTexts.contains($0) || removedFiles.contains($0) } ?? false }
        func holds(_ box: JObject, _ key: String, _ removed: Set<ExactString>) -> Bool { box[key]?.string.map { removed.contains(ExactString($0)) } ?? false }
        func cleanParams(_ params: JObject?) {
            guard let params else { return }
            for (key, value) in params.entries {
                if isRemoved(value) { params[key] = nil }
                for item in (value.array?.items ?? []).compactMap(\.object) { for (field, held) in item.entries where !sameBytes(field, "id") && isRemoved(held) { item[field] = nil } }
            }
        }
        func cleanBox(_ box: JObject) {
            if holds(box, "photo", removedPhotos) { for key in ["photo"] + Merger.boxDisplayKeys { box[key] = nil } }
            if holds(box, "text", removedTexts) { box["text"] = nil }
            cleanParams(box.object("params"))
        }
        func cleanLayout(_ layout: JObject) {
            cleanParams(layout.object("params"))
            if let boxes = layout.object("boxes") {
                for (key, box) in boxes.entries { if let box = box.object, holds(box, "photo", removedPhotos) { PhotoSetEdit.remove(key, from: layout) } }
                for box in boxes.allValues { if let box = box.object { cleanBox(box) } }
            }
            for element in layout.object("elements")?.allValues ?? [] { cleanParams(element.object?.object("params")) }
        }
        cleanParams(project.object("params"))
        if let cover = project.object("cover") { cleanLayout(cover) }
        for spread in (project.array("spreads")?.items ?? []).compactMap(\.object) {
            cleanLayout(spread)
            if let displaced = spread.array("displaced") {
                let kept = displaced.items.filter { item in
                    guard let state = item.object?.object("state") else { return true }
                    cleanBox(state)
                    return state.has("photo") || state.has("text")
                }
                spread["displaced"] = kept.isEmpty ? nil : .list(kept)
            }
            for side in ["left", "right"] { if let page = spread.object("pages")?.object(side) { cleanLayout(page) } }
        }
    }
}
