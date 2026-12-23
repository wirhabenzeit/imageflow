import AppKit

/// The parameter inspector (#536): a scrollable native form for the current spread — one labelled picker per
/// layout family axis, then the parameter sections the layout definition exposes, each field rendered as the
/// control its kind calls for.
///
/// `apply(_:)` is cheap to call on every state line. When the schema (spread, family axes, sections, fields)
/// is unchanged it only refreshes control values and `when`-driven visibility in place, so the scroll position
/// and any text being typed survive a revision refresh; only a schema change rebuilds the controls.
@MainActor
final class ParameterInspectorView: NSView {
    /// Called with the chosen option's layout definition when a family axis picker changes.
    var onChooseLayout: ((String) -> Void)?
    /// Called with (key, value, scope, what the control showed) when the user commits a parameter change.
    var onChangeParameter: ((String, ParameterValue, String, ControlBasis?) -> Void)?
    /// Called when the disclosure header folds or unfolds the parameters, for the host to remember.
    var onCollapsedChange: ((Bool) -> Void)?

    private(set) var state = InspectorState.empty
    /// What the form shows now. A control the user is changing keeps the one it had (`FieldControl.basis`).
    private(set) var basis: ControlBasis?

    /// Whether the disclosure header has folded the controls away; the pane then gives the section its
    /// header only (`inspectorHeight`). Like the Layout section's fold, so every section folds alike.
    var collapsed = false {
        didSet {
            guard collapsed != oldValue else { return }
            updateFoldChrome()
            invalidateInspectorLayout()
        }
    }

    /// Only this spread's fields: document-scope settings live in the sidebar's Book settings section, never here.
    private var spreadSections: [ParameterSection] { spreadOnlySections(state.sections) }

    /// Keys of the fields currently shown (their section and their own `when` clause both pass), in order.
    var visibleFieldKeys: [String] {
        spreadSections
            .filter { matchesCondition($0.when, values: state.conditionValues(scope: $0.scope)) }
            .flatMap { $0.fields.filter { matchesCondition($0.when, values: state.conditionValues(scope: $0.scope)) }.map(\.key) }
    }

    /// How many family axis pickers are shown.
    var familyChoiceCount: Int { familyRows.count }

    /// The header alone: what the folded section shows, for the pane's sizing.
    var foldedHeaderHeight: CGFloat {
        max(32, ceil(titleRow.fittingSize.height) + 10 + 8 + 1)
    }

    // MARK: Views

