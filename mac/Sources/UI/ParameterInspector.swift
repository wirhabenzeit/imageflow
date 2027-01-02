import ImageFlowBookCore
import Observation
import SwiftUI

/// The settings of the selected sheet in the Inspector: a choice for each axis of its layout's family, then the parameters of the layout.
/// `apply(_:)` changes values and visibility in place, so text being typed stays; the controls are made anew when others are to show.
@MainActor @Observable
public final class ParameterInspector {
    /// Called with the layout that the chosen option of a family axis leads to.
    @ObservationIgnored public var onChooseLayout: ((String) -> Void)?
    /// Called with (parameter, value, what the control showed) when the user commits a change.
    @ObservationIgnored public var onChangeParameter: ((ParameterAddress, Value, ControlBasis?) -> Void)?
    /// Asks the user for a file of one of these types and puts it into the book; gives its ID.
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    /// Has the template's defaults count again for these settings.
    @ObservationIgnored public var onReset: (([InspectorModel.Field]) -> Void)?
    /// Gives both pages of the sheet the value that one of them shows: `isEntered` if that is not in the book yet.
    @ObservationIgnored public var onApplyToBothPages: ((_ field: InspectorModel.Field, _ facing: ParameterAddress, _ value: Value, _ isEntered: Bool) -> Void)?
    public let fold: PanelFold

    public private(set) var state = InspectorForm.empty
    /// What the form shows now. A control the user is changing keeps the one it had (`SettingState.basis`).
    @ObservationIgnored public private(set) var basis: ControlBasis?
    public private(set) var settings = SettingsModel([])
    @ObservationIgnored private var schema: Schema?

    public init(_ preferences: PanelPreferences = PanelPreferences()) { fold = PanelFold("inspector.parametersCollapsed", in: preferences) }

    /// Everything about a form that decides which controls there are.
    private struct Schema: Equatable {
        let place: [String?], axes: [[String]], settings: [SettingsModel.Plan]
        init(_ form: InspectorForm) {
            place = [form.spreadId, form.page?.rawValue]
            axes = form.axes.map { [$0.tag, $0.label] + $0.options.flatMap { [$0.value, $0.label, $0.layout] } }
            settings = form.sheet.items.map(SettingsModel.Plan.init)
        }
    }

    /// Whether the controls stay when this state is shown, and what is being entered in them.
    public func keepsControls(for next: InspectorForm) -> Bool { Schema(next) == schema }

    /// `revision`: the book `next` is of, where the app edits it.
    public func apply(_ next: InspectorForm, revision: String? = nil) {
        let nextSchema = Schema(next)
        if state != next { state = next }
        basis = next.basis(revision)
        if nextSchema != schema {
            schema = nextSchema
            settings = SettingsModel(next.sheet.items, showsFilesOnly: next.files == nil)
            settings.onCommit = { [weak self] state, value in self?.onChangeParameter?(state.field.target, value, state.basis) }
            settings.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
        }
        settings.show(next.sheet, files: next.files, enabled: isEnabled, basis: basis)
    }

    public var isEnabled: Bool { !state.readOnly && !state.isHeld }
    /// The settings that show now, in order: only the sheet's, as those of the book are in the sidebar.
    public var visibleFields: [InspectorModel.Field] { settings.visibleFields }
    public var visibleFieldKeys: [String] { visibleFields.map(\.target.key.text) }
    /// Whether there is nothing to set: where the book itself says so, the section is then left out, as the Electron app does.
    public var isEmpty: Bool { !state.spreadId.isEmpty && state.axes.isEmpty && visibleFields.isEmpty && state.notice == nil }

    /// The option of a family axis with this value is chosen.
    public func choose(_ value: String, on axis: InspectorModel.Family.Axis) {
        if value != axis.current, let option = axis.options.first(where: { $0.value == value }) { onChooseLayout?(option.layout) }
    }

    /// The settings of this section, those too that a condition hides, if one of them is not as the template has it.
    public var resettable: [InspectorModel.Field] {
        let fields = settings.states.map(\.field)
        return isEnabled && fields.contains { $0.value != $0.parameter.defaultValue } ? fields : []
    }

    /// The other page of the sheet gets what this setting shows. An entry that the template does not allow goes to neither page and stays to be corrected.
    public func applyToBothPages(_ setting: SettingState) {
        guard isEnabled, setting.differsFromFacing, let facing = setting.field.facing, !setting.refusesEntry() else { return }
        let entered = setting.uncommitted
        onApplyToBothPages?(setting.field, facing.target, entered ?? setting.current, entered != nil)
    }

    /// What was entered and is not committed yet, with its field.
    public var uncommittedEdit: (field: InspectorModel.Field, value: Value)? { settings.uncommitted }
    /// Types `text` into the field of that key without committing it; false when the form has no such field.
    public func beginTyping(key: String, text: String) -> Bool { settings.state(forKey: key)?.beginTyping(text) ?? false }
    public func commitPending() { settings.commitPending() }
    /// Shows what the book has in the field with this path, whatever was entered there.
    public func revert(_ path: String) {
        settings.discard(path)
        settings.show(state.sheet, files: state.files, enabled: isEnabled, basis: basis)
    }
}

public struct ParameterSectionView: View {
    public let model: ParameterInspector
    public init(model: ParameterInspector) { self.model = model }

    public var body: some View {
        @Bindable var fold = model.fold
        let state = model.state
        PanelSection(title: state.title.isEmpty ? "Parameters" : state.title, isOpen: $fold.isOpen) {
            VStack(alignment: .leading, spacing: 10) {
                if let notice = state.notice { SettingCaption(notice) }
                ForEach(state.axes, id: \.tag) { axis in
                    ChoiceControl(label: axis.label, options: axis.options.map { ($0.value, $0.label) }, current: axis.current) { model.choose($0, on: axis) }
                }
                .disabled(!model.isEnabled)
                if !model.visibleFields.isEmpty { SettingsView(settings: model.settings).id(ObjectIdentifier(model.settings)).environment(model) }
                else if state.axes.isEmpty, state.notice == nil { Text("No adjustable parameters").foregroundStyle(.secondary) }
            }
            .panelControls()
        }
        .contextMenu { ResetSettingsButton(model: model) }
    }
}
struct ResetSettingsButton: View {
    let model: ParameterInspector
    var body: some View {
        if let reset = model.onReset, !model.state.sheet.items.isEmpty {
            Button("Reset to Template Defaults") { reset(model.resettable) }.disabled(model.resettable.isEmpty)
        }
    }
}
