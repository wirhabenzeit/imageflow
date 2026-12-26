import AppKit
import ImageFlowUI
import SwiftUI

/// Hosts the cross-platform SwiftUI `AssetFilterContentView` inside an `NSPopover`.
@MainActor
final class AssetFilterPopover: NSPopover {
    let state = AssetFilterState()
    var onFilter: ((AssetFilter) -> Void)? {
        get { state.onFilter }
        set { state.onFilter = newValue }
    }

    override init() {
        super.init()
        behavior = .transient
        state.sourceIcon = { source in
            let image = AssetSourceBadge.image(for: source)
            var rect = NSRect(origin: .zero, size: image.size)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(kind: AssetKind, filter: AssetFilter, sources: [String], declared: (String) -> Bool) {
        state.configure(kind: kind, filter: filter, sources: sources, declared: declared)
        let host = NSHostingController(rootView: AssetFilterContentView(state: state))
        host.sizingOptions = [.preferredContentSize]
        contentViewController = host
        host.view.layoutSubtreeIfNeeded()
        let fitting = host.view.fittingSize
        contentSize = NSSize(width: max(292, ceil(fitting.width)), height: ceil(fitting.height))
        setAccessibilityLabel("Filter \(kind.nounPlural)")
    }

    func refresh(_ filter: AssetFilter) { state.refresh(filter) }

    func controlTitles() -> [String] { state.controlTitles() }

    @discardableResult
    func choose(titled wanted: String) -> Bool { state.choose(titled: wanted) }
}