    /// The fold's disclosure triangle, and the title row that carries it.
    private let disclosure = NSButton(title: "", target: nil, action: nil)
    private let titleRow = NSStackView()
    private let titleLabel = makeLabel("Parameters", font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), color: .labelColor)
    private let subtitleLabel = makeLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    /// The subtitle in its own row, indented past the triangle to line up under the title.
    private let subtitleRow = NSStackView()
    private let headerStack = NSStackView()
    private let scrollView = InspectorSectionScrollView()
    private let documentView = FlippedView()
    private let contentStack = NSStackView()
    private let familyStack = NSStackView()
    private let divider = NSBox()
    private let sectionsStack = NSStackView()
    private let emptyLabel = makeLabel("No adjustable parameters", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)

    private var familyRows: [FamilyRow] = []
    private var sectionBoxes: [SectionBox] = []

    /// The field being typed into, with the text not committed yet (see `SectionBox.uncommitted`).
    func uncommittedEdit(in responder: NSResponder?) -> (field: ParameterField, value: ParameterValue)? {
        sectionBoxes.lazy.compactMap { $0.uncommitted(in: responder) }.first
    }

    /// Types `text` into the field of that key without committing it; false when the form has no such field.
    func beginTyping(key: String, text: String) -> Bool {
        sectionBoxes.lazy.compactMap { $0.control(forKey: key) }.first?.beginTyping(text) ?? false
    }
    /// Commits what the fields hold back.
    func commitPending() { for box in sectionBoxes { box.commitPending() } }
    /// Shows what the book has in the field with this id, whatever was entered there.
    func revert(_ id: String) {
        for box in sectionBoxes { box.discard(id) }
        refresh()
    }
    /// Whether the controls stay when this state is shown, and what is being entered in them.
    func keepsControls(for next: InspectorState) -> Bool { Schema(next) == schema }
    private var schema: Schema?
    /// The last natural height measured for a width, so laying out the pane never re-enters Auto Layout or mutates
    /// this view's frame until its state or width changes.
    private var naturalHeightCache: (width: CGFloat, height: CGFloat)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    // MARK: Public API

    /// `revision`: the book `next` is of, where the app edits it.
    func apply(_ next: InspectorState, revision: String? = nil) {
        let nextSchema = Schema(next)
        let previous = state
        state = next
        basis = next.basis(revision)
        let schemaChanged = nextSchema != schema
        if schemaChanged {
            rebuild(for: next, resetScroll: previous.spreadId != next.spreadId)
            schema = nextSchema
        }
        refresh()
        let layoutChanged = schemaChanged || previous.title != next.title || previous.values != next.values
            || previous.documentValues != next.documentValues || previous.readOnly != next.readOnly
        if layoutChanged {
            naturalHeightCache = nil
            invalidateInspectorLayout()
        }
    }

    /// The height of the whole form at `width`, header included, when it is shown at its natural size in the
    /// scrolling inspector. Folded, it is its header alone.
    func naturalHeight(width: CGFloat) -> CGFloat {
        guard !collapsed else { return foldedHeaderHeight }
        if let cached = naturalHeightCache, abs(cached.width - width) < 0.5 { return cached.height }
        let saved = frame
        frame.size.width = max(0, width)
        headerStack.needsLayout = true
        documentView.needsLayout = true
        layoutSubtreeIfNeeded()
        headerStack.layoutSubtreeIfNeeded()
        let titleHeight = titleRow.fittingSize.height
        let subtitleHeight = subtitleRow.isHidden ? 0 : subtitleRow.fittingSize.height + headerStack.spacing
        let header = headerStack.edgeInsets.top + titleHeight + subtitleHeight + headerStack.edgeInsets.bottom
        let content = documentView.frame.height
        frame = saved
        let height = ceil(1 + header + content)
        naturalHeightCache = (width, height)
        return height
    }

    // MARK: Setup

    private func configure() {
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        // The header folds like the Layout section above it: the disclosure triangle and the title on their
        // line, the sheet the settings describe under it, and a hairline separator above.
        disclosure.bezelStyle = .disclosure
        disclosure.setButtonType(.pushOnPushOff)
        disclosure.state = .on
        disclosure.target = self
        disclosure.action = #selector(toggleCollapsed)
        disclosure.setAccessibilityLabel("Show parameters")
        disclosure.translatesAutoresizingMaskIntoConstraints = false
        disclosure.widthAnchor.constraint(equalToConstant: 16).isActive = true
        titleRow.orientation = .horizontal
        titleRow.spacing = 2
        titleRow.alignment = .centerY
        titleRow.addArrangedSubview(disclosure)
        titleRow.addArrangedSubview(titleLabel)
        // The title folds the section too, like a Finder sidebar heading.
        titleLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(toggleCollapsed)))
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isHidden = false
        // The subtitle lines up under the title, past the triangle: a spacer of the triangle's width keeps
        // it there without fighting the stack's own alignment constraints.
        let triangleSpacer = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 1))
        triangleSpacer.translatesAutoresizingMaskIntoConstraints = false
        triangleSpacer.widthAnchor.constraint(equalToConstant: 18).isActive = true
        subtitleRow.addView(triangleSpacer, in: .leading)
        subtitleRow.addView(subtitleLabel, in: .leading)
        subtitleRow.orientation = .horizontal
        subtitleRow.alignment = .top
        subtitleRow.spacing = 0
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2
        headerStack.edgeInsets = NSEdgeInsets(top: 10, left: 8, bottom: 8, right: 14)
        headerStack.addArrangedSubview(titleRow)
        headerStack.addArrangedSubview(subtitleRow)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        // No state yet: the subtitle row stays hidden until a state names the sheet.
        subtitleRow.isHidden = true

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = documentView

        for stack in [contentStack, familyStack, sectionsStack] {
            stack.orientation = .vertical
            stack.alignment = .leading
        }
        contentStack.spacing = 14
        familyStack.spacing = 10
        sectionsStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        divider.boxType = .separator
        emptyLabel.alignment = .center
        emptyLabel.isHidden = true
        for view in [familyStack, divider, sectionsStack, emptyLabel] {
            contentStack.addFilling(view)
        }
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(contentStack)

        addSubview(scrollView)
        addSubview(headerStack)
        addSubview(separator)

        let clip = scrollView.contentView
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerStack.topAnchor.constraint(equalTo: separator.bottomAnchor),
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            documentView.topAnchor.constraint(equalTo: clip.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: clip.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 6),
            contentStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -14),
            contentStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -16),
        ])
    }

    // MARK: - Folding

    @objc private func toggleCollapsed() {
        collapsed.toggle()
        onCollapsedChange?(collapsed)
    }

    /// The fold's chrome: the triangle's state, the controls hidden away, the header kept — the subtitle
    /// hides too, so the folded section shows its title the way Electron's folded PanelSection does.
    private func updateFoldChrome() {
        disclosure.state = collapsed ? .off : .on
        scrollView.isHidden = collapsed
        subtitleRow.isHidden = collapsed || state.title.isEmpty
        needsLayout = true
    }

    // MARK: Building

    /// Tears the controls down and builds them again for a new schema, keeping the scroll offset unless the
    /// spread itself changed.
    private func rebuild(for next: InspectorState, resetScroll: Bool) {
        let offset = scrollView.contentView.bounds.origin.y
        for view in familyStack.arrangedSubviews { familyStack.removeArrangedSubview(view); view.removeFromSuperview() }
        for view in sectionsStack.arrangedSubviews { sectionsStack.removeArrangedSubview(view); view.removeFromSuperview() }

        familyRows = next.familyChoices.map { group in
            let row = FamilyRow(group: group)
            row.onChoose = { [weak self] definition in self?.onChooseLayout?(definition) }
            familyStack.addFilling(row.stack)
            return row
        }
        sectionBoxes = spreadOnlySections(next.sections).map { section in
            let box = SectionBox(section: section)
            for control in box.controls {
                control.onCommit = { [weak self, weak control] value in
                    guard let self, let control else { return }
                    self.onChangeParameter?(control.field.key, value, control.field.scope, control.basis)
                }
            }
            sectionsStack.addFilling(box.stack)
            return box
        }

        layoutSubtreeIfNeeded()
        let maxOffset = max(0, documentView.frame.height - scrollView.contentView.bounds.height)
        let target = resetScroll ? 0 : min(max(0, offset), maxOffset)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Pushes the current state's values, enabled state and `when` visibility into the existing controls.
    private func refresh() {
        let enabled = !state.readOnly
        subtitleLabel.stringValue = state.title
        subtitleRow.isHidden = collapsed || state.title.isEmpty

        for (row, group) in zip(familyRows, state.familyChoices) {
            row.update(group, enabled: enabled)
        }
        var anyVisibleField = false
        for (box, section) in zip(sectionBoxes, spreadOnlySections(state.sections)) {
            let sectionShown = matchesCondition(section.when, values: state.conditionValues(scope: section.scope))
            var anyShown = false
            for (control, field) in zip(box.controls, section.fields) {
                let shown = sectionShown && matchesCondition(field.when, values: state.conditionValues(scope: field.scope))
                control.stack.isHidden = !shown
                control.show(field, enabled: enabled, basis: basis)
                anyShown = anyShown || shown
            }
            box.stack.isHidden = !anyShown
            anyVisibleField = anyVisibleField || anyShown
        }

        let hasFamily = !familyRows.isEmpty
        familyStack.isHidden = !hasFamily
        divider.isHidden = !(hasFamily && anyVisibleField)
        emptyLabel.isHidden = hasFamily || anyVisibleField
    }
}

