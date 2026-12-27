import Foundation

/// Says where a conflict is as the app names things: by page numbers, the template's labels and the names of the assets. `MergeConflict.location` has the names of the files, which stay as they
/// are for agents and Electron. What no version has any more keeps the name it has there.
public struct ConflictNames: Sendable {
    /// A version of the book, with this Mac's first: what this Mac removed is named as in another one.
    private let versions: [LiveBook]
    private let sheets: [ExactString: String]
    private let sources: [String: String]
    /// What is known of the photos of each version (`assets-meta.json`), by photo ID.
    private let facts: [Record]

    /// `titles`: what the list of sheets calls the sheets of the first version, by ID; the others go by the label of their layout. `sources`: what the assets are called, by `FileSource` key.
    public init(_ versions: [LiveBook], titles: [String: String] = [:], sources: [String: String] = [:], facts: [Record] = []) {
        (self.versions, self.sources, self.facts) = (versions, sources, facts)
        var sheets: [ExactString: String] = [:]
        for (at, version) in versions.enumerated() {
            for row in version.sheetList.rows where sheets[row.id] == nil {
                let number = row.pages.first?.isNumber == true ? (row.pages.allSatisfy(\.isNumber) ? "Page " : "Pages ") + row.pages : row.pages
                let title = (at == 0 ? titles[row.id.text] : nil) ?? row.name
                sheets[row.id] = number + (title.isEmpty || row.id == coverID ? "" : " “\(title)”") + (at == 0 ? "" : " on the other Mac")
            }
        }
        self.sheets = sheets
    }

    /// This Mac's book, and the portable project.json and photos.json of the others, which are read with its template. One that cannot be read gives no names. `facts`: of the photos of all of them, as JSON.
    public init(_ mine: LiveBook, others: [(project: Data, photos: Data)], titles: [String: String], sources: [String: String], facts: [Data]) {
        self.init([mine] + others.compactMap { try? LiveBook(project: Array($0.project), photos: Array($0.photos), template: mine.context.template) }, titles: titles, sources: sources,
                  facts: facts.compactMap { (try? JSONParser.parse(Array($0)))?.object.map(Record.init) })
    }

    public func location(of conflict: MergeConflict) -> String { place(conflict.path).map { $0.joined(separator: " → ") } ?? renamed(conflict) }

    /// A value of one side, where it is the ID of a photo, a text or a layout.
    /// Two that are called the same are told apart, as the user is to choose between them.
    public func summary(_ conflict: MergeConflict, _ side: MergeSide) -> String {
        func words(_ side: MergeSide) -> String { side == .local ? conflict.localSummary : conflict.remoteSummary }
        guard let own = named(conflict, words(side)) else { return words(side) }
        var detail = ""
        if let other = named(conflict, words(side == .local ? .remote : .local)), other.name == own.name, !sameBytes(other.id, own.id) {
            detail = " (" + (own.kind.flatMap { kind in zip(details(kind, own.id), details(kind, other.id)).first { $0 != nil && $1 != nil && $0 != $1 }?.0 } ?? own.id) + ")"
        }
        return own.before + "“" + own.name + "”" + detail + own.after
    }
    /// What the ID in these words is called; nil where there is none. `kind`: of an asset.
    private func named(_ conflict: MergeConflict, _ words: String) -> (before: Substring, id: String, name: String, after: Substring, kind: String?)? {
        guard let start = words.firstIndex(of: "“"), let end = words.lastIndex(of: "”") else { return nil }
        let id = String(words[words.index(after: start)..<end])
        let isBox = conflict.path.dropLast().last == "boxes", kind = !isBox ? nil : words.hasPrefix("Photo ") ? "photo" : words.hasPrefix("Text ") ? "markdown" : nil
        var name: String?
        if isBox { name = kind.flatMap { source($0, id) } }
        else if conflict.path.last == "definition" { name = versions.lazy.compactMap { layout(id, isCover: conflict.path.first == "cover", $0)?.label }.first { !$0.isEmpty } }
        else if let shown = parameter(at: conflict.path)?.optionLabels[id] { name = shown }
        return name.map { (words[..<start], id, $0, words[words.index(after: end)...], kind) }
    }

    // MARK: Where

