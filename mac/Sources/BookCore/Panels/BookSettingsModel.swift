// The settings of the whole book: what the sidebar shows of them, and the last sections of every Inspector.

/// What is set for the whole book. It is about no sheet, so a book without any has it too.
public struct BookSettingsModel: Equatable, Sendable {
    /// The section `document`, then one for each of the template's editors (`InspectorModel.Section`).
    public let sections: [InspectorModel.Section]
    /// nil if there is nothing to choose.
    public let formats: InspectorModel.Formats?

    public var settings: InspectorModel.Section? { sections.first { $0.kind == .document } }
    /// The template's editors of document parameters, by what they are called.
    public var documentEditors: [(id: String, label: String)] { sections.documentEditors }
}

extension Array where Element == InspectorModel.Section {
    var documentEditors: [(id: String, label: String)] { compactMap { section in section.editor.flatMap { $0.kind == .document ? ($0.id, section.title) : nil } } }
}

extension LiveBook {
    public func bookSettings() -> BookSettingsModel {
        let template = context.template, values = template.parameters.resolved(parameters)
        // Settings that an editor of the template owns are edited there.
        let owned = Set(template.editorOwnedParameters.map(ExactString.init))
        let own = InspectorModel.Section(id: "document", kind: .document, title: "Book settings", items: template.controls.items(for: template.parameters, values) { key in
            owned.contains(ExactString(key)) ? nil : ParameterAddress(sheet: nil, key: ExactString(key))
        }, values: values, editor: nil)
        let editors = template.editors.entries.map { id, editor in
            InspectorModel.Section(id: "document-editor:" + id, kind: .editorFallback, title: editor.label ?? id,
                                   items: template.parameters.plainItems(editor.parameters, values) { ParameterAddress(sheet: nil, key: $0) }, values: values, editor: .init(kind: .document, id: id))
        }
        return BookSettingsModel(sections: ([own] + editors).filter { !$0.items.isEmpty }, formats: InspectorModel.Formats(template, chosen: chosenFormat))
    }
}
