import AppKit
import ImageFlowBookCore

// The controls of the settings that `InspectorModel` describes. The Inspector, the section of a selected photo and the sidebar's Book settings draw theirs with
// them, so that all three look and behave alike.

/// Settings one below the other, and groups of them with a heading, which may hold groups themselves.
@MainActor
final class SettingsBox {
    typealias FileChooser = ([String]) async -> String?
    /// Which controls there are: with another plan they have to be made anew.
    indirect enum Plan: Equatable {
        case field(ParameterAddress, label: String, description: String?, Parameter)
        case group(label: String, description: String?, [Plan])
        init(_ item: InspectorModel.Item) {
            switch item {
            case .field(let field): self = .field(field.target, label: field.label, description: field.description, field.parameter)
            case .group(let group): self = .group(label: group.label, description: group.description, group.items.map(Plan.init))
            }
        }
    }
    private enum Node { case field(FieldControl), group(NSStackView, [Node]) }

    let stack = NSStackView()
    /// Of the settings in groups too, in order.
    private(set) var controls: [FieldControl] = []
    var onCommit: ((FieldControl, Value) -> Void)?
    var onChooseFile: FileChooser?
    /// The controls need another height, though no other value was shown.
    var onResize: (() -> Void)?
    private var nodes: [Node] = []
    private let showsFilesOnly: Bool

    /// `showsFilesOnly`: a setting that names a file cannot be changed.
    init(_ items: [InspectorModel.Item], showsFilesOnly: Bool = false) {
        self.showsFilesOnly = showsFilesOnly
        nodes = build(items, in: stack)
    }
    /// Settings that follow each other stand closer than groups do.
    private func build(_ items: [InspectorModel.Item], in stack: NSStackView) -> [Node] {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        var isFieldBefore = false, last: NSView?
        return items.map { item in
            defer { if case .field = item { isFieldBefore = true } else { isFieldBefore = false } }
            switch item {
            case .field(let field):
                let control = makeFieldControl(field, showsFilesOnly: showsFilesOnly)
                control.onCommit = { [weak self, weak control] value in if let control { self?.onCommit?(control, value) } }
                control.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
                control.onResize = { [weak self] in self?.onResize?() }
                controls.append(control)
                if isFieldBefore, let last { stack.setCustomSpacing(10, after: last) }
                stack.addFilling(control.stack)
                last = control.stack
                return .field(control)
            case .group(let group):
                let outer = NSStackView(), inner = NSStackView()
                outer.orientation = .vertical
                outer.alignment = .leading
                outer.spacing = 10
                if !group.label.isEmpty { outer.addFilling(makeLabel(group.label, font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)) }
                if let description = group.description, !description.isEmpty { outer.addFilling(makeCaption(description)) }
                let nodes = build(group.items, in: inner)
                outer.addFilling(inner)
                stack.addFilling(outer)
                last = outer
                return .group(outer, nodes)
            }
        }
    }

    /// The settings that show now, in order.
    private(set) var visibleFields: [InspectorModel.Field] = []
    /// Shows these values, which are of the same plan. False if none of the settings shows with them.
    @discardableResult
    func show(_ settings: InspectorForm.Settings, files: [InspectorForm.File]?, enabled: Bool, basis: ControlBasis?) -> Bool {
        visibleFields = []
        func show(_ nodes: [Node], _ items: [InspectorModel.Item], _ isShown: Bool) -> Bool {
            var isAnyShown = false
            for (node, item) in zip(nodes, items) {
                var isShown = isShown && InspectorModel.meets(item.when, settings.values)
                switch (node, item) {
                case (.field(let control), .field(let field)):
                    control.stack.isHidden = !isShown
                    control.show(field, files: files ?? [], enabled: enabled, basis: basis)
                    if isShown { visibleFields.append(field) }
                case (.group(let stack, let inside), .group(let group)):
                    isShown = show(inside, group.items, isShown)
                    stack.isHidden = !isShown
                default: break
                }
                isAnyShown = isAnyShown || isShown
            }
            return isAnyShown
        }
        let isAnyShown = show(nodes, settings.items, true)
        stack.isHidden = !isAnyShown
        return isAnyShown
    }

    /// The field whose editor is `responder` and holds text that is not committed, with that text.
    func uncommitted(in responder: NSResponder?) -> (field: InspectorModel.Field, value: Value)? {
        for control in controls { if let value = control.uncommittedValue(in: responder) { return (control.field, value) } }
        return nil
    }
    func control(forKey key: String) -> FieldControl? { controls.first { $0.field.target.key.text == key } }
    func commitPending() { for control in controls { control.commitPending() } }
    /// `path`: `ParameterAddress.editPath`.
    func discard(_ path: String) { for control in controls where control.field.target.editPath == path { control.discard() } }
}