// MARK: - Schema

/// Drops document-scope fields (and sections that hold only them), keeping this spread's parameters for the
/// inspector's form. The sidebar's Book settings builds its own controls from the same state's document sections.
private func spreadOnlySections(_ sections: [ParameterSection]) -> [ParameterSection] {
    sections.compactMap { section in
        let fields = section.fields.filter { $0.scope == "spread" }
        guard !fields.isEmpty else { return nil }
        return ParameterSection(title: section.title, description: section.description, when: section.when, fields: fields)
    }
}


/// Everything about a state that decides which controls exist; values, `when` clauses, `readOnly` and the
/// title are deliberately absent so they refresh in place.
private struct Schema: Equatable {
    var spreadId: String
    var families: [[String]]
    var sections: [SectionSchema]

    init(_ state: InspectorState) {
        spreadId = state.spreadId
        families = state.familyChoices.map { group in
            [group.family, group.label] + group.options.flatMap { [$0.value, $0.label, $0.definition] }
        }
        sections = spreadOnlySections(state.sections).map(SectionSchema.init)
    }
}

/// What decides which controls a section has (`SectionBox`).
struct SectionSchema: Equatable {
    struct Field: Equatable {
        var id: String
        var label: String
        var description: String?
        var kind: String
        var min: Double?
        var max: Double?
        var step: Double?
        var unit: String?
        var options: [String]
        var multiline: Bool
    }

