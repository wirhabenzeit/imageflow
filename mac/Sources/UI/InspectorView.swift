import CoreGraphics
import Observation
import SwiftUI

/// The Inspector: the sections of the selected sheet, of the photo that is selected on it, or of an asset.
@MainActor @Observable
public final class InspectorSections {
    public let layouts = PanelFold("inspector.pageTemplateCollapsed")
    public let contents = SpreadContents(), parameters = ParameterInspector(), photo = SelectedPhoto(), asset = AssetInspectorModel()
    /// Content that no layout on show has a box for, and what other content replaced.
    public let aside = KeptContents("inspector.keptCollapsed"), replaced = KeptContents("inspector.replacedCollapsed")
    /// The sidebar is a rail: the layouts alone, and signs for the contents.
    public var isCompact = false
    /// A photo's crop editor is open.
    public var isPhotoSelected = false
    /// An asset was selected last, and not a sheet.
    public var isAssetSelected = false

    public init() {}

    public var showsPhoto: Bool { isPhotoSelected && !isCompact }
    public var showsAsset: Bool { isAssetSelected && !showsPhoto && !isCompact && asset.item != nil }
    private var showsSheet: Bool { !showsPhoto && !showsAsset }
    public var showsContents: Bool { !contents.items.isEmpty && showsSheet }
    public var showsParameters: Bool { !isCompact && showsSheet && !parameters.isEmpty }
    public func shows(_ kept: KeptContents) -> Bool { !isCompact && showsSheet && !kept.rows.isEmpty }
    /// What the sections need together, for the checks.
    @ObservationIgnored public var height: CGFloat = 0
}

/// Platform-independent Inspector shell: macOS plugs its `NSCollectionView` layout picker into `layoutGrid`;
/// iPadOS can plug a SwiftUI or `UICollectionView` layout picker into the same slot.
public struct InspectorView<LayoutContent: View>: View {
    public let sections: InspectorSections
    public let layoutTileInset: CGFloat
    @ViewBuilder public let layoutGrid: () -> LayoutContent

    public init(sections: InspectorSections, layoutTileInset: CGFloat = 0, @ViewBuilder layoutGrid: @escaping () -> LayoutContent) {
        self.sections = sections
        self.layoutTileInset = layoutTileInset
        self.layoutGrid = layoutGrid
    }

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
                        layoutGrid().padding(.horizontal, sections.isCompact ? 0 : -layoutTileInset)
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

private extension View {
    func measured(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
    }
}
