import AppKit
import ImageFlowUI
import SwiftUI

/// Holds the shared SwiftUI `InspectorView` inside AppKit.
@MainActor
public final class InspectorPane: NSView {
    private let host: NSHostingView<InspectorView>
    private let sections: InspectorSections

    public init(_ sections: InspectorSections) {
        self.sections = sections
        host = NSHostingView(rootView: InspectorView(sections: sections))
        super.init(frame: .zero)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `y`: from the first section at the toolbar's lower edge, which is 0.
    public func scroll(to y: CGFloat) { sections.scroll(to: y) }
}
