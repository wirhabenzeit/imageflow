import Foundation
import ImageFlowBookCore

/// What the Inspector, the book's settings and the section of a selected photo show: settings as `InspectorModel` describes them, and what is beside them. The app
/// makes it from the book itself (`SwiftPanels`) or, in a window whose book the document service edits, from what that says (`init(_: InspectorState)`).
struct InspectorForm: Equatable {
    /// Settings with the values that their conditions read.
    struct Settings: Equatable {
        var items: [InspectorModel.Item] = []
        var values = Record()
    }
    struct SelectedPhoto: Equatable {
        var label = "", box = ""
        var photo: SelectedPhotoState.Photo?
        var caption: SelectedPhotoState.Caption?
        /// Those of the box, and those marked on it besides.
        var own = Settings(), attached: [Settings] = []
    }
    /// A file of the book, for a setting that names one.
    struct File: Equatable {
        let id: String, name: String, path: String
        func isAccepted(_ extensions: [String]) -> Bool { extensions.contains { path.lowercased().hasSuffix($0) } }
    }

    var spreadId = "", page: String?, layout: String?
    var title = "", readOnly = false
    /// The settings are those of the layout before: which of them the page edits is not known yet.
    var isHeld = false
    /// Why the sheet has no settings, for the user.
    var notice: String?
    var axes: [InspectorModel.Family.Axis] = []
    var sheet = Settings(), book = Settings()
    /// nil where files cannot be chosen: a setting that names one is then only shown.
    var files: [File]?
    var contents: [SpreadContentItem] = [], contentsTitle: String?
    /// The texts marked on the page are in `contents`. The document service leaves them to the window.
    var listsTexts = false
    var formats: FormatChoices?
    var documentEditors: [DocumentEditorEntry] = []
    var selectedPhoto: SelectedPhoto?

    static let empty = InspectorForm()

    /// What the controls show, in the book with this revision.
    func basis(_ revision: String?) -> ControlBasis { ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout) }
    func photoBasis(_ revision: String?) -> ControlBasis {
        ControlBasis(revision: revision, spread: spreadId, page: page, layout: layout, box: selectedPhoto?.box, photo: selectedPhoto?.photo?.id)
    }
    /// The setting with this path, wherever it is shown.
    func field(_ path: String) -> InspectorModel.Field? {
        let photo = selectedPhoto.map { [$0.own] + $0.attached } ?? []
        return ([sheet, book] + photo).lazy.flatMap(\.items.fields).first { $0.target.editPath == path }
    }
}

extension ParameterAddress {
    /// As the requests to the document service name it.
    var scope: String { sheet == nil ? "document" : "spread" }
}

// MARK: From the document service

extension InspectorForm {
    init(_ state: InspectorState) {
        let sheetID = ExactString(state.spreadId), side = state.page.flatMap(PageSide.init)
        func target(_ field: ParameterField) -> ParameterAddress? {
            if let path = field.path { return ParameterAddress(path: path, sheet: sheetID, page: side) }
            return field.scope == "document" ? ParameterAddress(sheet: nil, key: ExactString(field.key)) : ParameterAddress(sheet: sheetID, page: side, key: ExactString(field.key))
        }
        func items(_ sections: [ParameterSection], _ belongs: (ParameterField) -> Bool = { _ in true }) -> [InspectorModel.Item] {
            sections.flatMap { section -> [InspectorModel.Item] in
                let fields = section.fields.filter(belongs).compactMap { field in target(field).map { InspectorModel.Item.field(InspectorModel.Field(field, $0)) } }
                if fields.isEmpty || section.title == nil && section.description == nil && section.when == nil { return fields }
                return [.group(.init(label: section.title ?? "", description: section.description, when: section.when.map(ControlCondition.init), items: fields))]
            }
        }
        (spreadId, page, layout, title, readOnly) = (state.spreadId, state.page, state.layout, state.title, state.readOnly)
        axes = state.familyChoices.map { group in
            .init(label: group.label, tag: group.tag, current: group.current, options: group.options.map { .init(value: $0.value, label: $0.label, layout: $0.definition) })
        }
        sheet = Settings(items: items(state.sections) { $0.scope != "document" }, values: Record(state.values))
        book = Settings(items: items(state.sections) { $0.scope == "document" }, values: Record(state.documentValues ?? state.values))
        (contents, contentsTitle, formats, documentEditors) = (state.contents ?? [], state.contentsTitle, state.formats, state.documentEditors ?? [])
        selectedPhoto = state.selectedPhoto.map { photo in
            let attached = Settings(items: items(photo.attachedSections), values: Record(photo.values))
            return SelectedPhoto(label: photo.label, box: photo.box, photo: photo.photo, caption: photo.caption, own: Settings(items: items(photo.boxSections), values: Record(photo.values)),
                                 attached: attached.items.isEmpty ? [] : [attached])
        }
    }
}

