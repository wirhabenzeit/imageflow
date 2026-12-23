import AppKit

/// The sidebar's folding "Book settings" section (the Electron sidebar's `project.settings` PanelSection):
/// the Format selector when the template offers several formats, then the book's document parameters, drawn with the inspector's own parameter controls (`SectionBox`) so both
/// panels show and edit them exactly alike, and committed through the inspector's edit path so each change is
/// one undoable step; then one row per document editor of the template, which opens it in the live editor.
///
/// The section shows only the document-scope sections of the inspector state the app already queries for the
/// selected sheet; a book setting never depends on which sheet is selected. The fold state persists across
/// launches and starts folded, as Electron's `useSectionOpen('project.settings', false)` does.
@MainActor
final class BookSettingsSection: NSView {
    /// Called with (key, value, what the control showed) when the user commits one book setting.
    var onChangeParameter: ((String, ParameterValue, ControlBasis?) -> Void)?
    /// Called with the format's ID when the user chooses another print format.
    var onChangeFormat: ((String) -> Void)?
    /// Called when a document editor's row is clicked.
    var onOpenEditor: ((DocumentEditorEntry) -> Void)?
    /// Called when the section folds or unfolds.
    var onToggle: ((Bool) -> Void)?

    static let foldPreference = "sidebar.bookSettingsOpen"
    /// How tall the open settings may become before they scroll, like Electron's default settings height.
    private static let maximumBodyHeight: CGFloat = 260

    private let foldButton = NSButton()
    private let scrollView = NSScrollView()
    private let documentView = FlippedView()
    /// The Format selector and the document sections, one under the other.
    private let bodyStack = NSStackView()
    private let sectionsStack = NSStackView()
    private let formatStack = NSStackView()
    private let editorsStack = NSStackView()
    private var editors: [DocumentEditorEntry] = []
    private let formatLabel = NSTextField(labelWithString: "Format")
    private let formatPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private var formats: FormatChoices?
    private var bodyHeightConstraint: NSLayoutConstraint!
    private var sectionBoxes: [SectionBox] = []

    /// The book setting being typed into, with the text not committed yet.
    func uncommittedEdit(in responder: NSResponder?) -> (field: ParameterField, value: ParameterValue)? {
        sectionBoxes.lazy.compactMap { $0.uncommitted(in: responder) }.first
    }
    func commitPending() { for box in sectionBoxes { box.commitPending() } }
    /// Types into the setting with that key without committing it (for UI checks).
    func beginTyping(key: String, text: String) -> Bool { sectionBoxes.lazy.compactMap { $0.control(forKey: key) }.first?.beginTyping(text) ?? false }
    private(set) var state: InspectorState?
    private(set) var basis: ControlBasis?
    private var schema: Schema?
    private(set) var isOpen = PanelPreferences.flag(BookSettingsSection.foldPreference)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Public API

    /// Applies an inspector state: document sections rebuild when their schema changed, values and `when`
    /// visibility refresh in place otherwise, so the fold state and any text being typed survive.
    func apply(_ next: InspectorState, revision: String? = nil) {
        let nextSchema = Schema(next)
        state = next
        basis = next.basis(revision)
        applyFormats(next.formats, enabled: !next.readOnly)
        applyEditors(next.documentEditors ?? [], enabled: !next.readOnly)
        if nextSchema != schema {
            rebuild(for: next)
            schema = nextSchema
        }
        refresh()
        updateBodyHeight()
    }

    /// Pushes the values the book still has back into the controls — a commit that was refused must not keep
    /// showing the value nothing took.
    func revert() {
        if let state { apply(state, revision: basis?.revision) }
    }
    /// As `revert`, also where something else is being entered.
    func revert(_ id: String) {
        for box in sectionBoxes { box.discard(id) }
        revert()
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        PanelPreferences.setFlag(Self.foldPreference, open)
        updateFoldState()
        onToggle?(open)
    }

    /// Whether the section currently shows the field named `key`.
    func showsField(_ key: String) -> Bool {
        visibleFields.contains { $0.key == key }
    }

    /// The keys of the fields currently shown, in order (for UI checks).
    var visibleFields: [ParameterField] {
        guard let state else { return [] }
        let values = state.conditionValues(scope: "document")
        return documentSections(state).flatMap { section in
            matchesCondition(section.when, values: values)
                ? section.fields.filter { matchesCondition($0.when, values: values) } : []
        }
    }