@MainActor
private func makeFieldControl(_ field: InspectorModel.Field, showsFilesOnly: Bool = false) -> FieldControl {
    switch field.parameter.kind {
    case .boolean: return BooleanControl(field: field)
    case .options: return EnumControl(field: field)
    case .number: return NumberControl(field: field)
    case .string: return StringControl(field: field)
    case .color: return ColorControl(field: field)
    case .date: return DateControl(field: field)
    case .file: return showsFilesOnly ? ReadOnlyControl(field: field) : FileControl(field: field)
    case .list: return ListControl(field: field)
    }
}

/// A setting's row: its control, what is said about it, and what the user entered that is not in the book yet.
@MainActor
class FieldControl: NSObject {
    private(set) var field: InspectorModel.Field
    /// What the control showed when the change that is under way began, or shows now.
    private(set) var basis: ControlBasis?
    /// Those of the book, for a control that names one.
    private(set) var files: [InspectorForm.File] = []
    let stack = NSStackView()
    var onCommit: ((Value) -> Void)?
    var onChooseFile: SettingsBox.FileChooser?
    var onResize: (() -> Void)?
    private let problemLabel = makeCaption("Enter a value within the field’s limits.")

    init(field: InspectorModel.Field) {
        self.field = field
        super.init()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        // What the parameter says of itself is written for agents too. Without a description for the control it is there on demand.
        if field.description == nil { stack.toolTip = field.parameter.description }
        problemLabel.textColor = .systemRed
        problemLabel.isHidden = true
    }

    /// Adds the rows and the description below them; subclasses call this once from their initialiser.
    final func install(_ rows: [NSView]) {
        for row in rows { stack.addFilling(row) }
        if let description = field.description, !description.isEmpty { stack.addFilling(makeCaption(description)) }
        stack.addFilling(problemLabel)
    }
    final func fieldLabel() -> NSTextField { makeLabel(field.label, font: .systemFont(ofSize: 12), color: .labelColor) }
    final func horizontal(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    /// Refreshes the control, and with it what the user's next change is of.
    final func show(_ next: InspectorModel.Field, files: [InspectorForm.File], enabled: Bool, basis: ControlBasis?) {
        if !isChanging { self.basis = basis }
        self.files = files
        update(next, enabled: enabled)
    }

    /// The user has begun to change the value and it is not committed: it stays on show, whatever the book gets meanwhile.
    var isChanging: Bool { false }
    /// Commits at once what `uncommittedValue` holds back.
    func commitPending() {}
    /// Forgets what was entered and not committed.
    func discard() { showProblem(false) }
    /// Refreshes the control from the latest field and enabled state.
    func update(_ next: InspectorModel.Field, enabled: Bool) { field = next }

    /// Lays the control out in one line of 28 points, for a bar: without its slider and what is said below it, which the tooltip says.
    final func layInRow() {
        for constraint in stack.constraints where constraint.firstAttribute == .width && constraint.secondAttribute == .width { constraint.isActive = false }
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.toolTip = field.description ?? field.parameter.description
        for view in stack.arrangedSubviews {
            if view is NSSlider || view is NSTextField && view !== stack.arrangedSubviews.first && !(view as! NSTextField).isEditable { view.removeFromSuperview() }
            else if let popUp = view as? NSPopUpButton { popUp.controlSize = .small; popUp.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true }
            else if let segments = view as? NSSegmentedControl { segments.controlSize = .small }
            else if let text = view as? NSTextField, text.isEditable { text.controlSize = .small; text.widthAnchor.constraint(equalToConstant: 180).isActive = true }
        }
        (stack.arrangedSubviews.first as? NSTextField)?.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    /// False for a value that the template does not allow, which the user is told at the field.
    @discardableResult
    final func commit(_ value: Value) -> Bool {
        let isAllowed = field.parameter.allows(value)
        showProblem(!isAllowed)
        if isAllowed { onCommit?(value) }
        return isAllowed
    }
    final func showProblem(_ shows: Bool) {
        guard problemLabel.isHidden == shows else { return }
        problemLabel.isHidden = !shows
        onResize?()
    }

    /// What was entered into this field and not committed yet: text in the field's editor (`responder`), or a colour
    /// picked and waiting for its pause; nil for a field with none, or none that differs from what the book holds.
    func uncommittedValue(in responder: NSResponder?) -> Value? { nil }

    /// Starts typing `text` into the field without committing it (the checks' stand-in for a user who is mid-edit).
    func beginTyping(_ text: String) -> Bool { false }
}

@MainActor
private final class BooleanControl: FieldControl {
    private let toggle = NSSwitch()

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        toggle.target = self
        toggle.action = #selector(changed(_:))
        toggle.controlSize = .small
        let label = fieldLabel()
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        install([horizontal([label, toggle])])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        toggle.state = next.value.isTrue || next.value.number.map { $0 != 0 } == true ? .on : .off
        toggle.isEnabled = enabled
    }

    @objc private func changed(_ sender: NSSwitch) {
        commit(.bool(sender.state == .on))
    }
}

@MainActor
private final class EnumControl: FieldControl {
    private let segmented: NSSegmentedControl?
    private let popUp: NSPopUpButton?

