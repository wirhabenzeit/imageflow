import CoreGraphics
import ImageFlowBookCore
import Observation
import SwiftUI

/// The Inspector: the sections of the selected sheet, of the photo that is selected on it, or of an asset.
@MainActor @Observable
public final class InspectorSections {
    public let layouts = PanelFold("inspector.pageTemplateCollapsed"), layoutPicker = LayoutPickerModel()
    public let contents = SpreadContents(), parameters = ParameterInspector(), photo = SelectedPhoto(), asset = AssetInspectorModel()
    /// Content that no layout on show has a box for, and what other content replaced.
    public let aside = KeptContents("inspector.keptCollapsed"), replaced = KeptContents("inspector.replacedCollapsed")
    /// The sidebar is a rail: the layouts alone, and signs for the contents.
    public var isCompact = false
    /// Says what the Inspector is about.
    public let workspace: BookWorkspace
    /// A photo's crop editor is open.
    public var isPhotoSelected: Bool { if case .photo = workspace.inspectorSubject { true } else { false } }
    /// An asset was selected last, and not a sheet.
    public var isAssetSelected: Bool { if case .asset = workspace.inspectorSubject { true } else { false } }

    public init(workspace: BookWorkspace? = nil) { self.workspace = workspace ?? BookWorkspace() }

    public var showsPhoto: Bool { isPhotoSelected && !isCompact }
    public var showsAsset: Bool { isAssetSelected && !isCompact && asset.item != nil }
    private var showsSheet: Bool { !showsPhoto && !showsAsset }
    public var showsContents: Bool { !contents.items.isEmpty && showsSheet }
    public var showsParameters: Bool { !isCompact && showsSheet && !parameters.isEmpty }
    public func shows(_ kept: KeptContents) -> Bool { !isCompact && showsSheet && !kept.rows.isEmpty }
    /// What the sections need together, for the checks.
    @ObservationIgnored public var height: CGFloat = 0

    /// Where the Inspector is scrolled to.
    var position = ScrollPosition()
    /// What the scroll view says of itself, for the checks. Followed only where `followsScroll` was set before the view was made.
    @ObservationIgnored public internal(set) var scrolled: ScrollGeometry?
    @ObservationIgnored var followsScroll = CheckMode.isOn

    /// `y`: from the first section at the toolbar's lower edge, which is 0.
    public func scroll(to y: CGFloat) {
        if y <= 0 { position.scrollTo(edge: .top) } else { position.scrollTo(y: y) }
    }
}

public struct InspectorView: View {
    @Bindable public var sections: InspectorSections

    public init(sections: InspectorSections) { self.sections = sections }

    public var body: some View {
        @Bindable var layouts = sections.layouts
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if sections.showsPhoto {
                    SelectedPhotoView(model: sections.photo).padding(.horizontal, PanelMetrics.inset).padding(.bottom, 16).measured { sections.photo.height = $0 }
                } else if sections.showsAsset {
                    AssetInspectorView(model: sections.asset).padding(.horizontal, PanelMetrics.inset).padding(.bottom, 16).measured { sections.asset.height = $0 }
                        .id(sections.asset.item?.id)
                } else {
                    PanelSection(title: "Layout", hasHeading: !sections.isCompact, isOpen: $layouts.isOpen) {
                        // The previews begin where the words do, with the ring of the current one around them.
                        LayoutPickerView(model: sections.layoutPicker, isCompact: sections.isCompact).padding(.horizontal, sections.isCompact ? 0 : -LayoutGrid.inset)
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
        .scrollPosition($sections.position)
        .scrollBounceBehavior(.basedOnSize)
        .modifier(ScrollFollower(sections: sections))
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

private struct ScrollFollower: ViewModifier {
    let sections: InspectorSections
    func body(content: Content) -> some View {
        if sections.followsScroll { content.onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { sections.scrolled = $1 } } else { content }
    }
}

private extension View {
    func measured(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
    }
}
