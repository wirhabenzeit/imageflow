import AppKit

/// The native Inspector's "Selected photo" section, shown in place of the layout picker, contents and spread
/// settings while a photo's crop editor is open on the canvas — as Electron's selection editor replaces the page
/// inspector. Its contents are the photo in the box (thumbnail, name and Replace…), the photo's caption button
/// (which opens the page's own on-canvas caption editor so there is one caption path), the box's own parameter
/// controls (`SectionBox` / `ParameterInspectorView`) and the marked fields attached to the box node. Changes go
/// through `onChangeParameter` with the shared edit path; replacing the photo and opening the caption use their own
/// callbacks. The controller hides the section when the crop editor closes.
@MainActor
final class SelectedPhotoView: NSView, NSMenuDelegate {
    /// Called with (edit path, value, what the control showed) when a box or attached field commits.
    var onChangeParameter: ((String, ParameterValue, ControlBasis?) -> Void)?
    /// Called with another photo's ID when Replace Photo… is chosen.
    var onReplacePhoto: ((String) -> Void)?
    /// Called when the Caption button asks the embedded page to open its on-canvas caption editor.
    var onOpenCaption: (() -> Void)?
    /// The photos Replace Photo… offers: (ID, title, readable). The current photo is left out by the picker.
    var photoChoices: (() -> [(id: String, title: String, enabled: Bool)])?
    /// The local thumbnail file of a placed photo, or nil.
    var thumbnailPath: ((String) -> String?)?

    private(set) var state: SelectedPhotoState?
    private(set) var basis: ControlBasis?
    /// The fields currently shown (sections and fields whose `when` clauses pass), in order.
    var visibleFields: [ParameterField] { sectionBoxes.flatMap { $0.controls.map(\.field) } }

    var visibleFieldKeys: [String] { visibleFields.map(\.key) }
    var boxFieldKeys: [String] { visibleFields.filter { $0.scope == "box" }.map(\.key) }
    var attachedFieldKeys: [String] { visibleFields.filter { $0.scope == "attached" }.map(\.key) }
    var photoNameText: String { nameLabel.stringValue }
    var replaceTitleText: String { replacePopUp.itemTitle(at: 0) }
    /// How many the menu offers once it is open.
    var photoChoicesCount: Int { choices().count }
    var captionButtonTitle: String? { captionStack.isHidden || captionButton.isHidden ? nil : captionButton.title }
    var captionButtonVisible: Bool { !captionStack.isHidden && !captionButton.isHidden }

