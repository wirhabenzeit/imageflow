import AppKit
import ImageFlowBookCore
import ImageFlowUI
import SwiftUI

/// Thin macOS host for the cross-platform SwiftUI `EditBarContentView`.
/// Keeps the floating pill shadow, `availableWidth`, `onAction`, Escape handling,
/// and test control surface (`settings`, `pressDone()`).
@MainActor
public final class EditBarView: NSView {
    /// Called whenever a control is used.
    public var onAction: ((EditBarCommand) -> Void)?

    /// Cross-platform observable controller owning the bar's state and schema-driven settings.
    public let settings = EditBarController()

    /// How wide the bar may be.
    public var availableWidth: CGFloat {
        get { settings.availableWidth }
        set { if settings.availableWidth != newValue { settings.availableWidth = newValue } }
    }

    private let host: NSHostingView<EditBarContentView>

    public override init(frame frameRect: NSRect) {
        host = NSHostingView(rootView: EditBarContentView(controller: settings))
        super.init(frame: frameRect)
        build()
        apply(.none)
    }

    required init?(coder: NSCoder) {
        fatalError("EditBarView is created in code")
    }

    private func build() {
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)

        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        settings.onCommand = { [weak self] command in
            self?.onAction?(command)
        }
    }

    /// Shows `newState`: hidden for no editor, else crop, text, or schema-driven controls.
    public func apply(_ newState: EditBarState) {
        settings.apply(newState)
        isEmpty = newState.kind == .none
        updateHidden()
    }

    /// What it is about is out of view: the bar stays away until that is back.
    public var isAway = false { didSet { if oldValue != isAway { updateHidden() } } }
    private var isEmpty = true
    /// Whether what is typed goes to one of its fields, or to a popover of it.
    public var hasKeys: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) == true || settings.isMorePresented || settings.cropPanel != nil
    }

    /// Escape was pressed over a text that is not saved: the answer is the bar's, and so are the keys until it is given. Everything else that is typed meanwhile is for nobody.
    private var isAsking: Bool { settings.snapshot.asksToDiscard }
    public override var acceptsFirstResponder: Bool { isAsking }
    public override func keyDown(with event: NSEvent) {
        guard isAsking else { return super.keyDown(with: event) }
        switch (event.keyCode, event.modifierFlags.contains(.command)) {
        // Return, Enter, Escape, and ⌘⌫.
        case (36, _), (76, _), (53, _): onAction?(.keep)
        case (51, true): onAction?(.discard)
        default: NSSound.beep()
        }
    }
    /// A key with ⌘ comes here first.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isAsking, window?.firstResponder === self, event.keyCode == 51, event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        onAction?(.discard)
        return true
    }

    private func updateHidden() {
        isHidden = isEmpty || isAway
    }

    /// Escape in one of the bar's own fields.
    public override func cancelOperation(_ sender: Any?) {
        settings.cancelEditing()
    }

    // MARK: - For checks

    public func pressDone() {
        settings.pressDone()
    }
}
