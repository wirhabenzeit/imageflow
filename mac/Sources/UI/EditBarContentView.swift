import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - What the bar asks for

public enum EditBarTurn: String, Sendable { case left, right, flipHorizontal = "flip-horizontal", flipVertical = "flip-vertical" }

/// One of the numbers that say which part of a photo shows, as the page calls it.
public enum CropValue: String, Sendable { case centerX, centerY, zoom }

/// What the open editor is asked to do. It stays this until it goes to the page (`EditBarActions`).
public enum EditBarCommand: Equatable, Sendable {
    /// To a zoom, about the middle of the frame: the slider. `final` when it was let go.
    case zoom(value: Double, final: Bool)
    /// By a factor, about a point of the page: a pinch.
    case zoomStep(factor: Double, x: Double, y: Double)
    case reset
    case turn(EditBarTurn)
    case place(CropValue, Double)
    case remove
    case format(id: String)
    case item(id: String, revision: Int, value: Value?)
    /// Puts this text in place of the one that is typed.
    case replace(text: String)
    /// Goes on with the text, after the question whether to discard it.
    case keep
    case done
    case cancel
    /// Closes the editor without what it has not saved.
    case discard
}

// MARK: - Observable controller

/// Cross-platform observable state for the floating canvas edit bar: photo crop controls, text formatting,
/// and schema-driven element/popover settings with automatic overflow into a `More` / `Settings` popover.
@MainActor @Observable
public final class EditBarController {
    /// A setting that stands in the row while there is room for it, and behind `More` otherwise. It is the same one at both places, so what is being entered outlasts a change of width.
    public struct InlineField: Identifiable {
        public let id: String
        public let state: SettingState
        public let settings: SettingsModel
    }

    private struct SettingsPlan: Equatable {
        let owner: String
        let kinds: [String]
        let row: [SettingsModel.Plan]
        let rest: [SettingsModel.Plan]
    }

    public private(set) var snapshot: EditBarState = .none
    public private(set) var labels: [EditBarDescription.Label] = []
    public private(set) var menus: [EditBarDescription.Menu] = []
    /// The settings that may stand in the row, the last of which are the first to go behind `More` (`EditBarContentView.settingsControls`).
    public private(set) var rowFields: [InlineField] = []
    /// The settings that are always behind `More`.
    public private(set) var moreSettings: SettingsModel?
    public private(set) var actionButtons: [EditBarDescription.Button] = []

    /// Current log(zoom) tracked by the slider; incoming echoes are ignored while dragging.
    public var sliderLogZoom: Double = 0
    public var isTrackingZoom = false

    /// Controls presentation of the `More` / `Settings` popover.
    public var isMorePresented = false {
        didSet {
            if oldValue && !isMorePresented { commitPending() }
        }
    }

    /// The photo whose crop editor is open, as the Inspector shows it.
    @ObservationIgnored public var photo: SelectedPhoto?
    /// The Inspector is closed, and so the bar has the settings and the caption of the photo.
    public var showsPhotoSettings: Bool { workspace.map { $0.inspectorMode != .expanded } ?? false }
    /// Of the window that the bar is in.
    @ObservationIgnored public weak var workspace: BookWorkspace?
    /// What the crop bar shows besides, one at a time.
    public enum CropPanel: String, Sendable { case photos, values, settings }
    public var cropPanel: CropPanel? {
        didSet {
            guard oldValue != cropPanel else { return }
            if oldValue == .values { cropValues.commitPending() }
            if oldValue == .settings { photo?.commitPending() }
        }
    }
    /// The crop as numbers.
    @ObservationIgnored public private(set) lazy var cropValues: SettingsModel = {
        let model = SettingsModel(Self.cropFields(.none))
        model.onCommit = { [weak self] state, value in if let number = value.number, let place = CropValue(rawValue: state.field.target.key.text) { self?.onCommand?(.place(place, number)) } }
        return model
    }()
    static func cropFields(_ snapshot: EditBarState) -> [InspectorModel.Item] {
        let numbers: [(key: CropValue, label: String, standard: Double, least: Double, most: Double, value: Double?)] = [
            (.centerX, "Horizontal", 0.5, 0, 1, snapshot.center.map { Double($0.x) }), (.centerY, "Vertical", 0.5, 0, 1, snapshot.center.map { Double($0.y) }), (.zoom, "Zoom", 1, 1, 20, snapshot.zoom)]
        return numbers.compactMap { key, label, standard, least, most, value in
            let declared: [(String, Value)] = [("type", .string("number")), ("label", .string(label)), ("default", .number(standard)), ("min", .number(least)), ("max", .number(most)), ("step", .number(0.01))]
            guard let parameter = try? Parameter(.record(declared)) else { return nil }
            return .field(.init(target: ParameterAddress(sheet: nil, key: ExactString(key.rawValue)), parameter: parameter, label: label, description: nil, value: .number(value ?? standard)))
        }
    }

