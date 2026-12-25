import AppKit

/// The floating bar at the bottom of the canvas for the editor open on the page: a photo's crop controls or a
/// text field's formatting buttons. It is native, so it stays one size at every zoom and never sits inside the
/// spread. The embedded editor's `window.__imageflowEditBar` supplies the state (`apply(_:)`) and performs the
/// actions (`onAction`: "zoom" `{value, final}`, "reset", "turn" `{by: 90 | -90}`, "remove", "format" `{id}`, "done"). The bar
/// of an element or a popover is drawn from the page's description of it ("item" `{itemId, revision, value}`, "cancel").
///
/// The controls are built once and updated in place, so a state refresh never rebuilds a control the user is
/// holding: a zoom slider keeps following the pointer while the editor reports the zooms it just received. The
/// view hides itself when no editor is open and sizes itself to its controls, so a host only pins its centre
/// and bottom edge.
@MainActor
final class EditBarView: NSView {
    /// Called with an action name and its payload whenever a control is used.
    var onAction: ((String, [String: ParameterValue]?) -> Void)?

    private enum Metrics {
        static let height: CGFloat = 40
        static let cornerRadius: CGFloat = 12
        static let horizontalPadding: CGFloat = 12
        static let spacing: CGFloat = 8
        static let sliderWidth: CGFloat = 130
    }

    private let backdrop = NSVisualEffectView(frame: .zero)
    private let stack = NSStackView(frame: .zero)
    private let titleLabel = EditBarView.makeLabel(size: 12, weight: .semibold, color: .labelColor)
    private let zoomSlider = ZoomSlider(frame: .zero)
    private let zoomLabel = EditBarView.makeLabel(size: 11, weight: .regular, color: .secondaryLabelColor, monospaced: true)
    private let resolutionBadge = ResolutionBadge(frame: .zero)
    private let rotateButton = NSButton(frame: .zero)
    private let resetButton = NSButton(frame: .zero)
    private let removeButton = NSButton(frame: .zero)
    private let separator = NSBox(frame: .zero)
    private let doneButton = NSButton(frame: .zero)
    /// The text bar's formatting buttons, rebuilt only when the set of buttons changes.
    private var formatButtons: [(button: NSButton, model: EditBarButton)] = []
    private var state = EditBarState.none