    // MARK: - Setup

    private func configure() {
        foldButton.translatesAutoresizingMaskIntoConstraints = false
        foldButton.isBordered = false
        foldButton.bezelStyle = .regularSquare
        foldButton.setButtonType(.momentaryChange)
        foldButton.font = .systemFont(ofSize: 12, weight: .semibold)
        foldButton.title = "Book settings"
        foldButton.contentTintColor = .labelColor
        foldButton.target = self
        foldButton.action = #selector(toggle(_:))
        foldButton.setAccessibilityLabel("Book settings")
        foldButton.setAccessibilityHelp("Show or hide the book's settings.")
        addSubview(foldButton)

        for stack in [bodyStack, sectionsStack, formatStack, editorsStack] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 16
        }
        formatStack.spacing = 4
        editorsStack.spacing = 6
        editorsStack.isHidden = true
        formatLabel.font = .systemFont(ofSize: 12)
        formatLabel.textColor = .labelColor
        formatPopUp.target = self
        formatPopUp.action = #selector(formatChosen(_:))
        formatPopUp.setAccessibilityLabel("Format")
        formatStack.addArrangedSubview(formatLabel)
        formatStack.addArrangedSubview(formatPopUp)
        formatPopUp.widthAnchor.constraint(equalTo: formatStack.widthAnchor).isActive = true
        formatStack.isHidden = true
        bodyStack.addArrangedSubview(formatStack)
        bodyStack.addArrangedSubview(sectionsStack)
        bodyStack.addArrangedSubview(editorsStack)
        editorsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        formatStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        sectionsStack.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        documentView.translatesAutoresizingMaskIntoConstraints = false
        documentView.addSubview(bodyStack)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.documentView = documentView
        addSubview(scrollView)

