import ImageFlowBookCore
import Observation
import SwiftUI

/// The settings of the whole book, in the sidebar: the format when the template offers several, then the book's parameters, and a button for each editor of
/// the template that is for the whole book. They are read from the book by themselves (`LiveBook.bookSettings`), whatever sheet is selected, and in a book without sheets.
@MainActor @Observable
public final class BookSettings {
    /// Called with (parameter, value, what the control showed) when the user commits one book setting.
    @ObservationIgnored public var onChangeParameter: ((ParameterAddress, Value, ControlBasis?) -> Void)?
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    /// Called with the format's ID when the user chooses another print format.
    @ObservationIgnored public var onChangeFormat: ((String) -> Void)?
    @ObservationIgnored public var onOpenEditor: ((DocumentEditorChoice) -> Void)?

    public private(set) var state: InspectorForm?
    @ObservationIgnored public private(set) var basis: ControlBasis?
    @ObservationIgnored private var plan: [SettingsModel.Plan]?
    public private(set) var settings: SettingsModel?

    /// Which book it is: whether its settings are open is remembered for each.
    @ObservationIgnored public var book = "" { didSet { if book != oldValue { isOpen = preferences.flag(preference) } } }
    private var preference: String { "sidebar.bookSettingsOpen." + book }
    public var isOpen = false { didSet { if isOpen != oldValue { preferences.setFlag(preference, isOpen) } } }

    @ObservationIgnored private let preferences: PanelPreferences

    public init(_ preferences: PanelPreferences = PanelPreferences()) { self.preferences = preferences }

    /// Whether the controls stay when this is shown, and what is being entered in them.
    public func keepsControls(for next: InspectorForm) -> Bool { next.book.items.map(SettingsModel.Plan.init) == plan }

    /// Values and visibility change in place, so text being typed stays; the controls are made anew when others are to show.
    public func apply(_ next: InspectorForm, revision: String? = nil) {
        let nextPlan = next.book.items.map(SettingsModel.Plan.init)
        if state != next { state = next }
        basis = next.basis(revision)
        if nextPlan != plan {
            let model = SettingsModel(next.book.items, showsFilesOnly: next.files == nil)
            model.onCommit = { [weak self] state, value in self?.onChangeParameter?(state.field.target, value, state.basis) }
            model.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
            (settings, plan) = (model, nextPlan)
        }
        settings?.show(next.book, files: next.files, enabled: !next.readOnly, basis: basis)
    }

    /// Shows the values the book still has: a commit that was refused must not keep showing the value nothing took.
    public func revert() { if let state { apply(state, revision: basis?.revision) } }
    /// As `revert`, also where something else is being entered.
    public func revert(_ path: String) {
        settings?.discard(path)
        revert()
    }

    public var uncommittedEdit: (field: InspectorModel.Field, value: Value)? { settings?.uncommitted }
    public func commitPending() { settings?.commitPending() }
    /// Types into the setting with that key without committing it (for UI checks).
    public func beginTyping(key: String, text: String) -> Bool { settings?.state(forKey: key)?.beginTyping(text) ?? false }
    /// The fields currently shown, in order.
    public var visibleFields: [InspectorModel.Field] { settings?.visibleFields ?? [] }

    /// The formats to choose from. A saved one that the template no longer declares is there with a note, and cannot be chosen.
    public var formatChoices: [(id: String, label: String, isMissing: Bool)] {
        guard let formats = state?.formats else { return [] }
        return (formats.missing.map { [($0, $0 + " (not in the template)", true)] } ?? []) + formats.options.map { ($0.id, $0.label, false) }
    }
    public var format: String? { state?.formats?.current }
    public func choose(format id: String) { if id != format { onChangeFormat?(id) } }
}

public struct BookSettingsView: View {
    @Bindable public var model: BookSettings
    public init(model: BookSettings) { self.model = model }

    public var body: some View {
        PanelSection(title: "Book settings", isOpen: $model.isOpen) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if !model.formatChoices.isEmpty {
                        LabeledRow(label: "Format") {
                            Picker("Format", selection: Binding { model.format } set: { if let id = $0 { model.choose(format: id) } }) {
                                ForEach(model.formatChoices, id: \.id) { Text($0.label).tag(Optional($0.id)).selectionDisabled($0.isMissing) }
                            }
                            .labelsHidden()
                            .fillsRow()
                        }
                        .disabled(isLocked)
                    }
                    if !model.visibleFields.isEmpty, let settings = model.settings { SettingsView(settings: settings) }
                    if let editors = model.state?.documentEditors, !editors.isEmpty {
                        ForEach(editors) { editor in
                            Button { model.onOpenEditor?(editor) } label: { Label(editor.label, systemImage: "pencil").lineLimit(1).frame(maxWidth: .infinity) }
                                .accessibilityLabel("Edit " + editor.label)
                        }
                        .disabled(isLocked)
                    }
                    if model.formatChoices.isEmpty, model.visibleFields.isEmpty, model.state?.documentEditors.isEmpty != false {
                        Text("The template has none").foregroundStyle(.secondary)
                    }
                }
                .controlSize(.small)
                .font(.subheadline)
                .padding(.horizontal, PanelMetrics.inset)
                .padding(.bottom, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            // As tall as what is in it, up to where it scrolls: the sheets keep the most of the sidebar.
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, -PanelMetrics.inset)
        }
        .padding(.horizontal, PanelMetrics.inset)
    }
    private var isLocked: Bool { model.state?.readOnly == true }
}
