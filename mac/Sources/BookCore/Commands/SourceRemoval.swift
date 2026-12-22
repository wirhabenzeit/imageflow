// Taking photos, texts and files out of the book with every use of them: `removeFromBook` of src/source-removal.ts, and
// `clearFileAssignments` of src/asset-usage.ts.

extension CommandRun {
    /// Takes photos or texts off the list and out of every box, shown or not: a photo with its crops, focus and orientation,
    /// an item of a photo set as a whole. `places` is where they are.
    mutating func remove(_ content: Content, _ sources: Set<ExactString>, from places: [SourcePlace]) throws {
        for place in places {
            // Of the cover, TypeScript changes a copy, whose boxes are those of the cover itself.
            Self.clear(content, sources, in: place.id == coverID ? place.sheet.shallowCopy() : place.sheet)
            try save(place.sheet, asSheet: place.id)
        }
        // An empty list of things set aside goes from every spread, also from one that held none of the sources.
        for (position, sheet) in book.spreads.enumerated() where sheet.record["displaced"]?.list?.isEmpty == true {
            let copy = sheet.record.object
            copy["displaced"] = nil
            try save(copy, asSpreadAt: position)
        }
        if content == .photo { try save(photos: book.photos.record.without(sources)) } else { try save(texts: (book.texts.value.record ?? Record()).without(sources)) }
    }

    private static func clear(_ content: Content, _ sources: Set<ExactString>, in sheet: JObject) {
        func isGone(_ box: JObject?) -> Bool { box?.string(content.key).map { sources.contains(ExactString($0)) } ?? false }
        if content == .photo {
            let locations: [StateLocation] = [.spread, .page(.left), .page(.right)]
            for state in locations.compactMap({ $0.state(in: sheet) }) {
                for (id, box) in state.object("boxes")?.entries ?? [] where isGone(box.object) { PhotoSetEdit.remove(id, from: state) }
            }
        }
        for stored in storedBoxes(sheet) where isGone(stored.state) {
            for key in content == .photo ? ["photo", "crops", "focus", "rotation", "mirror"] : ["text"] { stored.state[key] = nil }
        }
        if let displaced = sheet.array("displaced") {
            let left = displaced.items.filter { Content(of: $0.object?.object("state")) != nil }
            sheet["displaced"] = left.isEmpty ? nil : .list(left)
        }
    }

    /// Where a file was assigned.
    struct FileUse { let file: ExactString
        /// nil for a parameter of the whole document.
        let sheet: ExactString?
    }
    /// Takes files off the list and out of every saved value: a parameter goes back to its default, as does the field of a
    /// list's item. Answers where each was, in the order of `files`.
    mutating func remove(files: [ExactString]) throws -> [FileUse] {
        let gone = Set(files)
        var found: [(sheet: ExactString?, files: Set<ExactString>)] = []
        let parameters = book.parameters.object, inDocument = Self.clear(gone, in: parameters)
        if !inDocument.isEmpty {
            found.append((nil, inDocument))
            save(parameters: parameters)
        }
        for sheet in storedSheets {
            let copy = sheet.record.object
            let inSheet = Self.parameters(of: copy).reduce(into: Set<ExactString>()) { $0.formUnion(Self.clear(gone, in: $1)) }
            if inSheet.isEmpty { continue }
            found.append((sheet.id, inSheet))
            try save(copy, asSheet: sheet.id)
        }
        try save(files: (book.files.value.record ?? Record()).without(gone))
        return files.flatMap { file in found.filter { $0.files.contains(file) }.map { FileUse(file: file, sheet: $0.sheet) } }
    }
    /// `parameterValues`: the saved values of a sheet, in all its states, their elements and boxes, and set aside.
    private static func parameters(of sheet: JObject) -> [JObject] {
        let locations: [StateLocation] = [.spread, .page(.left), .page(.right)]
        let states = locations.compactMap { $0.state(in: sheet) }
        let elements = states.flatMap { $0.object("elements")?.allValues ?? [] }.compactMap(\.object)
        return (states + elements + storedBoxes(sheet).map(\.state)).compactMap { $0.object("params") }
    }
    /// Takes the files out of these values and answers which there were. Any text that is a file's ID counts as that file,
    /// whatever the parameter is for.
    private static func clear(_ gone: Set<ExactString>, in parameters: JObject) -> Set<ExactString> {
        var found = Set<ExactString>()
        func isGone(_ value: JSON) -> Bool {
            guard let id = value.string.map(ExactString.init), gone.contains(id) else { return false }
            found.insert(id)
            return true
        }
        for (key, value) in parameters.entries {
            if isGone(value) { parameters[key] = nil }
            for item in (value.array?.items ?? []).compactMap(\.object) {
                for (field, assigned) in item.entries where !sameBytes(field, "id") && isGone(assigned) { item[field] = nil }
            }
        }
        return found
    }
}

private extension Record {
    func without(_ keys: Set<ExactString>) -> JObject {
        JObject(entries.filter { !keys.contains($0.key) }.map { ($0.key.text, $0.value.json) })
    }
}
