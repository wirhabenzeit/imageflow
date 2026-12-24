import AppKit
import ImageFlowBookCore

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
    /// Called with (parameter, value, what the control showed) when the user commits a change.
    var onChangeParameter: ((ParameterAddress, Value, ControlBasis?) -> Void)?
    /// Asks the user for a file of one of these types and puts it into the book; gives its ID.
    var onChooseFile: SettingsBox.FileChooser?
    /// Called when the disclosure header folds or unfolds the parameters, for the host to remember.
    var onCollapsedChange: ((Bool) -> Void)?

    private(set) var state = InspectorForm.empty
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

    /// The settings that show now, in order: only the sheet's, as those of the book are in the sidebar.
    var visibleFields: [InspectorModel.Field] { settings?.visibleFields ?? [] }
    var visibleFieldKeys: [String] { visibleFields.map(\.target.key.text) }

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

    private let noticeLabel = makeCaption("")

    private var familyRows: [FamilyRow] = []
    private var settings: SettingsBox?

    /// The field being typed into, with the text not committed yet (see `SettingsBox.uncommitted`).
    func uncommittedEdit(in responder: NSResponder?) -> (field: InspectorModel.Field, value: Value)? { settings?.uncommitted(in: responder) }

    /// Types `text` into the field of that key without committing it; false when the form has no such field.
    func beginTyping(key: String, text: String) -> Bool {
        settings?.control(forKey: key)?.beginTyping(text) ?? false
    }
    /// Commits what the fields hold back.
    func commitPending() { settings?.commitPending() }
    /// Shows what the book has in the field with this path, whatever was entered there.
    func revert(_ path: String) {
        settings?.discard(path)
        refresh()
    }
    /// Whether the controls stay when this state is shown, and what is being entered in them.
    func keepsControls(for next: InspectorForm) -> Bool { Schema(next) == schema }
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
    func apply(_ next: InspectorForm, revision: String? = nil) {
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
        if previous != next { resized() }
    }
    private func resized() {
        naturalHeightCache = nil
        invalidateInspectorLayout()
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
        noticeLabel.isHidden = true
        for view in [noticeLabel, familyStack, divider, sectionsStack, emptyLabel] {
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

    /// Whether there is nothing to set: where the book itself says so, the section is then left out, as the Electron app does.
    var isEmpty: Bool { state.listsTexts && state.axes.isEmpty && visibleFields.isEmpty && state.notice == nil }

    // MARK: Building

    /// Tears the controls down and builds them again for a new schema, keeping the scroll offset unless the
    /// spread itself changed.
    private func rebuild(for next: InspectorForm, resetScroll: Bool) {
        let offset = scrollView.contentView.bounds.origin.y
        for view in familyStack.arrangedSubviews { familyStack.removeArrangedSubview(view); view.removeFromSuperview() }
        for view in sectionsStack.arrangedSubviews { sectionsStack.removeArrangedSubview(view); view.removeFromSuperview() }

        familyRows = next.axes.map { axis in
            let row = FamilyRow(axis)
            row.onChoose = { [weak self] definition in self?.onChooseLayout?(definition) }
            familyStack.addFilling(row.stack)
            return row
        }
        let box = SettingsBox(next.sheet.items, showsFilesOnly: next.files == nil)
        box.onCommit = { [weak self] control, value in self?.onChangeParameter?(control.field.target, value, control.basis) }
        box.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
        box.onResize = { [weak self] in self?.resized() }
        sectionsStack.addFilling(box.stack)
        settings = box

        layoutSubtreeIfNeeded()
        let maxOffset = max(0, documentView.frame.height - scrollView.contentView.bounds.height)
        let target = resetScroll ? 0 : min(max(0, offset), maxOffset)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Pushes the current state's values, enabled state and `when` visibility into the existing controls.
    private func refresh() {
        let enabled = !state.readOnly && !state.isHeld
        subtitleLabel.stringValue = state.title
        subtitleRow.isHidden = collapsed || state.title.isEmpty

        for (row, axis) in zip(familyRows, state.axes) { row.update(axis, enabled: enabled) }
        let anyVisibleField = settings?.show(state.sheet, files: state.files, enabled: enabled, basis: basis) ?? false
        noticeLabel.stringValue = state.notice ?? ""
        noticeLabel.isHidden = state.notice == nil

        let hasFamily = !familyRows.isEmpty
        familyStack.isHidden = !hasFamily
        divider.isHidden = !(hasFamily && anyVisibleField)
        emptyLabel.isHidden = hasFamily || anyVisibleField || state.notice != nil
    }
}

// MARK: - Schema

/// Everything about a form that decides which controls exist; values, conditions, `readOnly` and the title are deliberately absent so they refresh in place.
private struct Schema: Equatable {
    let place: [String?]
    let axes: [[String]]
    let settings: [SettingsBox.Plan]

    init(_ form: InspectorForm) {
        place = [form.spreadId, form.page]
        axes = form.axes.map { [$0.tag, $0.label] + $0.options.flatMap { [$0.value, $0.label, $0.layout] } }
        settings = form.sheet.items.map(SettingsBox.Plan.init)
    }
}

// MARK: - Helpers

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Family rows

/// One layout family axis: a label above a segmented control (up to four options) or a pop-up.
@MainActor
private final class FamilyRow: NSObject {
    let stack = NSStackView()
    var onChoose: ((String) -> Void)?
    private var axis: InspectorModel.Family.Axis
    private let segmented: NSSegmentedControl?
    private let popUp: NSPopUpButton?

    init(_ axis: InspectorModel.Family.Axis) {
        self.axis = axis
        let labels = axis.options.map(\.label)
        if axis.options.count <= 4 {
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
        let label = makeLabel(axis.label, font: .systemFont(ofSize: 12), color: .labelColor)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.addFilling(label)
        stack.addFilling(control)
    }

    func update(_ next: InspectorModel.Family.Axis, enabled: Bool) {
        axis = next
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
        guard axis.options.indices.contains(index) else { return }
        let option = axis.options[index]
        guard option.value != axis.current else { return }
        onChoose?(option.layout)
    }
}