    override init(field: InspectorModel.Field) {
        let labels = Self.options(field).map { field.parameter.optionLabels[$0] ?? $0 }
        if labels.count <= 3 && labels.allSatisfy({ $0.count <= 12 }) {
            segmented = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
            popUp = nil
        } else {
            segmented = nil
            popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp?.addItems(withTitles: labels)
        }
        super.init(field: field)
        let control: NSControl = segmented ?? popUp!
        control.target = self
        control.action = #selector(changed(_:))
        segmented?.segmentDistribution = .fillEqually
        install([fieldLabel(), control])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        let index = Self.index(next)
        if let segmented {
            for segment in 0 ..< segmented.segmentCount {
                segmented.setSelected(segment == index, forSegment: segment)
            }
            segmented.isEnabled = enabled
        }
        if let popUp {
            if let index { popUp.selectItem(at: index) } else { popUp.select(nil) }
            popUp.isEnabled = enabled
        }
    }

    @objc private func changed(_ sender: NSControl) {
        let options = Self.options(field)
        let index = segmented?.selectedSegment ?? popUp?.indexOfSelectedItem ?? -1
        guard options.indices.contains(index), index != Self.index(field) else { return }
        commit(.text(ExactString(options[index])))
    }

    private static func options(_ field: InspectorModel.Field) -> [String] { if case .options(let options) = field.parameter.kind { return options }; return [] }
    private static func index(_ field: InspectorModel.Field) -> Int? { options(field).firstIndex { .text(ExactString($0)) == field.value } }
}

/// A number: a value readout / text field (with its unit) and, when the range is known, a slider. Dragging
/// only updates the readout; the change is committed when the mouse is released (or a key press ends).
@MainActor
private final class NumberControl: FieldControl, NSTextFieldDelegate {
    private let slider: NSSlider?
    private let textField = NSTextField()
    private var committed: Double = 0
    private var dragging = false
    private var shownText = ""

