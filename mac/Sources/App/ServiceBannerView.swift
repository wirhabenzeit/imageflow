import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `ServiceBannerContentView` over the top of the macOS canvas.
@MainActor
final class ServiceBannerView: NSView {
    typealias Mode = ServiceBannerState.Mode

    let state = ServiceBannerState()
    private let host: NSHostingView<ServiceBannerContentView>

    var mode: Mode { state.mode }
    var onRetry: (() -> Void)? {
        get { state.onRetry }
        set { state.onRetry = newValue }
    }
    var onClose: (() -> Void)? {
        get { state.onClose }
        set { state.onClose = newValue }
    }

    /// The text the banner shows, for the checks.
    var text: String { isHidden ? "" : state.message }
    /// The titles of the buttons showing, for the checks.
    var buttonTitles: [String] { isHidden ? [] : state.buttonTitles }

    override init(frame frameRect: NSRect) {
        host = NSHostingView(rootView: ServiceBannerContentView(state: state))
        super.init(frame: frameRect)
        isHidden = true
        setAccessibilityIdentifier("service.banner")
        state.onCopy = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        host.sizingOptions = [.intrinsicContentSize]
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ next: Mode) {
        state.show(next)
        isHidden = state.isHidden
    }

    /// What a press of one of its buttons does, for the checks; false when the banner does not show that button.
    func press(_ title: String) -> Bool {
        let handled = state.press(title)
        isHidden = state.isHidden
        return handled
    }
}