    var title: String?
    var description: String?
    var fields: [Field]

    init(_ section: ParameterSection) {
        (title, description) = (section.title, section.description)
        fields = section.fields.map { field in
            Field(id: field.id, label: field.label, description: field.description, kind: field.kind,
                  min: field.min, max: field.max, step: field.step, unit: field.unit,
                  options: (field.options ?? []).flatMap { [$0.value, $0.label] },
                  multiline: field.multiline ?? false)
        }
    }
}

// MARK: - Helpers

private extension NSStackView {
    /// Adds an arranged subview and makes it as wide as the stack: `NSStackView` has no reliable "fill
    /// width" alignment, so rows say it with a constraint.
    func addFilling(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = font
    label.textColor = color
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

@MainActor
private func makeCaption(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 11)
    label.textColor = .secondaryLabelColor
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

private extension ParameterValue {
    var boolean: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        default: return nil
        }
    }

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var text: String? {
        switch self {
        case .string(let value): return value
        case .number(let value): return NumberText.format(value)
        case .bool(let value): return value ? "true" : "false"
        case .null: return nil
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

// MARK: - Family rows

/// One layout family axis: a label above a segmented control (up to four options) or a pop-up.
@MainActor
private final class FamilyRow: NSObject {
    let stack = NSStackView()
    var onChoose: ((String) -> Void)?
    private var group: FamilyChoiceGroup
    private let segmented: NSSegmentedControl?
    private let popUp: NSPopUpButton?

    init(group: FamilyChoiceGroup) {
        self.group = group
        let labels = group.options.map(\.label)
        if group.options.count <= 4 {
            segmented = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
            popUp = nil
        } else {
            segmented = nil
            popUp = NSPopUpButton(frame: .zero, pullsDown: false)
            popUp?.addItems(withTitles: labels)
        }
        super.init()

        let control: NSControl = segmented ?? popUp!
        control.target = self
        control.action = #selector(changed(_:))
        control.controlSize = .regular
        segmented?.segmentDistribution = .fillEqually
        let label = makeLabel(group.label, font: .systemFont(ofSize: 12), color: .labelColor)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.addFilling(label)
        stack.addFilling(control)
    }

    func update(_ next: FamilyChoiceGroup, enabled: Bool) {
        group = next
        let index = next.options.firstIndex { $0.value == next.current }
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
        let index = segmented?.selectedSegment ?? popUp?.indexOfSelectedItem ?? -1
        guard group.options.indices.contains(index) else { return }
        let option = group.options[index]
        guard option.value != group.current else { return }
        onChoose?(option.definition)
    }
}

// MARK: - Sections

/// One titled section of parameter fields. Shared with the sidebar's Book settings section, which builds its
/// controls the same way from the document-scope sections of the same inspector state.
@MainActor
final class SectionBox {
    let stack = NSStackView()
    let controls: [FieldControl]

    init(section: ParameterSection) {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        if let title = section.title, !title.isEmpty {
            stack.addFilling(makeLabel(title, font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor))
        }
        if let description = section.description, !description.isEmpty {
            stack.addFilling(makeCaption(description))
        }
        controls = section.fields.map { makeFieldControl($0) }
        for control in controls { stack.addFilling(control.stack) }
    }

    /// The field whose editor is `responder` and holds text that is not committed, with that text.
    func uncommitted(in responder: NSResponder?) -> (field: ParameterField, value: ParameterValue)? {
        for control in controls {
            if let value = control.uncommittedValue(in: responder) { return (control.field, value) }
        }
        return nil
    }

    func control(forKey key: String) -> FieldControl? { controls.first { $0.field.key == key } }
    func commitPending() { for control in controls { control.commitPending() } }
    func discard(_ id: String) { for control in controls where control.field.id == id { control.discard() } }
}

// MARK: - Field controls

@MainActor
private func makeFieldControl(_ field: ParameterField) -> FieldControl {
    switch field.kind {
    case "boolean": return BooleanControl(field: field)
    case "enum": return EnumControl(field: field)
    case "number": return NumberControl(field: field)
    case "string": return StringControl(field: field)
    case "color": return ColorControl(field: field)
    default: return ReadOnlyControl(field: field)
    }
}

/// A field's row: a vertical stack of its control and an optional caption, plus the commit hook the
/// inspector wires to `onChangeParameter`. Shared with the sidebar's Book settings section.
@MainActor
class FieldControl: NSObject {
    private(set) var field: ParameterField
    /// What the control showed when the change that is under way began, or shows now.
    private(set) var basis: ControlBasis?
    let stack = NSStackView()
    var onCommit: ((ParameterValue) -> Void)?

    init(field: ParameterField) {
        self.field = field
        super.init()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
    }

    /// Adds the control rows and the description caption; subclasses call this once from their initialiser.
    final func install(_ rows: [NSView]) {
        for row in rows { stack.addFilling(row) }
        if let description = field.description, !description.isEmpty {
            stack.addFilling(makeCaption(description))
        }
    }

    final func fieldLabel() -> NSTextField {
        makeLabel(field.label, font: .systemFont(ofSize: 12), color: .labelColor)
    }

    final func horizontal(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    /// Refreshes the control, and with it what the user's next change is of.
    final func show(_ next: ParameterField, enabled: Bool, basis: ControlBasis?) {
        if !isChanging { self.basis = basis }
        update(next, enabled: enabled)
    }

    /// The user has begun to change the value and it is not committed: it stays on show, whatever the book gets meanwhile.
    var isChanging: Bool { false }
    /// Commits at once what `uncommittedValue` holds back.
    func commitPending() {}
    /// Forgets what was entered and not committed.
    func discard() {}

    /// Refreshes the control from the latest field and enabled state.
    func update(_ next: ParameterField, enabled: Bool) {
        field = next
    }

    final func commit(_ value: ParameterValue) {
        onCommit?(value)
    }

    /// What was entered into this field and not committed yet: text in the field's editor (`responder`), or a colour
    /// picked and waiting for its pause; nil for a field with none, or none that differs from what the book holds.
    func uncommittedValue(in responder: NSResponder?) -> ParameterValue? { nil }

    /// Starts typing `text` into the field without committing it (the checks' stand-in for a user who is mid-edit).
    func beginTyping(_ text: String) -> Bool { false }
}

@MainActor
private final class BooleanControl: FieldControl {
    private let toggle = NSSwitch()

    override init(field: ParameterField) {
        super.init(field: field)
        toggle.target = self
        toggle.action = #selector(changed(_:))
        toggle.controlSize = .small
        let label = fieldLabel()
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        install([horizontal([label, toggle])])
    }

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        toggle.state = (next.value.boolean ?? false) ? .on : .off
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

    override init(field: ParameterField) {
        let options = field.options ?? []
        let labels = options.map(\.label)
        if options.count <= 3 && labels.allSatisfy({ $0.count <= 12 }) {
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

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        let current = next.value.text
        let index = (next.options ?? []).firstIndex { $0.value == current }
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
        let options = field.options ?? []
        let index = segmented?.selectedSegment ?? popUp?.indexOfSelectedItem ?? -1
        guard options.indices.contains(index) else { return }
        guard options[index].value != field.value.text else { return }
        commit(.string(options[index].value))
    }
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

    override init(field: ParameterField) {
        if let min = field.min, let max = field.max, max > min {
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
        if let unit = field.unit, !unit.isEmpty {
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

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        let value = next.value.number ?? next.defaultValue?.number ?? next.min ?? 0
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
        dragging = false
        textField.abortEditing()
    }

    /// Clamps to the declared range and snaps to the step (relative to the minimum), trimming float noise.
    private func normalized(_ raw: Double) -> Double {
        var value = raw
        if let step = field.step, step > 0 {
            let base = field.min ?? 0
            value = base + ((value - base) / step).rounded() * step
        }
        if let min = field.min { value = Swift.max(value, min) }
        if let max = field.max { value = Swift.min(value, max) }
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

    override func uncommittedValue(in responder: NSResponder?) -> ParameterValue? {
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
}

/// A string: committed on Return or when editing ends, and only when the text actually changed. A multiline
/// field wraps, and Option-Return inserts a line break.
@MainActor
private final class StringControl: FieldControl, NSTextFieldDelegate {
    private let textField = NSTextField()
    private var committed = ""
    private var shownText = ""

    override init(field: ParameterField) {
        super.init(field: field)
        let multiline = field.multiline ?? false
        textField.delegate = self
        textField.target = self
        textField.action = #selector(committedText(_:))
        textField.cell?.sendsActionOnEndEditing = true
        textField.placeholderString = nil
        if multiline {
            textField.usesSingleLineMode = false
            textField.cell?.wraps = true
            textField.cell?.isScrollable = false
            textField.lineBreakMode = .byWordWrapping
            textField.translatesAutoresizingMaskIntoConstraints = false
            textField.heightAnchor.constraint(greaterThanOrEqualToConstant: 54).isActive = true
        }
        install([fieldLabel(), textField])
    }

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        let value = next.value.text ?? ""
        committed = value
        if !isChanging {
            shownText = value
            if textField.stringValue != value { textField.stringValue = value }
        }
        textField.isEnabled = enabled
    }

    override var isChanging: Bool { textField.currentEditor().map { $0.string != shownText } ?? false }
    override func commitPending() { if isChanging { committedText(textField) } }
    override func discard() { textField.abortEditing() }

    @objc private func committedText(_ sender: NSTextField) {
        let value = sender.stringValue
        shownText = value
        guard value != committed else { return }
        committed = value
        commit(.string(value))
    }

    override func uncommittedValue(in responder: NSResponder?) -> ParameterValue? {
        guard let editor = responder as? NSTextView, editor.delegate === textField, editor.string != committed else { return nil }
        return .string(editor.string)
    }

    override func beginTyping(_ text: String) -> Bool {
        guard let window = textField.window, window.makeFirstResponder(textField),
              let editor = textField.currentEditor() else { return false }
        editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
        editor.insertText(text)
        return true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard field.multiline == true, commandSelector == #selector(NSResponder.insertNewline(_:)),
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

    override init(field: ParameterField) {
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

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        well.isEnabled = enabled
        guard pending == nil else { return }
        let hex = next.value.text ?? ""
        committed = hex
        if HexColor.format(well.color) != hex.lowercased() || hex.isEmpty {
            well.color = HexColor.parse(hex) ?? .black
        }
    }

    override func uncommittedValue(in responder: NSResponder?) -> ParameterValue? {
        guard pending != nil else { return nil }
        let hex = HexColor.format(well.color)
        return hex == committed.lowercased() ? nil : .string(hex)
    }

    override var isChanging: Bool { pending != nil }

    override func commitPending() {
        guard pending != nil else { return }
        discard()
        let hex = HexColor.format(well.color)
        guard hex != committed.lowercased() else { return }
        committed = hex
        commit(.string(hex))
    }

    override func discard() {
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

/// File and unsupported fields: shown, muted, never editable.
@MainActor
private final class ReadOnlyControl: FieldControl {
    private let valueLabel = makeLabel("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)

    override init(field: ParameterField) {
        super.init(field: field)
        valueLabel.lineBreakMode = .byTruncatingMiddle
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let label = fieldLabel()
        label.setContentHuggingPriority(.required, for: .horizontal)
        install([horizontal([label, valueLabel])])
    }

    override func update(_ next: ParameterField, enabled: Bool) {
        super.update(next, enabled: enabled)
        valueLabel.stringValue = next.value.text ?? "—"
    }
}
