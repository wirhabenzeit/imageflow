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

    /// The height that the sections need together, that of the whole document, and that of what is in view, for checks. All but the first are 0 outside of them.
    public var contentHeight: CGFloat { sections.height }
    public var documentHeight: CGFloat { sections.scrolled?.contentSize.height ?? 0 }
    public var viewportHeight: CGFloat { sections.scrolled?.visibleRect.height ?? 0 }
    /// Where the first section begins, in the window.
    public var contentTop: CGFloat { sections.scrolled.map { convert(bounds, to: nil).maxY + $0.contentOffset.y } ?? 0 }
    /// From the first section at the toolbar's lower edge, which is 0: the scroll view goes on under the toolbar, and at rest its content is that much further down.
    public var scrollOffset: CGFloat { sections.scrolled.map { $0.contentOffset.y + $0.contentInsets.top } ?? 0 }
    public func scroll(to y: CGFloat) { sections.scroll(to: y) }
}