    /// Maximum bar width supplied by the host (typically canvas width minus horizontal margin).
    /// 0: as wide as it likes.
    public var availableWidth: CGFloat = 0

    @ObservationIgnored public var onCommand: ((EditBarCommand) -> Void)?
    /// Edit Caption… for the photo of the crop editor.
    @ObservationIgnored public var onCaption: (() -> Void)?
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    @ObservationIgnored public var files: () -> [InspectorForm.File] = { [] }

    @ObservationIgnored private var activeBar: EditBarDescription?
    @ObservationIgnored private var currentPlan: SettingsPlan?

    public init() {}

    public var isVisible: Bool { snapshot.kind != .none }

    /// The text of an earlier time that the open field is offered; nil for none.
    public var recovered: RecoveredText?
    /// What the user did with it: true to put it into the field.
    @ObservationIgnored public var onRecovered: ((RecoveredText, _ isTaken: Bool) -> Void)?
    /// What is said or asked above the bar.
    public var note: EditBarNote? { EditBarNote(snapshot, recovered) }

    public var minLogZoom: Double { log(max(snapshot.minZoom, 0.01)) }
    public var maxLogZoom: Double { max(log(max(snapshot.maxZoom, 0.01)), minLogZoom + 0.001) }

    public func apply(_ next: EditBarState) {
        let previous = snapshot
        snapshot = next
        if next.kind != .crop || previous.kind != .crop || previous.label != next.label {
            isTrackingZoom = false
            cropPanel = nil
        }
        switch next.kind {
        case .none:
            applySettings(nil)
            return
        case .crop:
            applySettings(nil)
            cropValues.show(.init(items: Self.cropFields(next)), files: nil, enabled: true, basis: nil)
            if !isTrackingZoom {
                let target = log(max(next.zoom, 0.01))
                if abs(sliderLogZoom - target) > 0.0001 { sliderLogZoom = target }
            }
        case .text:
            applySettings(nil)
        case .element, .popover:
            applySettings(next.bar)
        }
    }

    // MARK: - Actions

    public func zoomChanged(_ logValue: Double) {
        sliderLogZoom = logValue
        onCommand?(.zoom(value: exp(logValue), final: false))
    }

    public func zoomEditingChanged(_ editing: Bool) {
        isTrackingZoom = editing
        if !editing {
            onCommand?(.zoom(value: exp(sliderLogZoom), final: true))
        }
    }

    public func turn(_ turn: EditBarTurn) {
        onCommand?(.turn(turn))
    }

    public func resetCrop() {
        onCommand?(.reset)
    }

    public func removePhoto() {
        onCommand?(.remove)
    }

    public func toggleFormat(_ id: String) {
        onCommand?(.format(id: id))
    }

    public func pressItemButton(_ id: String) {
        commitPending()
        guard let bar = activeBar else { return }
        onCommand?(.item(id: id, revision: bar.revision, value: nil))
    }

    public func chooseMenuOption(menuID: String, optionID: String) {
        commitPending()
        guard let bar = activeBar else { return }
        onCommand?(.item(id: menuID, revision: bar.revision, value: .string(optionID)))
    }

    public func pressDone() {
        commitPending()
        onCommand?(.done)
    }

    public func cancelEditing() {
        guard snapshot.bar != nil else { return }
        for state in states { state.discard() }
        onCommand?(.cancel)
    }

