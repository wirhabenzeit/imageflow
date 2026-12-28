import AppKit
import ImageFlowUI
import SwiftUI

/// Holds the shared SwiftUI `InspectorView` inside AppKit, plugging in the `NSCollectionView` layout picker.
@MainActor
public final class InspectorPane: NSView {
    private let host: NSHostingView<InspectorView<LayoutGrid>>
    private let sections: InspectorSections

    public init(_ sections: InspectorSections, picker: LayoutPickerView) {
        self.sections = sections
        let root = InspectorView(sections: sections, layoutTileInset: LayoutPickerView.Metrics.tileInset) {
            LayoutGrid(picker: picker)
        }
        host = NSHostingView(rootView: root)
        super.init(frame: .zero)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        addSubview(host)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var scrollView: NSScrollView? {
        func find(_ view: NSView) -> NSScrollView? { view.subviews.lazy.compactMap { $0 as? NSScrollView ?? find($0) }.first }
        return find(host)
    }
    /// The height that the sections need together, that of the whole document, and that of what is in view, for checks.
    public var contentHeight: CGFloat { sections.height }
    public var documentHeight: CGFloat { scrollView?.documentView?.frame.height ?? 0 }
    public var viewportHeight: CGFloat { scrollView?.contentSize.height ?? 0 }
    /// Where the first section begins, in the window.
    public var contentTop: CGFloat { scrollView?.documentView.map { $0.convert($0.bounds, to: nil).maxY } ?? 0 }
    /// The scroll view goes on under the toolbar: at rest its content is that much further down.
    private var topInset: CGFloat { scrollView?.contentView.contentInsets.top ?? 0 }
    /// From the first section at the toolbar's lower edge, which is 0.
    public var scrollOffset: CGFloat { (scrollView?.contentView.bounds.minY ?? 0) + topInset }
    public func scroll(to y: CGFloat) {
        guard let scrollView else { return }
        let furthest = max(0, documentHeight - viewportHeight + topInset)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), furthest) - topInset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

private struct LayoutGrid: NSViewRepresentable {
    let picker: LayoutPickerView
    func makeNSView(context: Context) -> LayoutPickerView { picker }
    func updateNSView(_ view: LayoutPickerView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayoutPickerView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.contentHeight(width: width))
    }
}