    override init(field: InspectorModel.Field) {
        let (min, max) = Self.range(field)
        if let min, let max, max > min {
            slider = NSSlider(value: min, minValue: min, maxValue: max, target: nil, action: nil)
        } else {
            slider = nil
        }
        super.init(field: field)

        textField.alignment = .right
        textField.controlSize = .small
        textField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        textField.delegate = self
        textField.target = self
        textField.action = #selector(textCommitted(_:))
        textField.cell?.sendsActionOnEndEditing = true
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.widthAnchor.constraint(equalToConstant: 62).isActive = true

        var headerViews: [NSView] = [fieldLabel(), textField]
        if let unit = field.parameter.unit, !unit.isEmpty {
            headerViews.append(makeLabel(unit, font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
        }
        let header = horizontal(headerViews)
        header.views.first?.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var rows: [NSView] = [header]
        if let slider {
            slider.isContinuous = true
            slider.target = self
            slider.action = #selector(sliderChanged(_:))
            slider.controlSize = .small
            rows.append(slider)
        }
        install(rows)
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        let value = next.value.number ?? next.parameter.defaultValue.number ?? Self.range(next).min ?? 0
        committed = value
        if !isChanging {
            slider?.doubleValue = value
            write(value)
        }
        slider?.isEnabled = enabled
        textField.isEnabled = enabled
    }

    private func write(_ value: Double) {
        shownText = NumberText.format(value)
        if textField.stringValue != shownText { textField.stringValue = shownText }
    }

    override var isChanging: Bool { dragging || textField.currentEditor().map { $0.string != shownText } ?? false }

    override func commitPending() {
        if dragging, let slider {
            dragging = false
            commitIfChanged(normalized(slider.doubleValue))
        } else if isChanging { textCommitted(textField) }
    }

    override func discard() {
        super.discard()
        dragging = false
        textField.abortEditing()
    }

    /// Clamps to the declared range and snaps to the step (relative to the minimum), trimming float noise.
    private func normalized(_ raw: Double) -> Double {
        var value = raw
        let (min, max) = Self.range(field)
        if let step = field.parameter.step ?? (isInteger ? 1 : nil), step > 0 {
            let base = min ?? 0
            value = base + ((value - base) / step).rounded() * step
        }
        if let min { value = Swift.max(value, min) }
        if let max { value = Swift.min(value, max) }
        return (value * 1_000_000).rounded() / 1_000_000
    }

    private func commitIfChanged(_ value: Double) {
        guard abs(value - committed) > 1e-9 else { return }
        committed = value
        commit(.number(value))
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        let value = normalized(sender.doubleValue)
        write(value)
        switch NSApp.currentEvent?.type {
        case .leftMouseDown, .leftMouseDragged:
            dragging = true
        default:
            dragging = false
            sender.doubleValue = value
            commitIfChanged(value)
        }
    }

    override func uncommittedValue(in responder: NSResponder?) -> Value? {
        if dragging, let slider {
            let value = normalized(slider.doubleValue)
            return abs(value - committed) > 1e-9 ? .number(value) : nil
        }
        guard let editor = responder as? NSTextView, editor.delegate === textField, let parsed = NumberText.parse(editor.string) else {
            return nil
        }
        let value = normalized(parsed)
        return abs(value - committed) > 1e-9 ? .number(value) : nil
    }

    @objc private func textCommitted(_ sender: NSTextField) {
        guard let parsed = NumberText.parse(sender.stringValue) else {
            write(committed)
            return
        }
        let value = normalized(parsed)
        write(value)
        slider?.doubleValue = value
        commitIfChanged(value)
    }

    private static func range(_ field: InspectorModel.Field) -> (min: Double?, max: Double?) { if case .number(let min, let max, _) = field.parameter.kind { return (min, max) }; return (nil, nil) }
    private var isInteger: Bool { if case .number(_, _, true) = field.parameter.kind { return true }; return false }
}

/// A string: committed on Return or when editing ends, and only when the text actually changed. A multiline
/// field wraps, and Option-Return inserts a line break. While a text with a limit is being changed, its length is told.
@MainActor
private final class StringControl: FieldControl, NSTextFieldDelegate {
    private let textField = NSTextField()
    private let countLabel = makeCaption("")
    private var committed = ""
    private var shownText = ""
    /// A text that the template does not allow stays until it is changed, or the book has another one.
    private var isRejected = false

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        textField.delegate = self
        textField.target = self
        textField.action = #selector(committedText(_:))
        textField.cell?.sendsActionOnEndEditing = true
        textField.placeholderString = field.parameter.placeholder
        if field.parameter.isMultiline {
            textField.usesSingleLineMode = false
            textField.cell?.wraps = true
            textField.cell?.isScrollable = false
            textField.lineBreakMode = .byWordWrapping
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        }
        countLabel.alignment = .right
        countLabel.isHidden = true
        install([fieldLabel(), textField, countLabel])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        let value = next.value.string ?? ""
        if value != committed, isRejected {
            isRejected = false
            showProblem(false)
        }
        committed = value
        if !isChanging, !isRejected {
            shownText = value
            if textField.stringValue != value { textField.stringValue = value }
        }
        textField.isEnabled = enabled
        showCount()
    }

    override var isChanging: Bool { textField.currentEditor().map { $0.string != shownText } ?? false }
    override func commitPending() { if isChanging { committedText(textField) } }
    override func discard() {
        super.discard()
        isRejected = false
        textField.abortEditing()
        showCount()
    }

    func controlTextDidChange(_ notification: Notification) { showCount() }
    private func showCount() {
        let text = textField.currentEditor()?.string ?? textField.stringValue
        let length = text == committed ? nil : field.parameter.length(of: text)
        if let length { countLabel.stringValue = "\(length.count) / \(length.limit)" }
        guard countLabel.isHidden != (length == nil) else { return }
        countLabel.isHidden = length == nil
        onResize?()
    }

    @objc private func committedText(_ sender: NSTextField) {
        let value = sender.stringValue
        shownText = value
        guard value != committed else {
            isRejected = false
            showProblem(false)
            return showCount()
        }
        isRejected = !commit(.text(ExactString(value)))
        if !isRejected { committed = value }
        showCount()
    }

    override func uncommittedValue(in responder: NSResponder?) -> Value? {
        guard let editor = responder as? NSTextView, editor.delegate === textField, editor.string != committed else { return nil }
        return .text(ExactString(editor.string))
    }

    override func beginTyping(_ text: String) -> Bool {
        guard let window = textField.window, window.makeFirstResponder(textField),
              let editor = textField.currentEditor() else { return false }
        editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.insertText(text)
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard field.parameter.isMultiline, commandSelector == #selector(NSResponder.insertNewline(_:)),
              NSEvent.modifierFlags.contains(.option) else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }
}

/// A color as `#rrggbb`. The well fires on every tweak in the color panel, so changes are coalesced and
/// committed once the user pauses, which keeps a drag through the panel from saving the book each frame.
@MainActor
private final class ColorControl: FieldControl {
    private let well = NSColorWell()
    private var pending: Task<Void, Never>?
    private var committed = ""

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        well.target = self
        well.action = #selector(changed(_:))
        well.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 44),
            well.heightAnchor.constraint(equalToConstant: 22),
        ])
        let label = fieldLabel()
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        install([horizontal([label, well])])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        well.isEnabled = enabled
        guard pending == nil else { return }
        let hex = next.value.string ?? ""
        committed = hex
        if HexColor.format(well.color) != hex.lowercased() || hex.isEmpty {
            well.color = HexColor.parse(hex) ?? .black
        }
    }

    override func uncommittedValue(in responder: NSResponder?) -> Value? {
        guard pending != nil else { return nil }
        let hex = HexColor.format(well.color)
        return hex == committed.lowercased() ? nil : .text(ExactString(hex))
    }

    override var isChanging: Bool { pending != nil }

    override func commitPending() {
        guard pending != nil else { return }
        discard()
        let hex = HexColor.format(well.color)
        guard hex != committed.lowercased() else { return }
        committed = hex
        commit(.text(ExactString(hex)))
    }

    override func discard() {
        super.discard()
        pending?.cancel()
        pending = nil
    }

    override func beginTyping(_ text: String) -> Bool {
        guard let color = HexColor.parse(text) else { return false }
        well.color = color
        changed(well)
        return true
    }

    @objc private func changed(_ sender: NSColorWell) {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            self?.commitPending()
        }
    }
}