    public func commitPending() {
        for one in rowFields { one.settings.commitPending() }
        moreSettings?.commitPending()
    }

    /// All settings of the bar, in the row or behind `More`.
    public var states: [SettingState] {
        rowFields.map(\.state) + (moreSettings?.states ?? [])
    }

    // MARK: - Schema-driven settings

    private func applySettings(_ next: EditBarDescription?) {
        guard let next else {
            isMorePresented = false
            activeBar = nil
            currentPlan = nil
            clearSettings()
            return
        }
        if next.owner != activeBar?.owner { isMorePresented = false }

        let row = next.items.compactMap(\.row), rest = next.items.filter { $0.row == nil }.flatMap(\.settings)
        let wanted = SettingsPlan(owner: next.owner, kinds: next.items.compactMap(Self.kindKey),
                                  row: row.map { SettingsModel.Plan(.field($0.field)) }, rest: rest.map(SettingsModel.Plan.init))
        // What is not committed goes to the bar that it was entered in.
        if wanted != currentPlan { commitPending() }
        activeBar = next
        if wanted != currentPlan { rebuildSettings(row: row, rest: rest, plan: wanted) }
        updateSettings(next, rest: rest)
    }

    private static func kindKey(_ item: EditBarDescription.Item) -> String? {
        switch item {
        case .label(let label): "label " + label.id
        case .button(let button): "button " + button.id + button.label
        case .menu(let menu): "menu " + menu.id
        default: nil
        }
    }

    private func clearSettings() {
        labels = []
        menus = []
        rowFields = []
        moreSettings = nil
        actionButtons = []
    }

    private func rebuildSettings(row: [EditBarDescription.Field], rest: [InspectorModel.Item], plan: SettingsPlan) {
        clearSettings()
        currentPlan = plan
        rowFields = row.compactMap { field in
            let model = SettingsModel([.field(field.field)])
            guard let state = model.states.first else { return nil }
            wire(model)
            return InlineField(id: field.id, state: state, settings: model)
        }
        if !rest.isEmpty {
            let model = SettingsModel(rest)
            wire(model)
            moreSettings = model
        }
        if states.isEmpty { isMorePresented = false }
    }

    private func wire(_ model: SettingsModel) {
        model.onCommit = { [weak self] state, value in
            self?.commitSetting(state.field.target, value)
        }
        model.onChooseFile = { [weak self] types in
            await self?.onChooseFile?(types)
        }
    }

    private func commitSetting(_ target: ParameterAddress, _ value: Value) {
        guard let bar = activeBar,
              let field = bar.items.flatMap(\.fields).first(where: { $0.field.target == target }) else { return }
        onCommand?(.item(id: field.id, revision: bar.revision, value: value))
    }

    private func updateSettings(_ next: EditBarDescription, rest: [InspectorModel.Item]) {
        var nextLabels: [EditBarDescription.Label] = []
        var nextMenus: [EditBarDescription.Menu] = []
        var nextButtons: [EditBarDescription.Button] = []
        for (index, item) in next.items.enumerated() {
            switch item {
            case .label(var label):
                if label.id.isEmpty { label.id = "label-\(index)" }
                nextLabels.append(label)
            case .menu(let menu): nextMenus.append(menu)
            case .button(let button) where button.id != "done": nextButtons.append(button)
            default:
                break
            }
        }
        labels = nextLabels
        menus = nextMenus
        actionButtons = nextButtons

        let allFields = next.items.flatMap(\.fields)
        let currentFiles = files()
        for inline in rowFields {
            if let field = allFields.first(where: { $0.id == inline.id }) {
                inline.state.show(field.field, files: currentFiles, enabled: field.isEnabled, basis: nil)
            }
        }
        moreSettings?.show(.init(items: rest), files: currentFiles, enabled: next.items.filter { $0.row == nil }.flatMap(\.fields).contains(where: \.isEnabled), basis: nil)
    }
}

// MARK: - SwiftUI Edit Bar View

/// The floating bottom edit bar over the canvas: photo crop controls, text formatting buttons,
/// or schema-driven element/popover settings, rendered natively in SwiftUI on macOS and iPadOS.
public struct EditBarContentView: View {
    public static let barHeight: CGFloat = 40
    public static let cornerRadius: CGFloat = 12

