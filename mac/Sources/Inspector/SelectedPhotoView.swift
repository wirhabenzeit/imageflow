import AppKit
import ImageFlowBookCore

/// The native Inspector's "Selected photo" section, shown in place of the layout picker, contents and spread
/// settings while a photo's crop editor is open on the canvas — as Electron's selection editor replaces the page
/// inspector. Its contents are the photo in the box (thumbnail, name and Replace…), the photo's caption button
/// (which opens the page's own on-canvas caption editor so there is one caption path), the box's own parameter
/// controls (`SettingsBox`) and the marked fields attached to the box node. Changes go
/// through `onChangeParameter`; replacing the photo and opening the caption use their own
/// callbacks. The controller hides the section when the crop editor closes.
@MainActor
final class SelectedPhotoView: NSView, NSMenuDelegate {
    /// Called with (parameter, value, what the control showed) when a box or attached field commits.
    var onChangeParameter: ((ParameterAddress, Value, ControlBasis?) -> Void)?
    /// See `ParameterInspectorView`.
    var onChooseFile: SettingsBox.FileChooser?
    /// Called with another photo's ID when Replace Photo… is chosen.
    var onReplacePhoto: ((String) -> Void)?
    /// Called when the Caption button asks the embedded page to open its on-canvas caption editor.
    var onOpenCaption: (() -> Void)?
    /// The photos Replace Photo… offers: (ID, title, readable). The current photo is left out by the picker.
    var photoChoices: (() -> [(id: String, title: String, enabled: Bool)])?
    /// The local thumbnail file of a placed photo, or nil.
    var thumbnailPath: ((String) -> String?)?

    private(set) var state: InspectorForm?
    private(set) var basis: ControlBasis?
    /// The fields currently shown, in order: those of the box, and those marked on it besides.
    var visibleFields: [InspectorModel.Field] { boxes.flatMap(\.visibleFields) }
    var visibleFieldKeys: [String] { visibleFields.map(\.target.key.text) }
    var boxFieldKeys: [String] { boxes.first?.visibleFields.map(\.target.key.text) ?? [] }
    var attachedFieldKeys: [String] { boxes.dropFirst().flatMap(\.visibleFields).map(\.target.key.text) }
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

    /// Shows the photo of `next`, or the loading placeholder without one (a crop editor opened and nothing is known of its box yet).
    func apply(_ next: InspectorForm?, revision: String? = nil) {
        let next = next?.selectedPhoto == nil ? nil : next
        state = next
        basis = next?.photoBasis(revision)
        if let next, let photo = next.selectedPhoto {
            loadingLabel.isHidden = true
            subtitleLabel.stringValue = photo.label
            subtitleLabel.isHidden = photo.label.isEmpty
            updatePhoto(photo)
            updateCaption(photo)
            showSettings(next, photo)
        } else {
            loadingLabel.isHidden = false
            subtitleLabel.stringValue = ""
            subtitleLabel.isHidden = true
            (boxes, plan) = ([], nil)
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
        let current = state?.selectedPhoto?.photo?.id
        return (photoChoices?() ?? []).filter { $0.id != current }
    }

    /// The book's assets changed or the selected photo did. The menu lists every photo of the book, so its items are made only when it opens.
    func reloadPhotoChoices() {
        // One that is open keeps what it shows.
        guard !choicesAreOpen else { return }
        let hasPhoto = state?.selectedPhoto?.photo != nil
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

    private func updatePhoto(_ state: InspectorForm.SelectedPhoto) {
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

    private func updateCaption(_ state: InspectorForm.SelectedPhoto) {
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

    /// The controls: first those of the box, then of what is marked on it besides.
    private var boxes: [SettingsBox] = []
    private struct Plan: Equatable {
        let place: [String?], settings: [[SettingsBox.Plan]]
        init(_ form: InspectorForm, _ photo: InspectorForm.SelectedPhoto) {
            place = [form.spreadId, form.page, photo.box]
            settings = ([photo.own] + photo.attached).map { $0.items.map(SettingsBox.Plan.init) }
        }
    }
    private var plan: Plan?

    /// The controls are made anew when others are to show; what the user is entering then goes with them, so whoever
    /// wants it calls `commitPending` before (`keepsControls`).
    private func showSettings(_ state: InspectorForm, _ photo: InspectorForm.SelectedPhoto) {
        let next = Plan(state, photo), settings = [photo.own] + photo.attached
        if next != plan {
            clear(boxStack)
            clear(attachedStack)
            boxes = settings.enumerated().map { index, settings in
                let box = SettingsBox(settings.items, showsFilesOnly: state.files == nil)
                box.onCommit = { [weak self] control, value in self?.onChangeParameter?(control.field.target, value, control.basis) }
                box.onChooseFile = { [weak self] types in await self?.onChooseFile?(types) }
                box.onResize = { [weak self] in self?.invalidateInspectorLayout() }
                (index == 0 ? boxStack : attachedStack).addFillingView(box.stack)
                return box
            }
            plan = next
        }
        let shown = zip(boxes, settings).map { $0.show($1, files: state.files, enabled: !state.readOnly && !state.isHeld, basis: basis) }
        (boxHeading.isHidden, boxStack.isHidden) = (!shown[0], !shown[0])
        let isAnyAttached = shown.dropFirst().contains(true)
        (attachedHeading.isHidden, attachedStack.isHidden) = (!isAnyAttached, !isAnyAttached)
    }

    /// The field of the photo or its box being edited, with what is not committed yet.
    func uncommittedEdit(in responder: NSResponder?) -> (field: InspectorModel.Field, value: Value)? { boxes.lazy.compactMap { $0.uncommitted(in: responder) }.first }

    func commitPending() { for box in boxes { box.commitPending() } }
    /// Shows what the book has in the field with this edit path, whatever was entered there.
    func revert(_ path: String) {
        for box in boxes { box.discard(path) }
        apply(state, revision: basis?.revision)
    }
    func keepsControls(for next: InspectorForm) -> Bool { next.selectedPhoto.map { Plan(next, $0) } == plan }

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
