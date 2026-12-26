import AppKit
import Observation
import SwiftUI

/// The Inspector: the sections of the selected sheet, or of the photo that is selected on it.
@MainActor @Observable
final class InspectorSections {
    let layouts = PanelFold("inspector.pageTemplateCollapsed")
    let contents = SpreadContents(), parameters = ParameterInspector(), photo = SelectedPhoto()
    /// Content that no layout on show has a box for, and what other content replaced.
    let aside = KeptContents("inspector.keptCollapsed"), replaced = KeptContents("inspector.replacedCollapsed")
    /// The sidebar is a rail: the layouts alone, and signs for the contents.
    var isCompact = false
    /// A photo's crop editor is open.
    var isPhotoSelected = false

    var showsPhoto: Bool { isPhotoSelected && !isCompact }
    var showsContents: Bool { !contents.items.isEmpty && !showsPhoto }
    var showsParameters: Bool { !isCompact && !showsPhoto && !parameters.isEmpty }
    func shows(_ kept: KeptContents) -> Bool { !isCompact && !showsPhoto && !kept.rows.isEmpty }
    /// What the sections need together, for the checks.
    @ObservationIgnored var height: CGFloat = 0
}

struct InspectorView: View {
    let sections: InspectorSections
    let picker: LayoutPickerView

    var body: some View {
        @Bindable var layouts = sections.layouts
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if sections.showsPhoto {
                    SelectedPhotoView(model: sections.photo).padding(.horizontal, PanelMetrics.inset).padding(.bottom, 16).measured { sections.photo.height = $0 }
                } else {
                    PanelSection(title: "Layout", hasHeading: !sections.isCompact, isOpen: $layouts.isOpen) {
                        // The previews begin where the words do, with the ring of the current one around them.
                        LayoutGrid(picker: picker).padding(.horizontal, sections.isCompact ? 0 : -LayoutPickerView.Metrics.tileInset)
                    }
                        .padding(.horizontal, sections.isCompact ? 0 : PanelMetrics.inset)
                    if sections.showsContents { section(sections.contents.fold) { SpreadContentsView(model: sections.contents, isCompact: sections.isCompact) } }
                    ForEach([sections.aside, sections.replaced].filter(sections.shows), id: \.fold) { kept in section(kept.fold) { KeptContentsView(model: kept) } }
                    if sections.showsParameters { section(sections.parameters.fold) { ParameterSectionView(model: sections.parameters) } }
                }
            }
            .measured { sections.height = $0 }
            .padding(.bottom, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Plain colours, as those of the grid of layouts.
        .environment(\.backgroundMaterial, nil)
    }
    private func section(_ fold: PanelFold, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.vertical, 4)
            content()
        }
        .padding(.horizontal, sections.isCompact ? 8 : PanelMetrics.inset)
        .measured { fold.height = $0 }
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

extension PanelFold: Hashable {
    nonisolated static func == (a: PanelFold, b: PanelFold) -> Bool { a === b }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

extension View {
    /// The size of what is in a side panel.
    func panelControls() -> some View { controlSize(.small).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
    fileprivate func measured(_ action: @escaping (CGFloat) -> Void) -> some View { onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) } }
}

/// Holds the Inspector, and scrolls it.
@MainActor
final class InspectorPane: NSView {
    private let host: NSHostingView<InspectorView>
    private let sections: InspectorSections

    init(_ sections: InspectorSections, picker: LayoutPickerView) {
        self.sections = sections
        host = NSHostingView(rootView: InspectorView(sections: sections, picker: picker))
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
    var contentHeight: CGFloat { sections.height }
    var documentHeight: CGFloat { scrollView?.documentView?.frame.height ?? 0 }
    var viewportHeight: CGFloat { scrollView?.contentSize.height ?? 0 }
    var scrollOffset: CGFloat { scrollView?.contentView.bounds.minY ?? 0 }
    func scroll(to y: CGFloat) {
        guard let scrollView else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(0, y), max(0, documentHeight - viewportHeight))))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}
