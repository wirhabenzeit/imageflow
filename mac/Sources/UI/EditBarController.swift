import Foundation
import ImageFlowBookCore
import ImageFlowPageChannel
import Observation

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

// MARK: - The bar's state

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
    /// The settings that may stand in the row, the last of which are the first to go behind `More` (`EditBarContentView`).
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
        func field(_ key: CropValue, _ label: String, _ range: ClosedRange<Double>, usual: Double, _ value: Double?) -> InspectorModel.Item {
            let number = Parameter(.number(min: range.lowerBound, max: range.upperBound, isInteger: false), label: label, defaultValue: .number(usual), step: 0.01)
            return .field(.init(target: ParameterAddress(sheet: nil, key: ExactString(key.rawValue)), parameter: number, label: label, description: nil, value: .number(value ?? usual)))
        }
        return [field(.centerX, "Horizontal", 0 ... 1, usual: 0.5, snapshot.center.map { Double($0.x) }), field(.centerY, "Vertical", 0 ... 1, usual: 0.5, snapshot.center.map { Double($0.y) }),
                field(.zoom, "Zoom", 1 ... 20, usual: 1, snapshot.zoom)]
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