/// A day or a month. The picker tells of every digit and every step, so a change is committed once the user pauses.
@MainActor
private final class DateControl: FieldControl {
    private let picker = NSDatePicker()
    private var pending: Task<Void, Never>?
    private var committed = ""

    /// Dates of a book have no time zone.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()
    private static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
    }
    private var text: String {
        let parts = Self.calendar.dateComponents([.year, .month, .day], from: picker.dateValue)
        return String(format: "%04d-%02d-%02d", parts.year ?? 1, parts.month ?? 1, isMonth ? 1 : parts.day ?? 1)
    }
    private var isMonth: Bool { field.parameter.precision == .month }

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        picker.datePickerStyle = .textFieldAndStepper
        picker.datePickerElements = isMonth ? .yearMonth : .yearMonthDay
        picker.calendar = Self.calendar
        picker.timeZone = Self.calendar.timeZone
        picker.controlSize = .small
        picker.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        if case .date(let min, let max) = field.parameter.kind { (picker.minDate, picker.maxDate) = (min.flatMap(Self.date), max.flatMap(Self.date)) }
        picker.target = self
        picker.action = #selector(changed(_:))
        picker.setAccessibilityLabel(field.label)
        let label = fieldLabel()
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        picker.setContentHuggingPriority(.required, for: .horizontal)
        install([horizontal([label, picker])])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        picker.isEnabled = enabled
        guard pending == nil else { return }
        committed = next.value.string ?? ""
        if let date = Self.date(committed), date != picker.dateValue { picker.dateValue = date }
    }

    override var isChanging: Bool { pending != nil }
    override func uncommittedValue(in responder: NSResponder?) -> Value? { pending != nil && text != committed ? .text(ExactString(text)) : nil }
    override func commitPending() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        let value = text
        if value != committed, commit(.text(ExactString(value))) { committed = value }
    }
    override func discard() {
        super.discard()
        pending?.cancel()
        pending = nil
    }

    @objc private func changed(_ sender: NSDatePicker) {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.commitPending()
        }
    }
}

