import Foundation

/// Says where a conflict is as the app names things: by page numbers, the template's labels and the names of the assets. `MergeConflict.location` has the names of the files, which stay as they
/// are for agents and Electron. What no version has any more keeps the name it has there.
public struct ConflictNames: Sendable {
    /// A version of the book, with this Mac's first: what this Mac removed is named as in another one.
    private let versions: [LiveBook]
    private let sheets: [ExactString: String]
    private let sources: [String: String]

    /// `titles`: what the list of sheets calls the sheets of the first version, by ID; the others go by the label of their layout. `sources`: what the assets are called, by `FileSource` key.
    public init(_ versions: [LiveBook], titles: [String: String] = [:], sources: [String: String] = [:]) {
        (self.versions, self.sources) = (versions, sources)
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

    /// This Mac's book, and the portable project.json and photos.json of the others, which are read with its template. One that cannot be read gives no names.
    public init(_ mine: LiveBook, others: [(project: Data, photos: Data)], titles: [String: String], sources: [String: String]) {
        self.init([mine] + others.compactMap { try? LiveBook(project: Array($0.project), photos: Array($0.photos), template: mine.context.template) }, titles: titles, sources: sources)
    }

    public func location(of conflict: MergeConflict) -> String { place(conflict.path).map { $0.joined(separator: " → ") } ?? renamed(conflict) }

    /// A value of one side, where it is the ID of a photo, a text or a layout.
    public func summary(_ conflict: MergeConflict, _ side: MergeSide) -> String {
        let words = side == .local ? conflict.localSummary : conflict.remoteSummary
        guard let start = words.firstIndex(of: "“"), let end = words.lastIndex(of: "”") else { return words }
        let id = String(words[words.index(after: start)..<end])
        var name: String?
        if conflict.path.dropLast().last == "boxes" { name = words.hasPrefix("Photo ") ? source("photo", id) : words.hasPrefix("Text ") ? source("markdown", id) : nil }
        else if conflict.path.last == "definition" { name = versions.lazy.compactMap { layout(id, isCover: conflict.path.first == "cover", $0)?.label }.first { !$0.isEmpty } }
        else if let shown = parameter(at: conflict.path)?.optionLabels[id] { name = shown }
        return name.map { words[..<start] + "“" + $0 + "”" + words[words.index(after: end)...] } ?? words
    }

    // MARK: Where

    private func place(_ path: [String]) -> [String]? {
        guard let first = path.first else { return nil }
        let rest = Array(path.dropFirst())
        switch first {
        case "params": return ["Book settings"] + (rest.isEmpty ? [] : value(rest, versions.map { ($0.context.template.parameters, $0.parameters) }))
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
    private func states(_ sheet: ExactString, _ page: PageSide?) -> [(LiveBook, Record)] {
        versions.compactMap { version in
            guard let whole = version.sheet(sheet)?.record else { return nil }
            guard let page else { return (version, whole) }
            return whole["pages"]?.record?[ExactString(page.rawValue)]?.record.map { (version, $0) }
        }
    }
    private func layout(_ id: String, isCover: Bool, _ version: LiveBook) -> Layout? { isCover ? version.context.template.coverLayouts[id] : version.context.template.layouts[id] }

    private func within(_ path: [String], _ states: [(LiveBook, Record)], isCover: Bool) -> [String] {
        guard let first = path.first else { return [] }
        let known = states.compactMap { version, state in state["definition"]?.text.flatMap { layout($0.text, isCover: isCover, version) }.map { (layout: $0, state: state) } }
        let rest = Array(path.dropFirst())
        func values(_ state: Record, _ section: String, _ id: String) -> Record { state[ExactString(section)]?.record?[ExactString(id)]?.record?["params"]?.record ?? Record() }
        func label(_ all: [String?], or id: String) -> String { all.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? id }
        switch first {
        case "definition": return ["Layout"]
        case "params" where !rest.isEmpty: return value(rest, known.map { ($0.layout.parameters, $0.state["params"]?.record ?? Record()) })
        case "sets" where !rest.isEmpty: return [label(known.map { $0.layout.boxes[rest[0]]?.label }, or: rest[0]), "Order"]
        case "elements" where !rest.isEmpty:
            let elements = known.compactMap { one in one.layout.elements[rest[0]].map { ($0, values(one.state, first, rest[0])) } }
            let name = label(elements.map(\.0.label), or: rest[0])
            return [name] + (rest.count > 2 && rest[1] == "params" ? value(Array(rest.dropFirst(2)), elements.map { ($0.0.parameters, $0.1) }) : Array(rest.dropFirst()))
        case "boxes" where !rest.isEmpty:
            let boxes = known.compactMap { one in PhotoSets(of: one.state).declaration(of: rest[0], in: one.layout, beyondMax: true).map { ($0, values(one.state, first, rest[0])) } }
            let name = label(boxes.map(\.0.label), or: rest[0])
            guard rest.count > 1 else { return [name] }
            if rest[1] == "params", rest.count > 2 { return [name] + value(Array(rest.dropFirst(2)), boxes.map { ($0.0.parameters, $0.1) }) }
            return [name, ["crops": "Crop", "focus": "Focus", "rotation": "Rotation", "mirror": "Flip"][rest[1]] ?? rest[1]]
        default: return path
        }
    }
    /// A parameter, and for one item of a list which, by its place, and the field of it.
    private func value(_ path: [String], _ holders: [(OrderedMap<Parameter>, Record)]) -> [String] {
        let key = path[0], declared = holders.lazy.compactMap { $0.0[key] }.first, name = declared.map(\.label).flatMap { $0.isEmpty ? nil : $0 } ?? key
        guard path.count > 1 else { return [name] }
        let at = holders.lazy.compactMap { $0.1[ExactString(key)]?.list?.firstIndex { $0.record?["id"]?.text == ExactString(path[1]) } }.first
        let fields = path.dropFirst(2).map { field -> String in
            if case .list(let item, _, _)? = declared?.kind, let label = item[field]?.label, !label.isEmpty { return label }
            return field
        }
        return [name, at.map { "Item \($0 + 1)" } ?? "Item “\(path[1])”"] + fields
    }
    /// The parameter of a layout or the book that has its value there.
    private func parameter(at path: [String]) -> Parameter? {
        guard path.count > 1, path[path.count - 2] == "params", let key = path.last else { return nil }
        if path.count == 2 { return versions.first?.context.template.parameters[key] }
        let isCover = path[0] == "cover", sheet = isCover ? coverID : ExactString(path[1]), page = path.count > 4 && path[2] == "pages" ? PageSide(rawValue: path[3]) : nil
        guard path.count == (isCover ? 3 : page == nil ? 4 : 6) else { return nil }
        return states(sheet, page).lazy.compactMap { version, state in state["definition"]?.text.flatMap { layout($0.text, isCover: isCover, version)?.parameters[key] } }.first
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
    private func source(_ kind: String, _ id: String) -> String? {
        if let name = sources[kind + ":" + id], !name.isEmpty { return name }
        // Only another version has it.
        return versions.lazy.compactMap { version -> String? in
            let entry: Value? = switch kind {
            case "photo": version.photos.record[ExactString(id)]
            case "markdown": version.texts.value.record?[ExactString(id)]
            default: version.files.value.record?[ExactString(id)]
            }
            if kind == "photo", let title = entry?.record?["title"]?.text?.text, !title.isEmpty { return title }
            return entry.flatMap(Self.file)?.split(separator: "/").last.map(String.init)
        }.first
    }
}
