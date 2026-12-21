import AppKit

/// The strip over the top of the canvas that says what happened to the document service: that the window is
/// reconnecting (and takes no edits meanwhile), what a restart could not keep, or that it gave up and why, with a way to
/// try again and a way to close the book. It is part of the window, not an alert: a check reads it, and an alert would
/// take the keyboard from a book that may still hold unsaved typing.
@MainActor
final class ServiceBannerView: NSView {
    enum Mode: Equatable {
        case hidden
        /// A new service is starting, or the window is being rebuilt from it.
        case reconnecting(String)
        /// The window carries on again; these lines say what a crash cost.
        case notice([String], copy: String?)
        /// The window will not start another service: why, with Try Again and Close Book.
        case stopped(String, detail: [String], copy: String?)
    }

    private(set) var mode: Mode = .hidden
    var onRetry: (() -> Void)?
    var onClose: (() -> Void)?
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let retry = NSButton(title: "Try Again", target: nil, action: nil)
    private let close = NSButton(title: "Close Book", target: nil, action: nil)
    private let dismiss = NSButton(title: "OK", target: nil, action: nil)
    /// Puts the whole of a text the window could not put back on the pasteboard (the banner shows it shortened).
    private let copy = NSButton(title: "Copy Text", target: nil, action: nil)
    private var copyText: String?

    /// The text the banner shows, for the checks.
    var text: String { isHidden ? "" : message.stringValue }
    /// The titles of the buttons showing, for the checks.
    var buttonTitles: [String] { [copy, retry, close, dismiss].filter { !$0.isHidden }.map(\.title) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        isHidden = true
        setAccessibilityIdentifier("service.banner")
        message.font = .systemFont(ofSize: NSFont.systemFontSize)
        message.maximumNumberOfLines = 0
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        message.setAccessibilityIdentifier("service.banner.text")
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        retry.target = self
        retry.action = #selector(retryPressed)
        retry.keyEquivalent = "\r"
        close.target = self
        close.action = #selector(closePressed)
        dismiss.target = self
        dismiss.action = #selector(dismissPressed)
        copy.target = self
        copy.action = #selector(copyPressed)
        copy.setAccessibilityIdentifier("service.banner.copy")
        for button in [copy, retry, close, dismiss] {
            button.bezelStyle = .rounded
            button.controlSize = .small
        }
        retry.setAccessibilityIdentifier("service.banner.retry")
        close.setAccessibilityIdentifier("service.banner.close")
        let row = NSStackView(views: [spinner, message, copy, retry, close, dismiss])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    func show(_ next: Mode) {
        mode = next
        spinner.stopAnimation(nil)
        spinner.isHidden = true
        retry.isHidden = true
        close.isHidden = true
        dismiss.isHidden = true
        copy.isHidden = true
        copyText = nil
        switch next {
        case .hidden:
            isHidden = true
            message.stringValue = ""
            return
        case .reconnecting(let text):
            message.stringValue = text
            spinner.isHidden = false
            spinner.startAnimation(nil)
        case .notice(let lines, let text):
            message.stringValue = lines.joined(separator: "\n")
            dismiss.isHidden = false
            copyText = text
            copy.isHidden = text == nil
        case .stopped(let reason, let detail, let text):
            message.stringValue = ([reason] + detail).joined(separator: "\n")
            retry.isHidden = false
            close.isHidden = false
            copyText = text
            copy.isHidden = text == nil
        }
        isHidden = false
    }

    /// What a press of one of its buttons does, for the checks; false when the banner does not show that button.
    func press(_ title: String) -> Bool {
        guard let button = [copy, retry, close, dismiss].first(where: { $0.title == title && !$0.isHidden }) else { return false }
        button.performClick(nil)
        return true
    }

    @objc private func retryPressed() { onRetry?() }
    @objc private func closePressed() { onClose?() }
    @objc private func dismissPressed() { show(.hidden) }
    @objc private func copyPressed() {
        guard let copyText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copyText, forType: .string)
    }
}
