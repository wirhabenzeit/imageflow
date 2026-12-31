import AppKit
import ImageFlowBookCore
import ImageFlowPageChannel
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
        set {
            guard settings.availableWidth != newValue else { return }
            settings.availableWidth = newValue
            settleLayout()
        }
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
            heightAnchor.constraint(equalToConstant: EditBarContentView.barHeight),
        ])

        settings.onLayoutChange = { [weak self] in
            self?.invalidateIntrinsicContentSize()
        }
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

    private func updateHidden() {
        isHidden = isEmpty || isAway
        if !isHidden { settleLayout() } else { invalidateIntrinsicContentSize() }
    }

    private func settleLayout() {
        for _ in 0...settings.inRowFields.count {
            let before = settings.inRowFields.count
            host.layoutSubtreeIfNeeded()
            if settings.inRowFields.count == before { break }
        }
        invalidateIntrinsicContentSize()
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
