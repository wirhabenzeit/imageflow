import Foundation
import ImageFlowBookCore
import ImageFlowUI

// Bridges between the legacy Node document service protocol (`ServiceProtocol.generated.swift`) and
// the platform-independent `ImageFlowUI` models.

extension InspectorContentItem {
    init(_ item: SpreadContentItem) {
        self.init(id: item.id, kind: item.kind, label: item.label, value: item.value, page: item.page, source: item.source,
                  items: item.items?.map(InspectorContentItem.init), overLimit: item.overLimit, edits: item.edits, occurrence: item.occurrence)
    }
}

extension InspectorForm {
    init(_ state: InspectorState) {
        self.init()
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
        contents = (state.contents ?? []).map(InspectorContentItem.init)
        contentsTitle = state.contentsTitle
        formats = state.formats.map { formats in
            FormatOptionList(current: formats.current, missing: formats.missing, options: formats.options.map { .init(id: $0.id, label: $0.label) })
        }
        documentEditors = (state.documentEditors ?? []).map { DocumentEditorChoice(id: $0.id, label: $0.label) }
        selectedPhoto = state.selectedPhoto.map { photo in
            let attached = Settings(items: items(photo.attachedSections), values: Record(photo.values))
            return SelectedPhoto(label: photo.label, box: photo.box,
                                 photo: photo.photo.map { .init(id: $0.id, name: $0.name) },
                                 caption: photo.caption.map { .init(text: $0.text, printed: $0.printed) },
                                 own: Settings(items: items(photo.boxSections), values: Record(photo.values)),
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