        bodyHeightConstraint = scrollView.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            foldButton.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            foldButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            foldButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            scrollView.topAnchor.constraint(equalTo: foldButton.bottomAnchor, constant: 2),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            bodyHeightConstraint,

            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),

            bodyStack.topAnchor.constraint(equalTo: documentView.topAnchor, constant: 4),
            bodyStack.leadingAnchor.constraint(equalTo: documentView.leadingAnchor, constant: 10),
            bodyStack.trailingAnchor.constraint(equalTo: documentView.trailingAnchor, constant: -10),
            bodyStack.bottomAnchor.constraint(equalTo: documentView.bottomAnchor, constant: -8),
        ])
        updateFoldState()
    }

    // MARK: - Building

    private func documentSections(_ state: InspectorState) -> [ParameterSection] {
        state.sections.filter { $0.scope == "document" }
    }

    private func rebuild(for next: InspectorState) {
        let offset = scrollView.contentView.bounds.origin.y
        for view in sectionsStack.arrangedSubviews {
            sectionsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        sectionBoxes = documentSections(next).map { section in
            let box = SectionBox(section: section)
            for control in box.controls {
                control.onCommit = { [weak self, weak control] value in
                    guard let self, let control else { return }
                    self.onChangeParameter?(control.field.key, value, control.basis)
                }
            }
            sectionsStack.addArrangedSubview(box.stack)
            box.stack.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
            return box
        }
        layoutSubtreeIfNeeded()
        let maximum = max(0, documentView.frame.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, offset), maximum)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Pushes the current state's values, enabled state and `when` visibility into the existing controls.
    private func refresh() {
        guard let state else { return }
        let enabled = !state.readOnly
        let values = state.conditionValues(scope: "document")
        var anyVisibleField = false
        for (box, section) in zip(sectionBoxes, documentSections(state)) {
            let sectionShown = matchesCondition(section.when, values: values)
            var anyShown = false
            for (control, field) in zip(box.controls, section.fields) {
                let shown = sectionShown && matchesCondition(field.when, values: values)
                control.stack.isHidden = !shown
                control.show(field, enabled: enabled, basis: basis)
                anyShown = anyShown || shown
            }
            box.stack.isHidden = !anyShown
            anyVisibleField = anyVisibleField || anyShown
        }
        // A template without document settings keeps the section's header, with nothing below it.
        sectionsStack.isHidden = !anyVisibleField
        bodyStack.isHidden = formatStack.isHidden && sectionsStack.isHidden && editorsStack.isHidden
    }

    /// The Format selector: the template's formats, hidden when it has one fixed format. A saved format the
    /// template no longer declares shows disabled with a note, as Electron's select does.
    private func applyFormats(_ next: FormatChoices?, enabled: Bool) {
        if next != formats {
            formats = next
            formatPopUp.removeAllItems()
            if let next {
                if let missing = next.missing {
                    formatPopUp.addItem(withTitle: missing + " (not in the template)")
                    formatPopUp.lastItem?.isEnabled = false
                    formatPopUp.lastItem?.representedObject = missing
                }
                for option in next.options {
                    formatPopUp.addItem(withTitle: option.label)
                    formatPopUp.lastItem?.representedObject = option.id
                }
            }
        }
        formatStack.isHidden = next == nil
        formatPopUp.isEnabled = enabled
        if let next {
            let index = formatPopUp.itemArray.firstIndex { $0.representedObject as? String == next.current }
            if let index { formatPopUp.selectItem(at: index) }
        }
    }

    @objc private func formatChosen(_ sender: NSPopUpButton) {
        guard let formats, let id = sender.selectedItem?.representedObject as? String else { return }
        if id == formats.current {
            return
        }
        onChangeFormat?(id)
    }

    /// The format choices shown now (for UI checks): the IDs and labels, and the ID of the one selected; empty when hidden.
    var formatSummary: (ids: [String], labels: [String], selected: String?)? {
        guard !formatStack.isHidden else { return nil }
        return (formatPopUp.itemArray.map { $0.representedObject as? String ?? "" }, formatPopUp.itemArray.map(\.title), formatPopUp.selectedItem?.representedObject as? String)
    }

    private func applyEditors(_ next: [DocumentEditorEntry], enabled: Bool) {
        if next != editors {
            editors = next
            for view in editorsStack.arrangedSubviews {
                editorsStack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            for editor in next {
                let button = NSButton(title: editor.label, target: self, action: #selector(editorChosen(_:)))
                button.identifier = NSUserInterfaceItemIdentifier(editor.id)
                button.controlSize = .small
                button.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
                button.imagePosition = .imageTrailing
                button.lineBreakMode = .byTruncatingTail
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                button.setAccessibilityLabel("Edit " + editor.label)
                editorsStack.addArrangedSubview(button)
                button.widthAnchor.constraint(equalTo: editorsStack.widthAnchor).isActive = true
            }
        }
        editorsStack.isHidden = next.isEmpty
        for case let button as NSButton in editorsStack.arrangedSubviews { button.isEnabled = enabled }
    }

    @objc private func editorChosen(_ sender: NSButton) {
        guard let editor = editors.first(where: { $0.id == sender.identifier?.rawValue }) else { return }
        onOpenEditor?(editor)
    }

    private func updateBodyHeight() {
        layoutSubtreeIfNeeded()
        let content = bodyStack.isHidden ? 0 : bodyStack.fittingSize.height + 22
        bodyHeightConstraint.constant = isOpen ? min(content, Self.maximumBodyHeight) : 0
    }

    private func updateFoldState() {
        let symbol = NSImage(systemSymbolName: isOpen ? "chevron.down" : "chevron.right",
                             accessibilityDescription: "Book settings")
        symbol?.isTemplate = true
        foldButton.image = symbol
        foldButton.imagePosition = symbol == nil ? .noImage : .imageLeading
        scrollView.isHidden = !isOpen
        updateBodyHeight()
    }

    @objc private func toggle(_ sender: NSButton) {
        setOpen(!isOpen)
    }
}

// MARK: - Schema

/// Everything about a state that decides which controls exist; values and visibility are deliberately absent so
/// they refresh in place, exactly as `ParameterInspectorView`'s schema does.
private struct Schema: Equatable {
    struct Field: Equatable {
        var id: String
        var kind: String
        var options: [String]
        var multiline: Bool
    }

    struct Section: Equatable {
        var title: String?
        var fields: [Field]
    }

    var sections: [Section]

    init(_ state: InspectorState) {
        sections = state.sections.filter { $0.scope == "document" }.map { section in
            Section(title: section.title, fields: section.fields.map { field in
                Field(id: field.id, kind: field.kind,
                      options: (field.options ?? []).map(\.value),
                      multiline: field.multiline ?? false)
            })
        }
    }
}

// MARK: - Helpers

@MainActor
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
