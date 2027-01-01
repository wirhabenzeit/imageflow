import AppKit
import ImageFlowBookCore
import ImageFlowSyncSetup
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `StatusBarContentView` inside the macOS book window, bridging
/// `BookChromeState` updates, AppKit responder actions and the Book check's badge.
@MainActor
final class StatusBarView: NSView {
    /// The bar's height.
    static let barHeight: CGFloat = StatusBarContentView.barHeight

    let chrome: BookChromeState
    private let host: NSHostingView<StatusBarContentView>

    /// What the user has to know as long as it is so: it stands in front of every report.
    var problem: String? {
        get { chrome.problem }
        set { chrome.problem = newValue }
    }

    /// The status text currently shown in the bar.
    var statusText: String { chrome.displayedStatus }

    init(chrome: BookChromeState) {
        self.chrome = chrome
        host = NSHostingView(rootView: StatusBarContentView(chrome: chrome))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.barHeight),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Sets the status text; the window controller's `report` calls this.
    func report(_ message: String) { chrome.report(message) }
    func report(_ status: BookChromeState.Status) { chrome.report(status) }

    /// The editing hint, only while nothing is selected.
    func setSelectionHint(_ visible: Bool) { chrome.setSelectionHint(visible) }

    /// The spread position the bar shows, for the test control.
    var positionText: String { chrome.spreadPosition }
    /// The words of the sync status, for the tests.
    var syncTitle: String { chrome.syncWords?.label ?? "" }
    @objc func clickSync() { chrome.onClickSync() }
}