    private func place(_ path: [String]) -> [String]? {
        guard let first = path.first else { return nil }
        let rest = Array(path.dropFirst())
        switch first {
        case "params": return ["Book settings"] + (rest.isEmpty ? [] : value(rest, versions.enumerated().map { ($0 == 0, $1.context.template.parameters, $1.parameters) }))
        case "cover": return ["Cover"] + within(rest, states(coverID, nil), isCover: true)
        case "spreads":
            guard let id = rest.first, let sheet = sheets[ExactString(id)] else { return nil }
            let rest = Array(rest.dropFirst())
            if rest.first == "pages", rest.count > 1, let side = PageSide(rawValue: rest[1]) {
                return [sheet, side == .left ? "Left page" : "Right page"] + within(Array(rest.dropFirst(2)), states(ExactString(id), side), isCover: false)
            }
            if rest == ["split"] { return [sheet, "Page layout mode"] }
            if rest == ["displaced"] { return [sheet, "Set aside"] }
            return [sheet] + within(rest, states(ExactString(id), nil), isCover: false)
        default: return nil
        }
    }
    /// The state of a sheet, or of one of its pages, in each version that has it.
    private func states(_ sheet: ExactString, _ page: PageSide?) -> [(isMine: Bool, version: LiveBook, state: Record)] {
        versions.enumerated().compactMap { at, version in
            guard let whole = version.sheet(sheet)?.record else { return nil }
            guard let page else { return (at == 0, version, whole) }
            return whole["pages"]?.record?[ExactString(page.rawValue)]?.record.map { (at == 0, version, $0) }
        }
    }
    /// An item that is counted in one version only: its number is that of another one in the other. Nothing where only one side has what holds the items, as that says so itself.
    private static func whose(_ holders: [(isMine: Bool, has: Bool)]) -> String {
        guard holders.contains(where: \.isMine), holders.contains(where: { !$0.isMine }) else { return "" }
        let here = holders.contains { $0.isMine && $0.has }, there = holders.contains { !$0.isMine && $0.has }
        return here == there ? "" : here ? " on this Mac" : " on the other Mac"
    }
    private func layout(_ id: String, isCover: Bool, _ version: LiveBook) -> Layout? { isCover ? version.context.template.coverLayouts[id] : version.context.template.layouts[id] }

    private func within(_ path: [String], _ states: [(isMine: Bool, version: LiveBook, state: Record)], isCover: Bool) -> [String] {
        guard let first = path.first else { return [] }
        let known = states.map { one in (isMine: one.isMine, layout: one.state["definition"]?.text.flatMap { layout($0.text, isCover: isCover, one.version) }, state: one.state) }
        let rest = Array(path.dropFirst())
        func values(_ state: Record, _ section: String, _ id: String) -> Record { state[ExactString(section)]?.record?[ExactString(id)]?.record?["params"]?.record ?? Record() }
        func label(_ all: [String?], or id: String) -> String { all.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? id }
        switch first {
        case "definition": return ["Layout"]
        case "params" where !rest.isEmpty: return value(rest, known.map { ($0.isMine, $0.layout?.parameters ?? OrderedMap(), $0.state["params"]?.record ?? Record()) })
        case "sets" where !rest.isEmpty: return [label(known.map { $0.layout?.boxes[rest[0]]?.label }, or: rest[0]), "Order"]
        case "elements" where !rest.isEmpty:
            let elements = known.map { $0.layout?.elements[rest[0]] }
            let name = label(elements.map { $0?.label }, or: rest[0])
            return [name] + (rest.count > 2 && rest[1] == "params" ? value(Array(rest.dropFirst(2)), zip(known, elements).map { ($0.isMine, $1?.parameters ?? OrderedMap(), values($0.state, first, rest[0])) }) : Array(rest.dropFirst()))
        case "boxes" where !rest.isEmpty:
            let boxes = known.map { PhotoSets(of: $0.state).declaration(of: rest[0], in: $0.layout, beyondMax: true) }
            // One of a set has a number.
            let holds = known.map { (isMine: $0.isMine, has: PhotoSets(of: $0.state).set(holding: rest[0]) != nil) }
            let name = label(boxes.map { $0?.label }, or: rest[0]) + Self.whose(holds)
            guard rest.count > 1 else { return [name] }
            if rest[1] == "params", rest.count > 2 { return [name] + value(Array(rest.dropFirst(2)), zip(known, boxes).map { ($0.isMine, $1?.parameters ?? OrderedMap(), values($0.state, first, rest[0])) }) }
            // A photo has a crop for each layout it was in.
            if rest[1] == "crops", rest.count > 2 {
                let template = versions.first?.context.template, layouts = isCover ? template?.coverLayouts : template?.layouts, called = layouts?[rest[2]]?.label ?? ""
                let isShared = (layouts?.entries ?? []).filter { $0.value.label == called }.count > 1
                return [name, "Crop (" + (called.isEmpty ? rest[2] : isShared ? "\(called), \(rest[2])" : called) + ")"]
            }
            return [name, ["crops": "Crop", "focus": "Focus", "rotation": "Rotation", "mirror": "Flip"][rest[1]] ?? rest[1]]
        default: return path
        }
    }
    /// A parameter, and for one item of a list which, by its place, and the field of it.
    private func value(_ path: [String], _ holders: [(isMine: Bool, parameters: OrderedMap<Parameter>, values: Record)]) -> [String] {
        let key = path[0], declared = holders.lazy.compactMap { $0.parameters[key] }.first, name = declared.map(\.label).flatMap { $0.isEmpty ? nil : $0 } ?? key
        guard path.count > 1 else { return [name] }
        let places = holders.map { $0.values[ExactString(key)]?.list?.firstIndex { $0.record?["id"]?.text == ExactString(path[1]) } }
        let whose = Self.whose(zip(holders, places).map { ($0.isMine, $1 != nil) })
        let fields = path.dropFirst(2).map { field -> String in
            if case .list(let item, _, _)? = declared?.kind, let label = item[field]?.label, !label.isEmpty { return label }
            return field
        }
        return [name, (places.lazy.compactMap { $0 }.first.map { "Item \($0 + 1)" } ?? "Item “\(path[1])”") + whose] + fields
    }
    /// The parameter of a layout or the book that has its value there.
    private func parameter(at path: [String]) -> Parameter? {
        guard path.count > 1, path[path.count - 2] == "params", let key = path.last else { return nil }
        if path.count == 2 { return versions.first?.context.template.parameters[key] }
        let isCover = path[0] == "cover", sheet = isCover ? coverID : ExactString(path[1]), page = path.count > 4 && path[2] == "pages" ? PageSide(rawValue: path[3]) : nil
        guard path.count == (isCover ? 3 : page == nil ? 4 : 6) else { return nil }
        return states(sheet, page).lazy.compactMap { one in one.state["definition"]?.text.flatMap { layout($0.text, isCover: isCover, one.version)?.parameters[key] } }.first
    }

