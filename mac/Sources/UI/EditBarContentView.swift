import Foundation
import ImageFlowBookCore
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Platform-independent Edit Bar model

public enum EditBarKind: String, Equatable, Sendable {
    case none
    case crop
    case text
    case element
    case popover
}

public enum EditBarResolutionStatus: String, Equatable, Sendable {
    case ok
    case warn
    case low
}

public struct EditBarFormatButton: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let symbol: String?
    public let active: Bool
    public let isDisabled: Bool

    public init(id: String, label: String, symbol: String?, active: Bool, isDisabled: Bool) {
        self.id = id
        self.label = label
        self.symbol = symbol
        self.active = active
        self.isDisabled = isDisabled
    }
}

public struct EditBarSnapshot: Equatable, Sendable {
    public var kind: EditBarKind
    public var label: String
    public var zoom: Double
    public var minZoom: Double
    public var maxZoom: Double
    /// The middle of the part that shows, in parts of the photo; nil from a page that does not say it.
    public var center: CGPoint?
    public var ppi: Int?
    public var resolutionStatus: EditBarResolutionStatus
    public var canReset: Bool
    public var canTurn: Bool
    public var canRemove: Bool
    public var buttons: [EditBarFormatButton]
    public var bar: EditBarDescription?

    public init(kind: EditBarKind = .none, label: String = "", zoom: Double = 1, minZoom: Double = 1, maxZoom: Double = 1,
                center: CGPoint? = nil, ppi: Int? = nil, resolutionStatus: EditBarResolutionStatus = .ok, canReset: Bool = false,
                canTurn: Bool = false, canRemove: Bool = false, buttons: [EditBarFormatButton] = [],
                bar: EditBarDescription? = nil) {
        self.kind = kind
        self.label = label
        self.zoom = zoom
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.center = center
        self.ppi = ppi
        self.resolutionStatus = resolutionStatus
        self.canReset = canReset
        self.canTurn = canTurn
        self.canRemove = canRemove
        self.buttons = buttons
        self.bar = bar
    }

    public static let none = EditBarSnapshot()
}

public enum EditBarTurn: String, Sendable { case left, right, flipHorizontal = "flip-horizontal", flipVertical = "flip-vertical" }

public enum EditBarCommand: Equatable {
    case zoom(value: Double, final: Bool)
    case reset
    case turn(EditBarTurn)
    /// The part of the photo that shows, as `centerX`, `centerY` or `zoom`.
    case place(String, Double)
    case caption
    case remove
    case format(id: String)
    case item(id: String, revision: Int, value: Value?)
    case done
    case cancel
}

// MARK: - Observable controller

/// Cross-platform observable state for the floating canvas edit bar: photo crop controls, text formatting,
/// and schema-driven element/popover settings with automatic overflow into a `More` / `Settings` popover.
@MainActor @Observable
public final class EditBarController {
    public struct InlineField: Identifiable {
        public let id: String
        public let state: SettingState
        public let settings: SettingsModel
    }

    public struct LabelItem: Identifiable, Equatable {
        public let id: String
        public let text: String
        public let tone: String?
        public let hint: String?
    }

    public struct MenuItemModel: Identifiable, Equatable {
        public let id: String
        public let label: String
        public let isEnabled: Bool
        public let hint: String?
        public let options: [EditBarDescription.Option]
    }

    public struct ButtonItemModel: Identifiable, Equatable {
        public let id: String
        public let label: String
        public let isEnabled: Bool
        public let hint: String?
    }

    private struct SettingsPlan: Equatable {
        let owner: String
        let kinds: [String]
        let fields: [SettingsModel.Plan]
        let more: [SettingsModel.Plan]
    }

    public private(set) var snapshot: EditBarSnapshot = .none
    public private(set) var labels: [LabelItem] = []
    public private(set) var menus: [MenuItemModel] = []
    public private(set) var inRowFields: [InlineField] = []
    public private(set) var moreSettings: SettingsModel?
    public private(set) var actionButtons: [ButtonItemModel] = []

    /// Current log(zoom) tracked by the slider; incoming echoes are ignored while dragging.
    public var sliderLogZoom: Double = 0
    public var isTrackingZoom = false

    /// Controls presentation of the `More` / `Settings` popover.
    public var isMorePresented = false {
        didSet {
            if oldValue && !isMorePresented {
                moreSettings?.commitPending()
            }
        }
    }