    @Bindable public var controller: EditBarController
    /// The text size the reader chose. The bar, which has one height, follows it only so far; what opens from it follows it all the way.
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(controller: EditBarController) {
        self.controller = controller
    }

    public var body: some View {
        VStack(spacing: 8) {
            if let note = controller.note { EditBarNoteView(note: note, controller: controller).frame(maxWidth: min(controller.availableWidth > 0 ? controller.availableWidth : .infinity, 420)) }
            WidthLimit(width: controller.availableWidth > 0 ? controller.availableWidth : .infinity) { bar }.fixedSize(horizontal: true, vertical: false)
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            switch controller.snapshot.kind {
            case .none:
                EmptyView()
            case .crop:
                cropControls
            case .text:
                textControls
            case .element, .popover:
                settingsControls
            }

            Divider()
                .frame(height: 18)
                .padding(.horizontal, 4)

            Button("Done") {
                controller.pressDone()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .fontWeight(.semibold)
            .fixedSize()
            .help("Done (↩)")
            .accessibilityLabel("Done")
        }
        .padding(.horizontal, 12)
        .frame(height: Self.barHeight)
        .compactTextSize()
        .modifier(EditBarGround())
        .help(controller.snapshot.bar?.hint ?? "")
    }

    // MARK: - Crop mode

    @ViewBuilder
    private var cropControls: some View {
        let state = controller.snapshot

        WidthLimit(width: 180) { Text(state.label).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail) }
            .padding(.trailing, 4)

        Slider(
            value: Binding(
                get: { controller.sliderLogZoom },
                set: { controller.zoomChanged($0) }
            ),
            in: controller.minLogZoom...controller.maxLogZoom,
            onEditingChanged: { controller.zoomEditingChanged($0) }
        )
        .controlSize(.small)
        .frame(width: 130)
        .accessibilityLabel("Zoom")
        .accessibilityValue(String(format: "%.1f times", state.zoom))

        Text(String(format: "%.1f×", state.zoom))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            .frame(minWidth: 34, alignment: .trailing)

        if let ppi = state.ppi {
            ResolutionBadgeView(ppi: ppi, status: state.resolutionStatus)
        }

        if state.canTurn {
            Button("Rotate Left", systemImage: "rotate.left") { controller.turn(.left) }.modifier(IconInBar(hint: "Rotate Left ([)"))
            Button("Rotate Right", systemImage: "rotate.right") { controller.turn(.right) }.modifier(IconInBar(hint: "Rotate Right (])"))
        }

        Button("Reset Crop") {
            controller.resetCrop()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .disabled(!state.canReset)
        .help("Fit the photo to its frame")

        if controller.showsPhotoSettings, let photo = controller.photo {
            if photo.settings.contains(where: { !$0.visibleFields.isEmpty }) {
                Button { controller.cropPanel = .settings } label: { Label { Text("Settings") } icon: { Self.icon("slider.horizontal.3") } }
                    .modifier(IconInBar(hint: "Settings of the box"))
                    .popover(isPresented: shows(.settings), arrowEdge: .top) { BoxSettings(photo: photo).dynamicTypeSize(typeSize) }
            }
            if photo.state?.selectedPhoto?.caption?.printed == true {
                Button("Caption…") { controller.onCaption?() }.buttonStyle(.bordered).controlSize(.small).fixedSize().help("Edit the caption of the photo")
            }
        }

        Menu {
            if controller.photo != nil { Button("Replace Photo…") { controller.cropPanel = .photos }.disabled(controller.photo?.canReplace != true) }
            if state.center != nil { Button("Crop Values…") { controller.cropPanel = .values } }
            if state.canTurn {
                Divider()
                Button("Flip Horizontally") { controller.turn(.flipHorizontal) }
                Button("Flip Vertically") { controller.turn(.flipVertical) }
            }
            if state.canRemove {
                Divider()
                Button("Remove Photo", role: .destructive) { controller.removePhoto() }
            }
        } label: { Label { Text("More photo actions") } icon: { Self.icon("ellipsis") } }
            .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.bordered).menuIndicator(.hidden).controlSize(.small).fixedSize()
            .help("More photo actions")
            .popover(isPresented: shows(.photos), arrowEdge: .top) { if let photo = controller.photo { PhotoChoices(model: photo) { controller.cropPanel = nil }.dynamicTypeSize(typeSize) } }
            .background { Color.clear.popover(isPresented: shows(.values), arrowEdge: .top) { CropValues(settings: controller.cropValues).dynamicTypeSize(typeSize) } }
            .padding(.trailing, 4)
    }