    // MARK: Assets

    /// The words of the merge, with names for IDs and for the files of assets.
    private func renamed(_ conflict: MergeConflict) -> String {
        let path = conflict.path
        guard path.count > 1 else {
            // The order of the spreads.
            return conflict.kind == .spreadOrder ? sheets.reduce(conflict.location) { $0.replacingOccurrences(of: "“\($1.key.text)”", with: $1.value) } : conflict.location
        }
        let kinds = ["photos": "photo", "texts": "markdown", "files": "file"]
        if let kind = kinds[path[0]], let name = source(kind, path[1]) {
            let place = conflict.location.replacingOccurrences(of: "“\(path[1])”", with: "“\(name)”")
            guard path[0] == "photos", path.count == 3, let label = ["title": "Title", "caption": "Caption", "credit": "Credit", "altText": "Alt text"][path[2]] else { return place }
            return "Photo “\(name)” → " + label
        }
        if path[0] == "content", !path[1].hasPrefix("template/") {
            let isText = path[1].hasPrefix("texts/"), kind = isText ? "markdown" : "file"
            let id = versions.lazy.compactMap { version in (isText ? version.texts : version.files).value.record?.entries.first { Self.file($0.value) == path[1] }?.key.text }.first
            if let name = id.flatMap({ source(kind, $0) }) { return (isText ? "Text" : "File") + " “\(name)”" + (path.count > 2 ? " → " + path[2] : "") }
        }
        return conflict.location
    }
    private static func file(_ reference: Value) -> String? { reference.text?.text ?? reference.record?["path"]?.text?.text }
    /// What tells an asset from another of the same name, the most telling first. Two assets have the same number of them.
    private func details(_ kind: String, _ id: String) -> [String?] {
        let entry = versions.lazy.compactMap { $0.entry(kind, id) }.first, record = entry?.record, path = entry.flatMap(Self.file)
        // Another Mac's folder is not known here.
        let folder = record?["linked"]?.isTrue == true && path?.hasPrefix("/") == true ? path.map { ($0 as NSString).deletingLastPathComponent } : nil
        let library = record?["lightroom"] != nil ? "Lightroom Classic" : record?["photos"] != nil ? "Photos" : record?["linked"]?.isTrue != true && path != nil ? "in the book" : nil
        let fact = facts.lazy.compactMap { $0[ExactString(id)]?.record }.first, size = [fact?["width"], fact?["height"]].compactMap { value in if case .number(let n)? = value { JSONText.number(n) } else { nil } }
        let taken = (fact?["captured"]?.record?["dateTime"]?.text?.text).map { "taken " + $0.prefix(19).replacingOccurrences(of: "T", with: " ") }
        let name = path.map { ($0 as NSString).lastPathComponent } ?? (record?["lightroom"] ?? record?["photos"])?.record?["name"]?.text?.text
        return [name, folder.map { ($0 as NSString).lastPathComponent } ?? library, folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? library,
                taken, size.count == 2 ? size.joined(separator: " × ") : nil, path, id]
    }
    private func source(_ kind: String, _ id: String) -> String? {
        if let name = sources[kind + ":" + id], !name.isEmpty { return name }
        // Only another version has it.
        return versions.lazy.compactMap { version -> String? in
            let entry = version.entry(kind, id)
            if kind == "photo", let title = entry?.record?["title"]?.text?.text, !title.isEmpty { return title }
            return entry.flatMap(Self.file)?.split(separator: "/").last.map(String.init)
        }.first
    }
}

extension LiveBook {
    /// What the book says of an asset, by the kind of its key.
    fileprivate func entry(_ kind: String, _ id: String) -> Value? {
        switch kind {
        case "photo": photos.record[ExactString(id)]
        case "markdown": texts.value.record?[ExactString(id)]
        default: files.value.record?[ExactString(id)]
        }
    }
}
