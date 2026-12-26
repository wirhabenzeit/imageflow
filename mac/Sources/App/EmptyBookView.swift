import AppKit
import ImageFlowEditing
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `EmptyBookContentView` over the macOS canvas or below the cover.
@MainActor
final class EmptyBookView: NSView {
    let state = EmptyBookState()
    private let host: NSHostingView<EmptyBookContentView>
    private var centred: NSLayoutConstraint?, below: NSLayoutConstraint?

    var onOpening: (() -> Void)? {
        get { state.onOpening }
        set { state.onOpening = newValue }
    }
    var onLayout: ((Int) -> Void)? {
        get { state.onLayout }
        set { state.onLayout = newValue }
    }
    /// Follows whether the window takes edits; the choices stay in place meanwhile.
    var isEnabled: Bool {
        get { state.isEnabled }
        set { state.isEnabled = newValue }
    }

    /// For the checks.
    var choices: [String] { isHidden ? [] : state.choices }
    var text: String { isHidden ? "" : state.text }
    func press(_ choice: String) -> Bool { state.press(choice) }

    init() {
        host = NSHostingView(rootView: EmptyBookContentView(state: state))
        super.init(frame: .zero)
        isHidden = true
        setAccessibilityIdentifier("empty-book")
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

    func place(over canvas: NSView, in column: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        column.addSubview(self, positioned: .above, relativeTo: canvas)
        centred = centerYAnchor.constraint(equalTo: canvas.centerYAnchor)
        below = bottomAnchor.constraint(equalTo: canvas.bottomAnchor, constant: -20)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: canvas.centerXAnchor), centred!,
            leadingAnchor.constraint(greaterThanOrEqualTo: canvas.leadingAnchor, constant: 12),
        ])
    }

    /// Hidden without choices, unless there is a problem to tell of.
    func show(_ choices: FirstSpreads?, problem reason: String? = nil, belowCover: Bool = false) {
        state.show(choices, problem: reason, belowCover: belowCover)
        isHidden = !state.isVisible
        guard !isHidden else { return }
        (belowCover ? centred : below)?.isActive = false
        (belowCover ? below : centred)?.isActive = true
    }
}