    /// As high as the pictures of the buttons beside it, which these are not by themselves.
    private static func icon(_ name: String) -> some View { Image(systemName: name).frame(width: 14, height: 14) }

    private func shows(_ panel: EditBarController.CropPanel) -> Binding<Bool> {
        Binding { controller.cropPanel == panel } set: { if $0 { controller.cropPanel = panel } else if controller.cropPanel == panel { controller.cropPanel = nil } }
    }

    // MARK: - Text mode

    @ViewBuilder
    private var textControls: some View {
        let state = controller.snapshot

        WidthLimit(width: 180) { Text(state.label).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.tail) }
            .padding(.trailing, 4)

        ForEach(state.buttons) { button in
            FormatToggleButton(button: button) {
                controller.toggleFormat(button.id)
            }
        }

        if let elsewhere = state.elsewhere {
            WidthLimit(width: 240) { Text(elsewhere).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail) }.help(elsewhere)
        }
    }

    // MARK: - Element / Popover settings mode

    /// The row with as many of its settings as there is room for, and the others behind `More`.
    private var settingsControls: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...controller.rowFields.count).reversed(), id: \.self) { settingsRow(inRow: $0) }
        }
        .overControlPlaces { count, places in
            if let place = places["More"] {
                PopoverPlace().popover(isPresented: $controller.isMorePresented, arrowEdge: .bottom) { moreSettings(behind: count) }.placed(at: place)
            }
        }
        .padding(.trailing, 4)
    }

    private func settingsRow(inRow count: Int) -> some View {
        HStack(spacing: 12) {
            ForEach(controller.labels) { item in
                WidthLimit(width: 220) {
                    Text(item.text)
                        .font(.callout.weight(item.tone == .title ? .semibold : .regular))
                        .foregroundStyle(labelColor(for: item.tone))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                    .help(item.hint ?? "")
            }

            ForEach(controller.menus) { menu in
                Menu {
                    EditBarOptionList(options: menu.options) { optionID in
                        controller.chooseMenuOption(menuID: menu.id, optionID: optionID)
                    }
                } label: {
                    Label(menu.label, systemImage: "doc.text")
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 220, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(!menu.isEnabled)
                .help(menu.hint ?? "")
                .accessibilityLabel(menu.label)
            }

            ForEach(controller.rowFields.prefix(count)) { inline in
                SettingControl(state: inline.state, isInRow: true)
                    .controlSize(.small)
                    .font(.callout)
                    .fixedSize()
                    .disabled(!inline.state.isEnabled)
            }

            if count < controller.rowFields.count || controller.moreSettings != nil { moreButton(inRow: count) }

            ForEach(controller.actionButtons) { button in
                Button(button.label) {
                    controller.pressItemButton(button.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .disabled(!button.isEnabled)
                .help(button.hint ?? "")
            }
        }
    }

    private func moreButton(inRow count: Int) -> some View {
        let isAlone = count == 0
        return Button {
            controller.isMorePresented.toggle()
        } label: {
            Label(isAlone ? "Settings" : "More", systemImage: "slider.horizontal.3")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help(isAlone ? "" : "More settings")
        .controlPlace("More", row: count)
    }

    private func moreSettings(behind count: Int) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(controller.rowFields.dropFirst(count)) { SettingsView(settings: $0.settings) }
                if let more = controller.moreSettings { SettingsView(settings: more) }
            }
            .padding(16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 440)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 280)
        .dynamicTypeSize(typeSize)
    }

    private func labelColor(for tone: EditBarDescription.Label.Tone?) -> Color {
        switch tone {
        case .error: .red
        case .title: .primary
        case .warning, nil: .secondary
        }
    }
}

/// What is in it at its own width, and no wider than this: then it is offered this width, and shows what fits. A frame with a `maxWidth` would take all the room there is.
private struct WidthLimit: SwiftUI.Layout {
    let width: CGFloat

    private func offer(_ proposal: ProposedViewSize, to view: LayoutSubview) -> ProposedViewSize {
        let limit = min(proposal.width ?? .infinity, width), own = ProposedViewSize(width: nil, height: proposal.height)
        return view.sizeThatFits(own).width <= limit ? own : ProposedViewSize(width: limit, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map { $0.sizeThatFits(offer(proposal, to: $0)) } ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let view = subviews.first { view.place(at: bounds.origin, proposal: offer(proposal, to: view)) }
    }
}

/// What the bar floats on: Liquid Glass, which has an edge of its own, and before macOS 26 and iPadOS 26 a material with a hairline.
struct EditBarGround: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: EditBarContentView.cornerRadius, style: .continuous)
        if #available(macOS 26, iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay { shape.strokeBorder(Color.hairline, lineWidth: 1) }
        }
    }
}