/// One of the book's files of the types that the setting takes, or a new one.
@MainActor
private final class FileControl: FieldControl {
    private let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private static let choose = "choose"
    private var types: [String] { if case .file(let types) = field.parameter.kind { return types }; return [] }

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        popUp.target = self
        popUp.action = #selector(changed(_:))
        popUp.setAccessibilityLabel(field.label)
        popUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        install([fieldLabel(), popUp])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        popUp.isEnabled = enabled
        let current = next.value.string ?? "", known = files.first { $0.id == current }
        var choices = [("", "No file")]
        if !current.isEmpty, known == nil { choices.append((current, "Missing file")) }
        choices += files.filter { $0.isAccepted(types) || $0.id == current }.map { ($0.id, $0.name) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (id, name) in choices {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = id
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let choose = NSMenuItem(title: "Choose File…", action: nil, keyEquivalent: "")
        choose.identifier = NSUserInterfaceItemIdentifier(Self.choose)
        menu.addItem(choose)
        popUp.menu = menu
        popUp.toolTip = known?.name
        popUp.selectItem(at: choices.firstIndex { $0.0 == current } ?? 0)
    }

    @objc private func changed(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem else { return }
        if item.identifier?.rawValue == Self.choose {
            update(field, enabled: true)
            Task { if let id = await onChooseFile?(types), id != field.value.string { commit(.text(ExactString(id))) } }
        } else if let id = item.representedObject as? String, id != field.value.string ?? "" { commit(.text(ExactString(id))) }
    }
}

/// Items with fields of their own: a row for each, which opens to its fields. Every change is one of the whole list, so it is one step of Undo.
@MainActor
private final class ListControl: FieldControl {
    private let rows = NSStackView()
    private let addButton = NSButton(title: "Add", target: nil, action: nil)
    private let limitLabel = makeCaption("")
    private var items: [Value] = []
    /// The book's list when the first of `sent` was made, and the lists that were sent since and that it has not shown. The user goes on with the last one.
    private var base: Value = .null, sent: [Value] = []
    private var openID: ExactString?
    private var shownIDs: [ExactString?] = [], shownOpen: ExactString?, isBuilt = false
    private var summaries: [(button: NSButton, swatch: NSBox)] = []
    private var buttons: [[NSButton]] = []
    private var fields: [(key: ExactString, control: FieldControl)] = []
    private var isEnabled = true

    private var declared: (fields: OrderedMap<Parameter>, min: Int, max: Int) {
        guard case .list(let fields, let min, let max) = field.parameter.kind else { return (.init(), 0, .max) }
        return (fields, min ?? 0, max ?? .max)
    }

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 4
        addButton.controlSize = .small
        addButton.bezelStyle = .rounded
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        addButton.target = self
        addButton.action = #selector(add(_:))
        addButton.setAccessibilityLabel("Add to " + field.label)
        let addRow = NSStackView(views: [addButton])
        addRow.orientation = .horizontal
        install([fieldLabel(), rows, addRow, limitLabel])
    }

