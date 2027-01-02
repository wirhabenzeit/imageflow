import CoreGraphics
import ImageFlowBookCore
import Observation
import SwiftUI

/// The photo whose crop editor is open on the canvas, in place of the sections of its sheet: the photo and its replacement, its caption, which the page's own
/// editor edits, the settings of its box, and those that the template marked there.
@MainActor @Observable
public final class SelectedPhoto {
    /// Called with (parameter, value, what the control showed) when a box or attached field commits.
    @ObservationIgnored public var onChangeParameter: ((ParameterAddress, Value, ControlBasis?) -> Void)?
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    @ObservationIgnored public var onReplacePhoto: ((String) -> Void)?
    @ObservationIgnored public var onOpenCaption: (() -> Void)?
    /// The photos of the book, in the order of the asset panel.
    @ObservationIgnored public var photoChoices: (() -> [PhotoChoice])?
    @ObservationIgnored public var thumbnailPath: ((String) -> String?)?

    /// Nil while nothing is known of the box yet.
    public private(set) var state: InspectorForm?
    @ObservationIgnored public private(set) var basis: ControlBasis?
    public private(set) var canReplace = false
    /// The photos to replace it by are on show in the Inspector.
    public var showsChoices = false
    /// Counts the changes of the book's photos, for the thumbnail and a menu that is on show.
    public private(set) var photosTurn = 0
    /// The settings of the box, then those of what is marked on it besides.
    public private(set) var settings: [SettingsModel] = []
    @ObservationIgnored private var plan: Plan?
    /// How tall the section is, for the checks.
    @ObservationIgnored public var height: CGFloat = 0

    public init() {}

    private struct Plan: Equatable {
        let place: [String?], settings: [[SettingsModel.Plan]]
        init(_ form: InspectorForm, _ photo: InspectorForm.SelectedPhoto) {
            place = [form.spreadId, form.page?.rawValue, photo.box]
            settings = ([photo.own] + photo.attached).map { $0.items.map(SettingsModel.Plan.init) }
        }
    }

    /// The controls are made anew when others are to show; what the user is entering then goes with them, so whoever
    /// wants it calls `commitPending` before (`keepsControls`).
    public func apply(_ next: InspectorForm?, revision: String? = nil) {
        let next = next?.selectedPhoto == nil ? nil : next
        if next?.selectedPhoto?.photo?.id != state?.selectedPhoto?.photo?.id { showsChoices = false }
        if state != next { state = next }
        basis = next?.photoBasis(revision)
        if let next, let photo = next.selectedPhoto {
            let nextPlan = Plan(next, photo), shown = [photo.own] + photo.attached
            if nextPlan != plan {
                settings = shown.map { settings in
                    let model = SettingsModel(settings.items, showsFilesOnly: next.files == nil)
                    model.onCommit = { [weak self] state, value in self?.onChangeParameter?(state.field.target, value, state.basis) }
                    model.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
                    return model
                }
                plan = nextPlan
            }
            for (model, settings) in zip(settings, shown) { model.show(settings, files: next.files, enabled: isEnabled, basis: basis) }
        } else { (settings, plan) = ([], nil) }
        reloadPhotoChoices()
    }
    public var isEnabled: Bool { state.map { !$0.readOnly && !$0.isHeld } ?? false }

    /// The photos it can be replaced by.
    public var choices: [PhotoChoice] {
        let current = state?.selectedPhoto?.photo?.id
        return (photoChoices?() ?? []).filter { $0.id != current }
    }
    /// The book's photos changed, or the selected one did.
    public func reloadPhotoChoices() {
        photosTurn += 1
        let can = state != nil && choices.contains(where: \.isEnabled)
        if canReplace != can { canReplace = can }
    }

    public var replaceTitle: String { state?.selectedPhoto?.photo == nil ? "Choose Photo…" : "Replace Photo…" }
    public var captionTitle: String? { (state?.selectedPhoto?.caption).map { $0.text.isEmpty ? "Add caption…" : $0.text } }

    /// The fields that show, in order.
    public var visibleFields: [InspectorModel.Field] { settings.flatMap(\.visibleFields) }
    /// What was entered and is not committed yet, with its field.
    public var uncommittedEdit: (field: InspectorModel.Field, value: Value)? { settings.lazy.compactMap(\.uncommitted).first }
    public func commitPending() { for model in settings { model.commitPending() } }
    /// Shows what the book has in the field with this edit path, whatever was entered there.
    public func revert(_ path: String) {
        for model in settings { model.discard(path) }
        apply(state, revision: basis?.revision)
    }
    public func keepsControls(for next: InspectorForm) -> Bool { next.selectedPhoto.map { Plan(next, $0) } == plan }
}

public struct SelectedPhotoView: View {
    @Bindable public var model: SelectedPhoto
    public init(model: SelectedPhoto) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                PanelHeading("Selected photo").layoutPriority(1)
                if let label = model.state?.selectedPhoto?.label, !label.isEmpty { PanelLabel(label).foregroundStyle(.secondary) }
            }
            .frame(minHeight: 26)
            .padding(.bottom, -12)
            if let photo = model.state?.selectedPhoto {
                HStack(spacing: 10) {
                    SelectedThumbnail(model: model, photo: photo.photo?.id)
                    VStack(alignment: .leading, spacing: 6) {
                        PanelLabel(photo.photo?.name ?? "No photo").fontWeight(.medium).help(photo.photo?.name ?? "")
                        Button(model.replaceTitle) { model.showsChoices = true }
                            .popover(isPresented: $model.showsChoices, arrowEdge: .leading) { PhotoChoices(model: model) { model.showsChoices = false } }
                            .fixedSize()
                            .disabled(!model.canReplace)
                            .help(photo.photo == nil ? "Choose a photo for this box" : "Replace the photo in this box")
                    }
                }
                if let caption = photo.caption, let title = model.captionTitle {
                    group("Caption") {
                        Button { model.onOpenCaption?() } label: { Text(title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading) }
                            .help(caption.printed ? "Edit caption" : "Edit caption (this layout doesn’t print captions)")
                            .accessibilityLabel("Edit caption")
                            .accessibilityValue(title)
                    }
                }
                if let own = model.settings.first, !own.visibleFields.isEmpty { group("Box settings") { SettingsView(settings: own) } }
                let attached = model.settings.dropFirst().filter { !$0.visibleFields.isEmpty }
                if !attached.isEmpty { group("Attached fields") { ForEach(attached) { SettingsView(settings: $0) } } }
            } else {
                Text("Loading…").foregroundStyle(.secondary)
            }
        }
        .panelControls()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected photo")
    }
    private func group(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelLabel(title).fontWeight(.semibold).foregroundStyle(.secondary)
            content()
        }
    }
}

/// Apart from the section, which need not be drawn anew with every change of the book's photos.
private struct SelectedThumbnail: View {
    let model: SelectedPhoto, photo: String?
    var body: some View {
        let turn = model.photosTurn
        FileThumbnail(path: photo.flatMap { model.thumbnailPath?($0) }, symbol: "photo", size: CGSize(width: 72, height: 54), version: turn)
    }
}

/// Every other photo of the book, for the box of the selected one.
struct PhotoChoices: View {
    let model: SelectedPhoto, done: () -> Void
    var body: some View {
        let _ = model.photosTurn
        PhotoPicker(title: model.replaceTitle.replacingOccurrences(of: "…", with: ""), choices: model.choices, thumbnailPath: { model.thumbnailPath?($0) }) {
            done()
            model.onReplacePhoto?($0)
        }
    }
}