    /// The controls of an element's or a popover's bar.
    let settings = EditBarSettings()
    /// How wide the bar may be.
    var availableWidth: CGFloat = 0 {
        didSet { if availableWidth != oldValue, state.bar != nil { showSettings() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build()
        apply(.none)
    }

    required init?(coder: NSCoder) {
        fatalError("EditBarView is created in code")
    }

    // MARK: - State

    /// Shows `newState`: hidden for no editor, else the crop or text controls, updated in place.
    func apply(_ newState: EditBarState) {
        let previous = state
        state = newState
        switch newState.kind {
        case .none:
            settings.show(nil, width: 0)
            isHidden = true
            return
        case .crop:
            settings.show(nil, width: 0)
            applyCrop(newState)
        case .text:
            settings.show(nil, width: 0)
            applyText(newState, previous: previous)
        case .element, .popover:
            setCropControlsHidden(true)
            removeFormatButtons()
            showSettings()
        }
        titleLabel.isHidden = newState.bar != nil
        settings.row.isHidden = newState.bar == nil
        isHidden = false
        invalidateIntrinsicContentSize()
    }

    private func applyCrop(_ state: EditBarState) {
        titleLabel.stringValue = state.label
        // A zoom that arrives mid-drag is the editor echoing what the slider sent: the thumb is the user's.
        let minimum = log(max(state.minZoom, 0.01))
        let maximum = max(log(max(state.maxZoom, 0.01)), minimum + 0.001)
        if zoomSlider.minValue != minimum { zoomSlider.minValue = minimum }
        if zoomSlider.maxValue != maximum { zoomSlider.maxValue = maximum }
        if !zoomSlider.isTracking {
            let value = log(max(state.zoom, 0.01))
            if abs(zoomSlider.doubleValue - value) > 0.0001 { zoomSlider.doubleValue = value }
        }
        zoomSlider.setAccessibilityValueDescription(String(format: "%.1f times", state.zoom))
        zoomLabel.stringValue = String(format: "%.1f×", state.zoom)
        zoomSlider.isHidden = false
        zoomLabel.isHidden = false
        resetButton.isHidden = false
        resetButton.isEnabled = state.canReset
        resolutionBadge.isHidden = state.ppi == nil
        if let ppi = state.ppi { resolutionBadge.show(ppi: ppi, status: state.resolutionStatus) }
        rotateButton.isHidden = !state.canTurn
        removeButton.isHidden = !state.canRemove
        removeFormatButtons()
    }

    private func showSettings() {
        // Beside the settings there are the separator, Done and the space around them.
        settings.show(state.bar, width: availableWidth - doneButton.fittingSize.width - 2 * Metrics.horizontalPadding - 26)
        toolTip = state.bar?.hint
        invalidateIntrinsicContentSize()
    }

    private func setCropControlsHidden(_ hidden: Bool) {
        zoomSlider.isHidden = hidden
        zoomLabel.isHidden = hidden
        resetButton.isHidden = hidden
        if hidden {
            resolutionBadge.isHidden = true
            rotateButton.isHidden = true
            removeButton.isHidden = true
        }
    }

    private func applyText(_ state: EditBarState, previous: EditBarState) {
        titleLabel.stringValue = state.label
        setCropControlsHidden(true)
        if formatButtons.map(\.model.id) != state.buttons.map(\.id) {
            removeFormatButtons()
            // Before the separator that sets Done apart.
            let at = stack.arrangedSubviews.firstIndex(of: separator) ?? stack.arrangedSubviews.count
            for (offset, model) in state.buttons.enumerated() {
                let button = makeFormatButton(model)
                stack.insertArrangedSubview(button, at: at + offset)
                formatButtons.append((button, model))
            }
        }
        for index in formatButtons.indices {
            let model = state.buttons[index]
            formatButtons[index].model = model
            style(formatButtons[index].button, for: model)
        }
    }

    // MARK: - Building

    private func build() {
        wantsLayer = true
        // The shadow sits on this view; the backdrop clips itself to the pill.
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        backdrop.material = .popover
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Metrics.cornerRadius
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        backdrop.layer?.borderWidth = 1
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Metrics.spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Metrics.horizontalPadding, bottom: 0, right: Metrics.horizontalPadding)
        stack.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(stack)

        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            stack.topAnchor.constraint(equalTo: backdrop.topAnchor),
            stack.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            heightAnchor.constraint(equalToConstant: Metrics.height),
        ])

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true

        zoomSlider.controlSize = .small
        zoomSlider.isContinuous = true
        zoomSlider.target = self
        zoomSlider.action = #selector(zoomChanged(_:))
        zoomSlider.setAccessibilityLabel("Zoom")
        zoomSlider.widthAnchor.constraint(equalToConstant: Metrics.sliderWidth).isActive = true
        zoomSlider.onTrackingEnded = { [weak self] in self?.sendZoom(final: true) }

        zoomLabel.alignment = .right
        zoomLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        resolutionBadge.setAccessibilityLabel("Print resolution")