    // MARK: What it shows

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        isEnabled = enabled
        let value = next.value
        if let at = sent.lastIndex(of: value) { (base, _) = (value, sent.removeFirst(at + 1)) } else if value != base { sent = [] }
        // The book is still on its way to the last change.
        guard sent.isEmpty else { return refresh() }
        base = value
        // What is being typed belongs to an item, wherever that is now.
        let typed = typedValue
        items = value.list ?? []
        refresh()
        if let typed, !fields.contains(where: { $0.control.isChanging }) { change(typed.item, typed.key, typed.value) }
    }
    private static func id(_ item: Value) -> ExactString? { item.record?["id"]?.text }
    private var openIndex: Int? { openID.flatMap { id in items.firstIndex { Self.id($0) == id } } }
    /// The field of the open item that the user is changing.
    private var typedValue: (item: ExactString, key: ExactString, value: Value)? {
        guard let openID else { return nil }
        return fields.lazy.compactMap { field in
            field.control.isChanging ? field.control.uncommittedValue(in: field.control.stack.window?.firstResponder).map { (openID, field.key, $0) } : nil
        }.first
    }

    private func refresh() {
        let ids = items.map(Self.id)
        if openIndex == nil { openID = nil }
        if !isBuilt || ids != shownIDs || openID != shownOpen {
            build()
            (shownIDs, shownOpen, isBuilt) = (ids, openID, true)
            onResize?()
        }
        let (_, min, max) = declared
        for (index, item) in items.enumerated() {
            let (words, color) = summary(item, index)
            summaries[index].button.title = words
            summaries[index].button.toolTip = words
            summaries[index].swatch.isHidden = color == nil
            summaries[index].swatch.fillColor = color ?? .clear
            for (button, isPossible) in zip(buttons[index], [index > 0, index < items.count - 1, items.count < max, items.count > min]) { button.isEnabled = isEnabled && isPossible }
        }
        if let openIndex, let item = items[openIndex].record {
            for (key, control) in fields {
                guard let parameter = declared.fields[key.text] else { continue }
                control.show(.init(target: field.target, parameter: parameter, label: parameter.label, value: item[key] ?? parameter.defaultValue), files: files, enabled: isEnabled, basis: basis)
            }
        }
        addButton.isEnabled = isEnabled && items.count < max
        limitLabel.isHidden = items.count < max
        limitLabel.stringValue = "At most \(max)."
        rows.isHidden = items.isEmpty
    }
    /// One line for an item: its colour, and the first two of its file, its texts, its choices and its numbers.
    private func summary(_ item: Value, _ index: Int) -> (words: String, color: NSColor?) {
        var parts: [String] = [], color: NSColor?
        for (key, parameter) in declared.fields.entries {
            let value = item.record?[ExactString(key)] ?? parameter.defaultValue, text = value.string ?? ""
            switch parameter.kind {
            case .color: color = color ?? HexColor.parse(text)
            case .file: parts.append(text.isEmpty ? "No file" : files.first { $0.id == text }?.name ?? "Missing file")
            case .options: parts.append(parameter.optionLabels[text] ?? text)
            case .string: if !text.isEmpty { parts.append(parameter.plainText(text)) }
            case .number: if parts.count < 2 { parts.append(text + (parameter.unit.map { " " + $0 } ?? "")) }
            default: break
            }
        }
        let words = parts.prefix(2).joined(separator: " · ")
        return (words.isEmpty ? "\(field.label) \(index + 1)" : words, color)
    }

    private func build() {
        for view in rows.arrangedSubviews { rows.removeArrangedSubview(view); view.removeFromSuperview() }
        (summaries, buttons, fields) = ([], [], [])
        for (index, item) in items.enumerated() {
            let isOpen = openID != nil && Self.id(item) == openID, name = "\(field.label) \(index + 1)"
            let toggle = NSButton(title: "", target: self, action: #selector(toggle(_:)))
            toggle.isBordered = false
            toggle.alignment = .left
            toggle.font = .systemFont(ofSize: 12)
            toggle.lineBreakMode = .byTruncatingTail
            toggle.image = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right", accessibilityDescription: isOpen ? "Close" : "Open")
            toggle.imagePosition = .imageLeading
            toggle.tag = index
            toggle.setContentHuggingPriority(.defaultLow, for: .horizontal)
            toggle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let swatch = NSBox()
            swatch.boxType = .custom
            swatch.borderWidth = 0
            swatch.cornerRadius = 2
            swatch.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([swatch.widthAnchor.constraint(equalToConstant: 10), swatch.heightAnchor.constraint(equalToConstant: 10)])
            let actions: [(symbol: String, words: String, action: Selector)] = [
                ("chevron.up", "Move \(name) up", #selector(moveUp(_:))), ("chevron.down", "Move \(name) down", #selector(moveDown(_:))),
                ("plus.square.on.square", "Duplicate \(name)", #selector(duplicate(_:))), ("trash", "Remove \(name)", #selector(remove(_:))),
            ]
            let own = actions.map { symbol, words, action in
                let button = NSButton(title: "", target: self, action: action)
                button.isBordered = false
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: words)?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
                button.imagePosition = .imageOnly
                button.toolTip = words
                button.setAccessibilityLabel(words)
                button.tag = index
                button.setContentHuggingPriority(.required, for: .horizontal)
                return button
            }
            summaries.append((toggle, swatch))
            buttons.append(own)
            let row = horizontal([swatch, toggle] + own)
            row.spacing = 4
            rows.addFilling(row)
            if isOpen { rows.addFilling(openFields(item)) }
        }
    }
    private func openFields(_ item: Value) -> NSStackView {
        let inside = NSStackView()
        inside.orientation = .vertical
        inside.alignment = .leading
        inside.spacing = 10
        inside.edgeInsets = NSEdgeInsets(top: 2, left: 14, bottom: 8, right: 0)
        for (key, parameter) in declared.fields.entries {
            let key = ExactString(key), control = makeFieldControl(.init(target: field.target, parameter: parameter, label: parameter.label, value: item.record?[key] ?? parameter.defaultValue))
            control.onCommit = { [weak self] value in if let self, let id = self.openID { self.change(id, key, value) } }
            control.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
            control.onResize = { [weak self] in self?.onResize?() }
            inside.addArrangedSubview(control.stack)
            control.stack.widthAnchor.constraint(equalTo: inside.widthAnchor, constant: -14).isActive = true
            fields.append((key, control))
        }
        return inside
    }

    // MARK: Changes

    private func with(_ id: ExactString, _ key: ExactString, _ value: Value) -> [Value]? {
        guard let index = items.firstIndex(where: { Self.id($0) == id }), let item = items[index].record else { return nil }
        var next = items
        next[index] = .record(item.setting([key], value))
        return next
    }
    private func change(_ id: ExactString, _ key: ExactString, _ value: Value) { if let next = with(id, key, value) { apply(next) } }
    private func apply(_ next: [Value]) {
        guard next != items, commit(.list(next)) else { return }
        sent.append(.list(next))
        items = next
        refresh()
    }
    /// The list as the buttons of a row change it, with what is being typed.
    private func change(_ sender: NSButton, _ edit: (inout [Value], Int) -> Void) {
        commitPending()
        guard items.indices.contains(sender.tag) else { return }
        var next = items
        edit(&next, sender.tag)
        apply(next)
    }
    @objc private func toggle(_ sender: NSButton) {
        commitPending()
        guard items.indices.contains(sender.tag) else { return }
        let id = Self.id(items[sender.tag])
        openID = openID == id ? nil : id
        refresh()
    }
    @objc private func add(_ sender: NSButton) {
        commitPending()
        guard let item = field.parameter.newItem(beside: items) else { return }
        openID = Self.id(item)
        apply(items + [item])
    }
    @objc private func moveUp(_ sender: NSButton) { change(sender) { list, at in if at > 0 { list.swapAt(at, at - 1) } } }
    @objc private func moveDown(_ sender: NSButton) { change(sender) { list, at in if at + 1 < list.count { list.swapAt(at, at + 1) } } }
    @objc private func duplicate(_ sender: NSButton) {
        change(sender) { list, at in
            guard let copy = list[at].record?.setting(["id"], .text(ExactString(Parameter.newItemID(beside: list)))) else { return }
            list.insert(.record(copy), at: at + 1)
        }
    }
    @objc private func remove(_ sender: NSButton) { change(sender) { list, at in list.remove(at: at) } }

    override var isChanging: Bool { fields.contains { $0.control.isChanging } }
    override func commitPending() { for field in fields { field.control.commitPending() } }
    override func discard() {
        super.discard()
        sent = []
        for field in fields { field.control.discard() }
    }
    override func uncommittedValue(in responder: NSResponder?) -> Value? {
        guard let openID else { return nil }
        return fields.lazy.compactMap { field in field.control.uncommittedValue(in: responder).flatMap { self.with(openID, field.key, $0) } }.first.map(Value.list)
    }
    override func beginTyping(_ text: String) -> Bool { fields.contains { $0.control.beginTyping(text) } }
}

/// What this window cannot change: shown, muted.
@MainActor
private final class ReadOnlyControl: FieldControl {
    private let valueLabel = makeLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)

    override init(field: InspectorModel.Field) {
        super.init(field: field)
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let label = fieldLabel()
        label.setContentHuggingPriority(.required, for: .horizontal)
        install([horizontal([label, valueLabel])])
    }

    override func update(_ next: InspectorModel.Field, enabled: Bool) {
        super.update(next, enabled: enabled)
        valueLabel.stringValue = next.value.string ?? "—"
    }
}

// MARK: - Helpers

extension NSStackView {
    /// Adds an arranged subview and makes it as wide as the stack: `NSStackView` has no reliable "fill
    /// width" alignment, so rows say it with a constraint.
    func addFilling(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

@MainActor
func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = font
    label.textColor = color
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

@MainActor
func makeCaption(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 11)
    label.textColor = .secondaryLabelColor
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

private extension Value {
    var number: Double? { if case .number(let value) = self { return value }; return nil }
    /// As a field shows it.
    var string: String? {
        switch self {
        case .text(let value): return value.text
        case .number(let value): return NumberText.format(value)
        case .bool(let value): return value ? "true" : "false"
        case .null, .list, .record: return nil
        }
    }
}

private enum NumberText {
    static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 4
        formatter.isLenient = true
        return formatter
    }()

    static func format(_ value: Double) -> String {
        formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = formatter.number(from: trimmed) { return number.doubleValue }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }
}

private enum HexColor {
    static func parse(_ text: String) -> NSColor? {
        var hex = text.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                       green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func format(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
}