    private let contentStack = NSStackView()
    private let headerStack = NSStackView()
    private let titleLabel = SelectedPhotoView.makeLabel("Selected photo", font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), color: .labelColor)
    private let subtitleLabel = SelectedPhotoView.makeLabel("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private let separator = NSBox()
    private let loadingLabel = SelectedPhotoView.makeLabel("Loading…", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)

    private let photoStack = NSStackView()
    private let photoRow = NSStackView()
    private let thumbnail = NSImageView()
    private let nameLabel = SelectedPhotoView.makeLabel("No photo", font: .systemFont(ofSize: 12, weight: .medium), color: .labelColor)
    private let replacePopUp = NSPopUpButton(frame: .zero, pullsDown: false)

    private let captionStack = NSStackView()
    private let captionHeading = SelectedPhotoView.makeLabel("Caption", font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
    private let captionButton = NSButton(frame: .zero)

    private let boxHeading = SelectedPhotoView.makeLabel("Box settings", font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
    private let boxStack = NSStackView()
    private let attachedHeading = SelectedPhotoView.makeLabel("Attached fields", font: .systemFont(ofSize: 11, weight: .semibold), color: .secondaryLabelColor)
    private let attachedStack = NSStackView()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    // MARK: - Public API

    /// Shows `next`, or the loading placeholder when nil (a crop editor opened and its state query is in flight).
    func apply(_ next: SelectedPhotoState?, revision: String? = nil) {
        state = next
        basis = next?.basis(revision)
        if let next {
            loadingLabel.isHidden = true
            subtitleLabel.stringValue = next.label
            subtitleLabel.isHidden = next.label.isEmpty
            updatePhoto(next)
            updateCaption(next)
            showSections(next)
        } else {
            loadingLabel.isHidden = false
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
            (sectionBoxes, schema) = ([], [])
            clear(boxStack)
            clear(attachedStack)
            photoStack.isHidden = true
            captionStack.isHidden = true
            boxHeading.isHidden = true
            boxStack.isHidden = true
            attachedHeading.isHidden = true
            attachedStack.isHidden = true
        }
        reloadPhotoChoices()
        needsLayout = true
        invalidateInspectorLayout()
    }

    private func choices() -> [(id: String, title: String, enabled: Bool)] {
        let current = state?.photo?.id
        return (photoChoices?() ?? []).filter { $0.id != current }
    }

    /// The book's assets changed or the selected photo did. The menu lists every photo of the book, so its items are made only when it opens.
    func reloadPhotoChoices() {
        // One that is open keeps what it shows.
        guard !choicesAreOpen else { return }
        let hasPhoto = state?.photo != nil
        replacePopUp.removeAllItems()
        replacePopUp.addItem(withTitle: hasPhoto ? "Replace Photo…" : "Choose Photo…")
        replacePopUp.selectItem(at: 0)
        // The view shows no photo while none is selected.
        replacePopUp.isEnabled = state != nil && choices().contains { $0.enabled }
        replacePopUp.toolTip = hasPhoto ? "Replace the photo in this box" : "Choose a photo for this box"
    }
    private var choicesAreOpen = false

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !choicesAreOpen, let title = menu.items.first else { return }
        // To the menu itself: `NSPopUpButton.addItem` looks through all the others for one of the same title, and takes that away.
        menu.items = [title] + choices().map { choice in
            let item = NSMenuItem(title: choice.title, action: title.action, keyEquivalent: "")
            item.target = title.target
            item.representedObject = choice.id
            item.isEnabled = choice.enabled
            return item
        }
    }
    func menuWillOpen(_ menu: NSMenu) { choicesAreOpen = true }
    func menuDidClose(_ menu: NSMenu) { choicesAreOpen = false }

    /// The height the whole section needs at `width`, header included.
    func naturalHeight(width: CGFloat) -> CGFloat {
        let saved = frame
        frame = NSRect(x: saved.minX, y: saved.minY, width: max(0, width), height: max(saved.height, 1))
        contentStack.needsLayout = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        contentStack.layoutSubtreeIfNeeded()
        let height = contentStack.frame.height
        frame = saved
        return max(1, ceil(height) + 10 + 14)
    }

    // MARK: - Setup

    private func configure() {
        setAccessibilityLabel("Selected photo")
        titleLabel.setAccessibilityLabel("Selected photo")
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2
        headerStack.addFillingView(titleLabel)
        headerStack.addFillingView(subtitleLabel)

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        // Photo row: thumbnail, name, then the Replace Photo… picker beneath them.
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            thumbnail.widthAnchor.constraint(equalToConstant: 54),
            thumbnail.heightAnchor.constraint(equalToConstant: 42),
        ])
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.imageAlignment = .alignCenter
        thumbnail.wantsLayer = true
        thumbnail.layer?.cornerRadius = 4
        thumbnail.layer?.cornerCurve = .continuous
        thumbnail.layer?.masksToBounds = true
        thumbnail.setAccessibilityLabel("Photo thumbnail")
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        photoRow.orientation = .horizontal
        photoRow.alignment = .centerY
        photoRow.spacing = 10
        photoRow.addArrangedSubview(thumbnail)
        photoRow.addArrangedSubview(nameLabel)

        replacePopUp.target = self
        replacePopUp.action = #selector(replaceChosen(_:))
        replacePopUp.menu?.delegate = self
        replacePopUp.controlSize = .small
        replacePopUp.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        replacePopUp.setContentHuggingPriority(.defaultLow, for: .horizontal)
        photoStack.orientation = .vertical
        photoStack.alignment = .leading
        photoStack.spacing = 6
        photoStack.addFillingView(photoRow)
        photoStack.addFillingView(replacePopUp)

        // Caption: the button opens the embedded page's on-canvas caption editor (setCaptionRequest).
        captionButton.bezelStyle = .rounded
        captionButton.controlSize = .small
        captionButton.setButtonType(.momentaryPushIn)
        captionButton.alignment = .left
        captionButton.lineBreakMode = .byTruncatingTail
        captionButton.target = self
        captionButton.action = #selector(captionClicked(_:))
        captionButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        captionButton.setAccessibilityLabel("Edit caption")
        captionStack.orientation = .vertical
        captionStack.alignment = .leading
        captionStack.spacing = 4
        captionStack.addArrangedSubview(captionHeading)
        captionStack.addFillingView(captionButton)

        for stack in [boxStack, attachedStack] {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
        }

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 12
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        for view in [headerStack, separator, loadingLabel, photoStack, captionStack, boxHeading, boxStack, attachedHeading, attachedStack] as [NSView] {
            contentStack.addFillingView(view)
        }
        contentStack.setCustomSpacing(0, after: headerStack)
        contentStack.setCustomSpacing(12, after: separator)

        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            separator.heightAnchor.constraint(equalToConstant: 1),
        ])
        updateThumbnailBackground()
        apply(nil)
    }

    // MARK: - Contents

    private func updatePhoto(_ state: SelectedPhotoState) {
        photoStack.isHidden = false
        nameLabel.stringValue = state.photo?.name ?? "No photo"
        if let id = state.photo?.id, let path = thumbnailPath?(id), let image = NSImage(contentsOfFile: path) {
            thumbnail.image = image
            thumbnail.contentTintColor = nil
        } else {
            let symbol = NSImage(systemSymbolName: "photo", accessibilityDescription: "Photo")
            let configuration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.tertiaryLabelColor]))
            thumbnail.image = symbol?.withSymbolConfiguration(configuration)
            thumbnail.contentTintColor = .tertiaryLabelColor
        }
    }

    private func updateCaption(_ state: SelectedPhotoState) {
        guard let caption = state.caption else {
            captionStack.isHidden = true
            return
        }
        captionStack.isHidden = false
        captionButton.title = caption.text.isEmpty ? "Add caption…" : caption.text
        captionButton.toolTip = caption.printed ? "Edit caption" : "Edit caption (this layout doesn’t print captions)"
        captionButton.setAccessibilityLabel("Edit caption")
        captionButton.setAccessibilityTitle(caption.text.isEmpty ? "Add caption…" : caption.text)
    }

    /// The native parameter controls the section shows now.
    private var sectionBoxes: [SectionBox] = []
    private var schema: [[SectionSchema]] = []

    /// Applies `when` clauses against the box's and the book's resolved values, and shows the values. The existing native
    /// parameter controls (`SectionBox`) are built again when others are to show; what the user is entering then goes
    /// with them, so whoever wants it calls `commitPending` before (`keepsControls`). Each control commits its shared edit path.
    private func showSections(_ state: SelectedPhotoState) {
        let boxSections = shownSections(state.boxSections, state: state)
        let attachedSections = shownSections(state.attachedSections, state: state)
        let next = [boxSections, attachedSections].map { $0.map(SectionSchema.init) }
        if next != schema { build(boxSections, attachedSections) }
        schema = next
        for (box, section) in zip(sectionBoxes, boxSections + attachedSections) {
            for (control, field) in zip(box.controls, section.fields) { control.show(field, enabled: !state.readOnly, basis: basis) }
        }
    }

    private func build(_ boxSections: [ParameterSection], _ attachedSections: [ParameterSection]) {
        clear(boxStack)
        clear(attachedStack)
        sectionBoxes = []
        for section in boxSections {
            let box = SectionBox(section: section)
            wire(box)
            boxStack.addFillingView(box.stack)
        }
        for section in attachedSections {
            let box = SectionBox(section: section)
            wire(box)
            attachedStack.addFillingView(box.stack)
        }
        boxHeading.isHidden = boxSections.isEmpty
        boxStack.isHidden = boxSections.isEmpty
        attachedHeading.isHidden = attachedSections.isEmpty
        attachedStack.isHidden = attachedSections.isEmpty
    }

    private func shownSections(_ sections: [ParameterSection], state: SelectedPhotoState) -> [ParameterSection] {
        sections.compactMap { section in
            let scopeValues = state.conditionValues(scope: section.scope)
            guard matchesCondition(section.when, values: scopeValues) else { return nil }
            let fields = section.fields.filter { field in
                matchesCondition(field.when, values: state.conditionValues(scope: field.scope))
            }
            guard !fields.isEmpty else { return nil }
            return ParameterSection(title: section.title, description: section.description, when: section.when, fields: fields)
        }
    }

    /// The field of the photo or its box being edited, with what is not committed yet.
    func uncommittedEdit(in responder: NSResponder?) -> (field: ParameterField, value: ParameterValue)? {
        sectionBoxes.lazy.compactMap { $0.uncommitted(in: responder) }.first
    }

    func commitPending() { for box in sectionBoxes { box.commitPending() } }
    /// Shows what the book has in the field with this edit path, whatever was entered there.
    func revert(_ path: String) {
        for box in sectionBoxes { box.discard(path) }
        apply(state, revision: basis?.revision)
    }
    func keepsControls(for next: SelectedPhotoState) -> Bool {
        schema == [next.boxSections, next.attachedSections].map { shownSections($0, state: next).map(SectionSchema.init) }
    }

    private func wire(_ box: SectionBox) {
        sectionBoxes.append(box)
        for control in box.controls {
            control.onCommit = { [weak self, weak control] value in
                guard let self, let control, let path = control.field.path else { return }
                self.onChangeParameter?(path, value, control.basis)
            }
        }
    }

    private func clear(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    // MARK: - Actions

    @objc private func replaceChosen(_ sender: NSPopUpButton) {
        let index = sender.indexOfSelectedItem
        guard index > 0, let id = sender.item(at: index)?.representedObject as? String else {
            sender.selectItem(at: 0)
            return
        }
        sender.selectItem(at: 0)
        onReplacePhoto?(id)
    }

    @objc private func captionClicked(_ sender: NSButton) {
        onOpenCaption?()
    }

    private static func makeLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = font
        label.textColor = color
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    // MARK: - Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateThumbnailBackground()
    }

    private func updateThumbnailBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            thumbnail.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.22).cgColor
        }
    }
}

private extension NSStackView {
    /// Adds arranged `view` and makes it fill the stack's width (NSStackView has no reliable fill-width alignment).
    func addFillingView(_ view: NSView) {
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}