    /// The photo whose crop editor is open, as the Inspector shows it.
    @ObservationIgnored public var photo: SelectedPhoto?
    /// The Inspector is closed, and so the bar has the settings and the caption of the photo.
    public var showsPhotoSettings = false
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
        let model = SettingsModel(Self.cropFields(EditBarSnapshot()))
        model.onCommit = { [weak self] state, value in if let number = value.number { self?.onCommand?(.place(state.field.target.key.text, number)) } }
        return model
    }()
    static func cropFields(_ snapshot: EditBarSnapshot) -> [InspectorModel.Item] {
        let numbers: [(key: String, label: String, standard: Double, least: Double, most: Double, value: Double?)] = [
            ("centerX", "Horizontal", 0.5, 0, 1, snapshot.center.map { Double($0.x) }), ("centerY", "Vertical", 0.5, 0, 1, snapshot.center.map { Double($0.y) }), ("zoom", "Zoom", 1, 1, 20, snapshot.zoom)]
        return numbers.compactMap { key, label, standard, least, most, value in
            let declared: [(String, JSON)] = [("type", .string("number")), ("label", .string(label)), ("default", .number(standard)), ("min", .number(least)), ("max", .number(most)), ("step", .number(0.01))]
            guard let parameter = try? Parameter(.record(declared)) else { return nil }
            return .field(.init(target: ParameterAddress(sheet: nil, key: ExactString(key)), parameter: parameter, label: label, description: nil, value: .number(value ?? standard)))
        }
    }

    /// Maximum bar width supplied by the host (typically canvas width minus horizontal margin).
    public var availableWidth: CGFloat = 0 {
        didSet {
            if availableWidth != oldValue, snapshot.bar != nil {
                applySettings(snapshot.bar)
            }
        }
    }

    @ObservationIgnored public var onCommand: ((EditBarCommand) -> Void)?
    @ObservationIgnored public var onChooseFile: SettingsModel.FileChooser?
    @ObservationIgnored public var files: () -> [InspectorForm.File] = { [] }
    @ObservationIgnored public var onLayoutChange: (() -> Void)?

    @ObservationIgnored private var activeBar: EditBarDescription?
    @ObservationIgnored private var currentPlan: SettingsPlan?
    @ObservationIgnored private var measuredKey: (SettingsPlan, CGFloat)?

    public init() {}

    public var isVisible: Bool { snapshot.kind != .none }
    public var moreButtonTitle: String { inRowFields.isEmpty ? "Settings" : "More" }

    public var minLogZoom: Double { log(max(snapshot.minZoom, 0.01)) }
    public var maxLogZoom: Double { max(log(max(snapshot.maxZoom, 0.01)), minLogZoom + 0.001) }

    public func apply(_ next: EditBarSnapshot) {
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
        onLayoutChange?()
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
        onCommand?(.item(id: menuID, revision: bar.revision, value: .text(ExactString(optionID))))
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
        for one in inRowFields { one.settings.commitPending() }
        moreSettings?.commitPending()
    }

    // MARK: - Test & inspection hooks

    public var titles: [String] {
        menus.map(\.label)
            + inRowFields.map(\.state.field.label)
            + (moreSettings != nil ? [moreButtonTitle] : [])
            + actionButtons.map(\.label)
    }

    public var states: [SettingState] {
        inRowFields.map(\.state) + (moreSettings?.states ?? [])
    }

    @discardableResult
    public func openMore() -> Bool {
        guard moreSettings != nil else { return false }
        isMorePresented.toggle()
        return isMorePresented
    }

    // MARK: - Schema-driven settings layout

    private func applySettings(_ next: EditBarDescription?) {
        guard let next else {
            isMorePresented = false
            activeBar = nil
            currentPlan = nil
            measuredKey = nil
            clearSettings()
            return
        }
        if next.owner != activeBar?.owner { isMorePresented = false }

        let all = SettingsPlan(owner: next.owner, kinds: next.items.compactMap(Self.kindKey),
                               fields: next.items.flatMap(\.settings).map(SettingsModel.Plan.init), more: [])
        let budget = max(0, availableWidth - 104) // Done button + separator + outer padding
        let alreadyMeasured = measuredKey.map { $0 == (all, availableWidth) } ?? false
        measuredKey = (all, availableWidth)

        let rowCandidates = next.items.filter { $0.row != nil }
        let nonRowSettings = next.items.filter { $0.row == nil && !$0.settings.isEmpty }
        let inside = alreadyMeasured
            ? min(inRowFields.count, rowCandidates.count)
            : Self.fittingRowFieldCount(for: next, rowBudget: budget)

        let rowItems = Array(rowCandidates.prefix(inside))
        let moreItems = Array(rowCandidates.dropFirst(inside)) + nonRowSettings
        let wanted = SettingsPlan(owner: next.owner, kinds: next.items.compactMap(Self.kindKey),
                                  fields: rowItems.flatMap(\.settings).map(SettingsModel.Plan.init),
                                  more: moreItems.flatMap(\.settings).map(SettingsModel.Plan.init))
        activeBar = next
        if wanted != currentPlan {
            rebuildSettings(next, rowFields: rowItems.compactMap(\.row), moreItems: moreItems.flatMap(\.settings), plan: wanted)
        }
        updateSettings(next)
    }

    /// If SwiftUI's real measured bar width exceeds `availableWidth`, drops one inline field from the end
    /// into `More` until the actual rendered bar fits.
    public func shrinkRowIfOverflowing(measuredWidth: CGFloat) {
        guard availableWidth > 0, measuredWidth > availableWidth + 0.5,
              let bar = activeBar, !inRowFields.isEmpty else { return }
        let nextInside = inRowFields.count - 1
        let rowCandidates = bar.items.filter { $0.row != nil }
        let nonRowSettings = bar.items.filter { $0.row == nil && !$0.settings.isEmpty }
        let rowItems = Array(rowCandidates.prefix(nextInside))
        let moreItems = Array(rowCandidates.dropFirst(nextInside)) + nonRowSettings
        let wanted = SettingsPlan(owner: bar.owner, kinds: bar.items.compactMap(Self.kindKey),
                                  fields: rowItems.flatMap(\.settings).map(SettingsModel.Plan.init),
                                  more: moreItems.flatMap(\.settings).map(SettingsModel.Plan.init))
        if wanted != currentPlan {
            rebuildSettings(bar, rowFields: rowItems.compactMap(\.row), moreItems: moreItems.flatMap(\.settings), plan: wanted)
            updateSettings(bar)
            onLayoutChange?()
        }
    }

    /// Computes how many inline-eligible fields fit inside `rowBudget` points, dropping fields from the end
    /// into the `More` popover when space is tight.
    public static func fittingRowFieldCount(for bar: EditBarDescription, rowBudget: CGFloat) -> Int {
        let rowCandidates = bar.items.filter { $0.row != nil }
        guard !rowCandidates.isEmpty else { return 0 }
        guard rowBudget > 0 else { return rowCandidates.count }

        let hasFixedMore = bar.items.contains { $0.row == nil && !$0.settings.isEmpty }
        let spacing: CGFloat = 12
        var fixedWidths: [CGFloat] = []
        for item in bar.items {
            switch item {
            case .label(_, let text, _, _):
                fixedWidths.append(min(220, CGFloat(text.count) * 7.2 + 8))
            case .menu(_, let label, _, _, _):
                fixedWidths.append(min(220, CGFloat(label.count) * 7.2 + 44))
            case .button(let id, let label, _, _) where id != "done":
                fixedWidths.append(CGFloat(label.count) * 7.2 + 28)
            default:
                break
            }
        }
        let fieldWidths: [CGFloat] = rowCandidates.compactMap(\.row).map(Self.estimatedWidth(of:))
        for inside in stride(from: rowCandidates.count, through: 0, by: -1) {
            let needsMore = hasFixedMore || inside < rowCandidates.count
            var widths = fixedWidths
            widths.append(contentsOf: fieldWidths.prefix(inside))
            if needsMore { widths.append(inside == 0 ? 86 : 72) }
            let total = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * spacing
            if total <= rowBudget || inside == 0 { return inside }
        }
        return 0
    }

    private static func estimatedWidth(of field: EditBarDescription.Field) -> CGFloat {
        let labelWidth = CGFloat(field.field.label.count) * 7.0
        switch field.field.parameter.kind {
        case .boolean: return labelWidth + 42
        case .number: return labelWidth + 82
        case .color: return labelWidth + 52
        case .options(let options):
            let widest = options.map(\.count).max() ?? 6
            return labelWidth + CGFloat(widest) * 7.0 + 44
        case .string: return labelWidth + 124
        case .date: return labelWidth + 108
        case .file: return labelWidth + 126
        case .list: return labelWidth + 120
        }
    }

    private static func kindKey(_ item: EditBarDescription.Item) -> String? {
        switch item {
        case .label(let id, _, _, _): "label " + id
        case .button(let id, let label, _, _): "button " + id + label
        case .menu(let id, _, _, _, _): "menu " + id
        default: nil
        }
    }

    private func clearSettings() {
        labels = []
        menus = []
        inRowFields = []
        moreSettings = nil
        actionButtons = []
    }

    private func rebuildSettings(_ next: EditBarDescription, rowFields: [EditBarDescription.Field],
                                 moreItems: [InspectorModel.Item], plan: SettingsPlan) {
        commitPending()
        let wasOpen = isMorePresented
        clearSettings()
        currentPlan = plan

        for field in rowFields {
            let model = SettingsModel([.field(field.field)])
            guard let state = model.states.first else { continue }
            wire(model)
            inRowFields.append(InlineField(id: field.id, state: state, settings: model))
        }
        if !moreItems.isEmpty {
            let model = SettingsModel(moreItems)
            wire(model)
            moreSettings = model
        }
        if wasOpen && moreSettings == nil { isMorePresented = false }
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

    private func updateSettings(_ next: EditBarDescription) {
        var nextLabels: [LabelItem] = []
        var nextMenus: [MenuItemModel] = []
        var nextButtons: [ButtonItemModel] = []
        for (index, item) in next.items.enumerated() {
            switch item {
            case .label(let id, let text, let tone, let hint):
                nextLabels.append(LabelItem(id: id.isEmpty ? "label-\(index)" : id, text: text, tone: tone, hint: hint))
            case .menu(let id, let label, let isEnabled, let hint, let options):
                nextMenus.append(MenuItemModel(id: id, label: label, isEnabled: isEnabled, hint: hint, options: options))
            case .button(let id, let label, let isEnabled, let hint) where id != "done":
                nextButtons.append(ButtonItemModel(id: id, label: label, isEnabled: isEnabled, hint: hint))
            default:
                break
            }
        }
        labels = nextLabels
        menus = nextMenus
        actionButtons = nextButtons

        let allFields = next.items.flatMap(\.fields)
        let currentFiles = files()
        for inline in inRowFields {
            if let field = allFields.first(where: { $0.id == inline.id }) {
                inline.state.show(field.field, files: currentFiles, enabled: field.isEnabled, basis: nil)
            }
        }
        if let more = moreSettings {
            let insideIDs = Set(inRowFields.map(\.id))
            let items = next.items.filter { $0.row.map { !insideIDs.contains($0.id) } ?? !$0.settings.isEmpty }
            let ordered = items.filter { $0.row != nil } + items.filter { $0.row == nil }
            more.show(.init(items: ordered.flatMap(\.settings)), files: currentFiles,
                      enabled: ordered.flatMap(\.fields).contains(where: \.isEnabled), basis: nil)
        }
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
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            controller.shrinkRowIfOverflowing(measuredWidth: width)
        }
        .help(controller.snapshot.bar?.hint ?? "")
    }

    // MARK: - Crop mode

    @ViewBuilder
    private var cropControls: some View {
        let state = controller.snapshot

        Text(state.label)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 180, alignment: .leading)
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
                Button("Caption…") { controller.onCommand?(.caption) }.buttonStyle(.bordered).controlSize(.small).fixedSize().help("Edit the caption of the photo")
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

        Text(state.label)
            .font(.callout.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 180, alignment: .leading)
            .padding(.trailing, 4)

        ForEach(state.buttons) { button in
            FormatToggleButton(button: button) {
                controller.toggleFormat(button.id)
            }
        }
    }

    // MARK: - Element / Popover settings mode

    @ViewBuilder
    private var settingsControls: some View {
        HStack(spacing: 12) {
            ForEach(controller.labels) { item in
                Text(item.text)
                    .font(.callout.weight(item.tone == "title" ? .semibold : .regular))
                    .foregroundStyle(labelColor(for: item.tone))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 220, alignment: .leading)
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

            ForEach(controller.inRowFields) { inline in
                SettingControl(state: inline.state, isInRow: true)
                    .controlSize(.small)
                    .font(.callout)
                    .fixedSize()
                    .disabled(!inline.state.isEnabled)
            }

            if let more = controller.moreSettings {
                Button {
                    controller.isMorePresented.toggle()
                } label: {
                    Label(controller.moreButtonTitle, systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .help(controller.inRowFields.isEmpty ? "" : "More settings")
                .popover(isPresented: $controller.isMorePresented, arrowEdge: .bottom) {
                    ScrollView(.vertical) {
                        SettingsView(settings: more).padding(16)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 440)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280)
                    .dynamicTypeSize(typeSize)
                }
            }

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
        .padding(.trailing, 4)
    }

    private func labelColor(for tone: String?) -> Color {
        switch tone {
        case "error": .red
        case "title": .primary
        default: .secondary
        }
    }
}

/// What the bar floats on: Liquid Glass, which has an edge of its own, and before macOS 26 and iPadOS 26 a material with a hairline.
private struct EditBarGround: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: EditBarContentView.cornerRadius, style: .continuous)
        if #available(macOS 26, iOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay { shape.strokeBorder(line, lineWidth: 1) }
        }
    }

    private var line: Color {
        #if os(macOS)
        Color(nsColor: .separatorColor)
        #else
        Color(uiColor: .separator)
        #endif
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
    let button: EditBarFormatButton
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
    let status: EditBarResolutionStatus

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