        configure(rotateButton, title: "", symbol: "rotate.right", tip: "Rotate right (hold ⌥ for left)", action: #selector(rotate(_:)))
        configure(resetButton, title: "Reset Crop", symbol: nil, tip: "Fit the photo to its frame", action: #selector(reset(_:)))
        configure(removeButton, title: "Remove", symbol: nil, tip: "Take the photo out of its box", action: #selector(remove(_:)))
        removeButton.contentTintColor = .systemRed

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.heightAnchor.constraint(equalToConstant: 18).isActive = true
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true

        configure(doneButton, title: "Done", symbol: nil, tip: "Done (↩)", action: #selector(done(_:)))
        doneButton.bezelColor = .controlAccentColor
        doneButton.attributedTitle = NSAttributedString(string: "Done", attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold),
        ])

        settings.onAction = { [weak self] in self?.onAction?($0, $1) }
        settings.onResize = { [weak self] in self?.invalidateIntrinsicContentSize() }
        for view in [titleLabel, zoomSlider, zoomLabel, resolutionBadge, rotateButton, resetButton, removeButton, settings.row, separator, doneButton] {
            stack.addArrangedSubview(view)
        }
        stack.setCustomSpacing(12, after: titleLabel)
        stack.setCustomSpacing(12, after: removeButton)
        stack.setCustomSpacing(12, after: settings.row)
        stack.setCustomSpacing(12, after: separator)
        updateColors()
    }

    private func configure(_ button: NSButton, title: String, symbol: String?, tip: String, action: Selector) {
        button.title = title
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.setButtonType(.momentaryPushIn)
        button.target = self
        button.action = action
        button.toolTip = tip
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
            button.image = image
            button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        button.setAccessibilityLabel(title.isEmpty ? tip : title)
    }

    private func makeFormatButton(_ model: EditBarButton) -> NSButton {
        let button = NSButton(frame: .zero)
        button.bezelStyle = .texturedRounded
        button.controlSize = .small
        // The editor says whether the mark is active; a click only asks, so it never flips the look itself.
        button.setButtonType(.pushOnPushOff)
        button.target = self
        button.action = #selector(format(_:))
        button.identifier = NSUserInterfaceItemIdentifier(model.id)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        return button
    }

    private func style(_ button: NSButton, for model: EditBarButton) {
        let symbol = model.symbol ?? model.label
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor]
        switch model.id {
        case "italic": attributes[.font] = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 13, weight: .regular), toHaveTrait: .italicFontMask)
        case "strike": attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        default: break
        }
        button.attributedTitle = NSAttributedString(string: symbol, attributes: attributes)
        button.toolTip = model.label
        button.setAccessibilityLabel(model.label)
        button.state = model.active ? .on : .off
        button.isEnabled = !model.isDisabled
    }

    private func removeFormatButtons() {
        for entry in formatButtons {
            stack.removeArrangedSubview(entry.button)
            entry.button.removeFromSuperview()
        }
        formatButtons.removeAll()
    }

    private static func makeLabel(size: CGFloat, weight: NSFont.Weight, color: NSColor, monospaced: Bool = false) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = monospaced
            ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.maximumNumberOfLines = 1
        return label
    }

    // MARK: - Actions

    @objc private func zoomChanged(_ sender: NSSlider) {
        sendZoom(final: false)
    }

    private func sendZoom(final: Bool) {
        onAction?("zoom", ["value": .number(exp(zoomSlider.doubleValue)), "final": .bool(final)])
    }

    @objc private func rotate(_ sender: NSButton) {
        let reverse = NSApp.currentEvent?.modifierFlags.contains(.option) ?? false
        onAction?("turn", ["by": .number(reverse ? -90 : 90)])
    }

    @objc private func reset(_ sender: NSButton) {
        onAction?("reset", nil)
    }

    @objc private func remove(_ sender: NSButton) {
        onAction?("remove", nil)
    }

    @objc private func format(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        // Put the look back on what the editor last reported; its next state decides.
        if let entry = formatButtons.first(where: { $0.button === sender }) { sender.state = entry.model.active ? .on : .off }
        onAction?("format", ["id": .string(id)])
    }

    @objc private func done(_ sender: NSButton) {
        settings.commitPending()
        onAction?("done", nil)
    }

    /// Escape in one of the bar's own fields.
    override func cancelOperation(_ sender: Any?) {
        guard state.bar != nil else { return }
        for control in settings.controls { control.discard() }
        onAction?("cancel", nil)
    }

    // MARK: - For checks

    func pressDone() { done(doneButton) }

    // MARK: - Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backdrop.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// The zoom slider. While the pointer holds it `isTracking` is true, and releasing reports the end, so the editor
/// can save the zoom as one step rather than waiting for a pause.
private final class ZoomSlider: NSSlider {
    private(set) var isTracking = false
    var onTrackingEnded: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        isTracking = true
        // Returns when the button is released.
        super.mouseDown(with: event)
        isTracking = false
        onTrackingEnded?()
    }
}

/// The "350 ppi" badge: monospaced digits on a tinted pill, amber below the target resolution and red below the minimum.
private final class ResolutionBadge: NSView {
    private let label = NSTextField(labelWithString: "")
    private var status = EditBarState.ResolutionStatus.ok

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("ResolutionBadge is created in code")
    }

    func show(ppi: Int, status: EditBarState.ResolutionStatus) {
        let text = "\(ppi) ppi"
        if label.stringValue != text { label.stringValue = text }
        toolTip = switch status {
        case .ok: "Print resolution"
        case .warn: "Print resolution below the template's target"
        case .low: "Print resolution below the template's minimum"
        }
        if self.status != status {
            self.status = status
            updateColors()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint: NSColor
            switch status {
            case .ok: tint = .secondaryLabelColor
            case .warn: tint = .systemOrange
            case .low: tint = .systemRed
            }
            label.textColor = status == .ok ? .secondaryLabelColor : tint
            layer?.backgroundColor = tint.withAlphaComponent(status == .ok ? 0.12 : 0.18).cgColor
        }
    }
}
