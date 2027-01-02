import CoreGraphics
import Observation
import SwiftUI

/// The Inspector: the sections of the selected sheet, of the photo that is selected on it, or of an asset.
@MainActor @Observable
public final class InspectorSections {
    public let layouts: PanelFold, layoutPicker = LayoutPickerModel()
    public let contents: SpreadContents, parameters: ParameterInspector, photo = SelectedPhoto(), asset = AssetInspectorModel()
    /// Content that no layout on show has a box for, and what other content replaced.
    public let aside: KeptContents, replaced: KeptContents
    /// The sidebar is a rail: the layouts alone, and signs for the contents.
    public var isCompact: Bool { workspace.lastInspectorMode == .compact }
    /// While the Inspector turns into its rail or back. It has all that the full one has then.
    public private(set) var slide: PanelSlide?
    public func slides(_ slide: PanelSlide?) { if slide != self.slide { self.slide = slide } }
    private var isRail: Bool { isCompact && slide == nil }
    /// Says what the Inspector is about.
    public let workspace: BookWorkspace
    /// A photo's crop editor is open.
    public var isPhotoSelected: Bool { if case .photo = workspace.inspectorSubject { true } else { false } }
    /// An asset was selected last, and not a sheet.
    public var isAssetSelected: Bool { if case .asset = workspace.inspectorSubject { true } else { false } }

    /// `preferences`: which sections are folded.
    public init(workspace: BookWorkspace? = nil, preferences: PanelPreferences = PanelPreferences()) {
        self.workspace = workspace ?? BookWorkspace()
        layouts = PanelFold("inspector.pageTemplateCollapsed", in: preferences)
        (contents, parameters) = (SpreadContents(preferences), ParameterInspector(preferences))
        (aside, replaced) = (KeptContents("inspector.keptCollapsed", in: preferences), KeptContents("inspector.replacedCollapsed", in: preferences))
    }

    public var showsPhoto: Bool { isPhotoSelected && !isRail }
    public var showsAsset: Bool { isAssetSelected && !isRail && asset.item != nil }
    /// Also below a photo or an asset that fades on the way to the rail, which is of the sheet.
    var showsSheet: Bool { !showsPhoto && !showsAsset || slide != nil }
    public var showsContents: Bool { !contents.items.isEmpty && showsSheet }
    public var showsParameters: Bool { !isRail && showsSheet && !parameters.isEmpty }
    public func shows(_ kept: KeptContents) -> Bool { !isRail && showsSheet && !kept.rows.isEmpty }
    /// Where the Inspector is scrolled to.
    var position = ScrollPosition()

    /// `y`: from the first section at the toolbar's lower edge, which is 0.
    public func scroll(to y: CGFloat) {
        if y <= 0 { position.scrollTo(edge: .top) } else { position.scrollTo(y: y) }
    }
}

public struct InspectorView: View {
    @Bindable public var sections: InspectorSections

    public init(sections: InspectorSections) { self.sections = sections }

    public var body: some View {
        let slide = sections.slide, isOther = sections.showsPhoto || sections.showsAsset
        ScrollView(.vertical) {
            ZStack(alignment: .top) {
                if sections.showsSheet { sheet.opacity(isOther ? slide.map { Double(1 - $0.opening) } ?? 0 : 1) }
                if isOther { chosen.opacity(Double(slide?.words ?? 1)).frame(height: slide == nil ? nil : 0, alignment: .top) }
            }
            .padding(.bottom, 8)
        }
        .scrollPosition($sections.position)
        .scrollBounceBehavior(.basedOnSize)
        // Plain colours, as those of the grid of layouts.
        .environment(\.backgroundMaterial, nil)
    }

    /// The photo or the asset that the Inspector is about.
    private var chosen: some View {
        VStack(alignment: .leading, spacing: 0) {
            if sections.showsPhoto {
                SelectedPhotoView(model: sections.photo).padding(.horizontal, PanelMetrics.inset).padding(.bottom, 16).measured { sections.photo.height = $0 }
            } else {
                AssetInspectorView(model: sections.asset).padding(.horizontal, PanelMetrics.inset).padding(.bottom, 16).measured { sections.asset.height = $0 }
                    .id(sections.asset.item?.id)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sheet: some View {
        @Bindable var layouts = sections.layouts
        let slide = sections.slide, isRail = sections.isCompact && slide == nil, opening = slide?.opening ?? (isRail ? 0 : 1)
        return VStack(alignment: .leading, spacing: 0) {
            PanelSection(title: "Layout", opening: opening, isOpen: $layouts.isOpen) {
                LayoutPickerView(model: sections.layoutPicker, isCompact: isRail, slide: slide).padding(.horizontal, isRail ? 0 : -LayoutGrid.inset)
            }
            .padding(.horizontal, isRail ? 0 : PanelMetrics.inset)
            if sections.showsContents {
                section(sections.contents.fold, slide) { SpreadContentsView(model: sections.contents, isCompact: isRail, slide: slide) }
            }
            ForEach([sections.aside, sections.replaced].filter(sections.shows), id: \.fold) { kept in section(kept.fold) { KeptContentsView(model: kept) }.unfolded(opening) }
            if sections.showsParameters { section(sections.parameters.fold) { ParameterSectionView(model: sections.parameters) }.unfolded(opening) }
        }
    }

    /// `slide`: for a section that the rail has too, whose line goes from the one to the other.
    private func section(_ fold: PanelFold, _ slide: PanelSlide? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        let isRail = sections.isCompact && sections.slide == nil, inset = isRail ? Self.railInset : PanelMetrics.inset
        return VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.vertical, 4)
                .padding(.leading, slide.map { $0.between($0.railEdge + Self.railInset, inset) - inset } ?? 0)
                .padding(.trailing, slide.map { $0.between(Self.railInset, inset) - inset } ?? 0)
            content()
        }
        .padding(.horizontal, inset)
        .measured { fold.height = $0 }
    }
    private static let railInset: CGFloat = 8
}

private extension View {
    func measured(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.size.height } action: { action($0) }
    }
}