private extension InspectorModel.Field {
    init(_ field: ParameterField, _ target: ParameterAddress) {
        var labels = OrderedMap<String>()
        for option in field.options ?? [] { labels[option.value] = option.label }
        let kind: Parameter.Kind
        switch field.kind {
        case "boolean": kind = .boolean
        case "enum": kind = .options((field.options ?? []).map(\.value))
        case "number": kind = .number(min: field.min, max: field.max, isInteger: false)
        case "string": kind = .string(maxLength: nil, isMarkdown: false)
        case "color": kind = .color
        // Without files to choose from it is only shown.
        default: kind = .file(accepts: [])
        }
        let parameter = Parameter(kind, label: field.label, defaultValue: field.defaultValue?.value ?? .null, isMultiline: field.multiline ?? false, step: field.step, unit: field.unit, optionLabels: labels)
        self.init(target: target, parameter: parameter, label: field.label, description: field.description, value: field.value.value, when: field.when.map(ControlCondition.init))
    }
}
private extension ControlCondition {
    init(_ when: [String: [ParameterValue]]) {
        self.init()
        for (key, values) in when.sorted(by: { $0.key < $1.key }) { self[key] = values.map(\.value) }
    }
}
private extension Record {
    init(_ values: [String: ParameterValue]) {
        self.init()
        for (key, value) in values.sorted(by: { $0.key < $1.key }) { set(ExactString(key), value.value) }
    }
}

// MARK: From the book

extension InspectorForm {
    /// `texts`: those marked on the page, which come before the boxes. `files`: see there.
    init(_ model: InspectorModel, readOnly: Bool, texts: [SpreadContentItem] = [], files: [File]? = []) {
        let place = model.place
        (spreadId, page, layout) = (place.sheet.text, place.page?.rawValue, place.layout?.text)
        (title, contentsTitle, self.readOnly, self.files, listsTexts) = (place.settingsTitle, place.contentsTitle, readOnly, files, true)
        if place.problem == .unknownLayout { notice = "This \(place.isCover ? "cover" : place.page == nil ? "spread" : "page") uses a layout the template no longer has: \(place.layout?.text ?? "")." }
        axes = model.family?.axes ?? []
        if let own = model.section("layout") { sheet = Settings(own) }
        if let own = model.section("document") { book = Settings(own) }
        contents = texts + model.contents.map { SpreadContentItem($0, page: place.page?.rawValue) }
        formats = model.formats.map { formats in
            FormatChoices(current: formats.current, missing: formats.isMissing ? formats.current : nil, options: formats.options.entries.map { .init(id: $0.key, label: $0.value) })
        }
        documentEditors = model.documentEditors.map { DocumentEditorEntry(id: $0.id, label: $0.label) }
        selectedPhoto = model.selectedPhoto.map { photo in
            let own = "box:" + photo.box.text
            let others = model.sections.filter { [.box, .element, .marked].contains($0.kind) && $0.id != own }
            return SelectedPhoto(label: photo.label, box: photo.box.text, photo: photo.photo.map { .init(id: $0.id.text, name: $0.title) },
                                 caption: photo.photo?.caption.map { .init(text: $0, printed: photo.printsCaption) },
                                 own: model.section(own).map(Settings.init) ?? Settings(), attached: others.map(Settings.init))
        }
    }
}
private extension InspectorForm.Settings { init(_ section: InspectorModel.Section) { self.init(items: section.items, values: section.values) } }
private extension SpreadContentItem {
    init(_ content: InspectorModel.Content, page: String?) {
        self.init(id: content.id, kind: content.kind.rawValue, label: content.label, value: content.value, page: page, source: content.source?.text,
                  items: content.kind == .photoSet ? content.items.map { SpreadContentItem($0, page: page) } : nil, overLimit: content.isOverLimit ? true : nil)
    }
}

// MARK: Values

extension ParameterValue {
    var value: Value {
        switch self {
        case .bool(let value): return .bool(value)
        case .number(let value): return .number(value)
        case .string(let value): return .text(ExactString(value))
        case .null: return .null
        }
    }
    /// nil for a list, which the document service takes from no control of this app.
    init?(_ value: Value) {
        switch value {
        case .null: self = .null
        case .bool(let value): self = .bool(value)
        case .number(let value): self = .number(value)
        case .text(let value): self = .string(value.text)
        case .list, .record: return nil
        }
    }
}
extension Value {
    /// A value that names nothing by itself, for a list of what is on the sheet.
    var words: String {
        switch self {
        case .text(let text): return text.text
        case .number(let number): return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
        case .bool(let flag): return flag ? "true" : "false"
        case .list(let items): return items.count == 1 ? "1 item" : "\(items.count) items"
        case .null, .record: return ""
        }
    }
}