private struct IconInBar: ViewModifier {
    let hint: String
    func body(content: Content) -> some View { content.labelStyle(.iconOnly).buttonStyle(.bordered).controlSize(.small).help(hint) }
}

/// The crop as numbers, which is all there is for a frame that the template turns.
private struct CropValues: View {
    let settings: SettingsModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeading("Crop Values")
            SettingsView(settings: settings).panelControls()
        }
        .padding(16).frame(width: 260)
    }
}

/// What the Inspector has of the box, while that is closed.
private struct BoxSettings: View {
    let photo: SelectedPhoto
    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) { ForEach(photo.settings.filter { !$0.visibleFields.isEmpty }) { SettingsView(settings: $0) } }.panelControls().padding(16)
        }
        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 440).fixedSize(horizontal: false, vertical: true).frame(width: 280)
    }
}

private struct FormatToggleButton: View {
    let button: EditBarButton
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            labelText
                .frame(minWidth: 22)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(button.active ? .accentColor : nil)
        .background(
            button.active
                ? RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.accentColor.opacity(0.18))
                : nil
        )
        .disabled(button.isDisabled)
        .help(button.label)
        .accessibilityLabel(button.label)
        .accessibilityAddTraits(button.active ? .isSelected : [])
    }

    private var labelText: Text {
        let text = button.symbol ?? button.label
        switch button.id {
        case "italic":
            return Text(text).font(.body).italic()
        case "strike":
            return Text(text).font(.body.weight(.semibold)).strikethrough()
        default:
            return Text(text).font(.body.weight(.semibold))
        }
    }
}

private struct ResolutionBadgeView: View {
    let ppi: Int
    let status: EditBarState.ResolutionStatus

    var body: some View {
        Text("\(ppi) ppi")
            .font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .fixedSize()
            .help(tooltip)
            .accessibilityLabel("Print resolution")
            .accessibilityValue("\(ppi) ppi")
    }

    private var foreground: Color {
        switch status {
        case .ok: .secondary
        case .warn: .orange
        case .low: .red
        }
    }

    private var background: Color {
        switch status {
        case .ok: .secondary.opacity(0.12)
        case .warn: .orange.opacity(0.18)
        case .low: .red.opacity(0.18)
        }
    }

    private var tooltip: String {
        switch status {
        case .ok: "Print resolution"
        case .warn: "Print resolution below the template's target"
        case .low: "Print resolution below the template's minimum"
        }
    }
}

private struct EditBarOptionList: View {
    let options: [EditBarDescription.Option]
    let onChoose: (String) -> Void

    var body: some View {
        ForEach(Array(options.enumerated()), id: \.offset) { _, option in
            if option.startsGroup { Divider() }
            if let nested = option.options {
                Menu(option.label) {
                    EditBarOptionList(options: nested, onChoose: onChoose)
                }
                .disabled(!option.isEnabled)
            } else {
                Button(option.label) {
                    onChoose(option.id)
                }
                .disabled(!option.isEnabled)
                .help(option.hint ?? "")
            }
        }
    }
}
