import SwiftUI

/// The tiles of the asset strip in one row that scrolls sideways, with the headings of their groups. Only the tiles in sight are made (`AssetTilesModel`), each at the place that
/// `AssetTileLayout` has for it. On the Mac the view that hosts it drags them.
public struct AssetTilesView: View {
    @Bindable var model: AssetTilesModel

    public init(model: AssetTilesModel) { self.model = model }

    public var body: some View {
        let layout = model.layout
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                // Also beside a list that is shorter than the strip.
                Color.clear.contentShape(.rect).containerRelativeFrame(.horizontal) { width, _ in max(width, layout.width) }.frame(maxHeight: .infinity)
                    .onTapGesture { model.clickBeside() }
                    .accessibilityHidden(true)
                ForEach(model.shown) { tile in
                    let spot = model.spot(of: tile)
                    AssetTileButton(tile: tile, model: model)
                        .frame(width: spot?.width ?? tile.place.width, height: spot?.height ?? layout.tileHeight)
                        // By where the strip is drawn, which may not be scrolled to its new place yet.
                        .visualEffect { [x = spot?.minX] tile, place in tile.offset(x: x.map { $0 - place.frame(in: .scrollView).minX } ?? 0) }
                        .offset(x: tile.place.x, y: spot?.minY ?? layout.top)
                }
                ForEach(model.shownRuns, id: \.section) { run in
                    AssetRunHeading(run: run) { model.selectSection(run.section) }.offset(x: run.x + model.headingShift, y: model.headingTop)
                }
                .opacity(Double(model.opening.map(PanelSlide.words) ?? 1))
            }
        }
        .scrollPosition($model.position)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { model.scrolled(to: $1) }
        .onChange(of: model.position.isPositionedByUser) { if $1 { model.isScrolled() } }
        .overlay { AssetEmptyStateView(model: model.list) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Assets")
        .accessibilityHint("Use arrow keys to select an asset. Space previews the selected assets. Drag an asset onto a page to place it.")
    }
}

/// A tile with what the pointer does to it.
private struct AssetTileButton: View {
    let tile: AssetTilesModel.Shown
    let model: AssetTilesModel

    var body: some View {
        AssetTileFace(content: tile.content, sourceIcon: model.sourceIcon)
            .contentShape(.rect)
            .gesture(clicks)
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { if !tile.isPencil(at: $0.location) { model.onOpen?() } })
            #if !os(macOS)
            .draggable(AssetDragItem(tile.id))
            #endif
            .accessibilityIdentifier("assets.\(tile.id.kind.rawValue).\(tile.index)")
            .accessibilityAction { model.click(tile.id.id) }
            .accessibilityAction(named: tile.content.isSelected ? "Remove from Selection" : "Add to Selection") { model.click(tile.id.id, .toggles) }
    }

    private var clicks: some Gesture {
        let click = TapGesture().onEnded { model.click(tile.id.id) }
        #if os(macOS)
        return TapGesture().modifiers(.shift).onEnded { model.click(tile.id.id, .extends) }
            .exclusively(before: TapGesture().modifiers(.command).onEnded { model.click(tile.id.id, .toggles) })
            .exclusively(before: click)
        #else
        return click
        #endif
    }
}

private struct AssetTileFace: View {
    let content: AssetTilesModel.Content
    let sourceIcon: ((AssetSource) -> CGImage?)?

    var body: some View {
        switch content {
        case .photo(let model): AssetPhotoTile(model: model, sourceIcon: sourceIcon).help(model.badges.help)
        case .text(let model): AssetTextCard(model: model, sourceIcon: sourceIcon).help(model.words.help)
        case .file(let model): AssetFileCard(model: model, sourceIcon: sourceIcon).help(model.words.help)
        }
    }
}

/// The heading of a group, the day or the first time with how many photos there are. It stays at the left edge while its group scrolls by. A click selects the group.
private struct AssetRunHeading: View {
    let run: AssetTileLayout.Run
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            let run = run
            (Text(run.label).fontWeight(.semibold).foregroundStyle(.secondary) + Text(verbatim: " · " + run.count).foregroundStyle(.tertiary))
                .font(.caption).lineLimit(1).fixedSize()
                .visualEffect { text, place in
                    text.offset(x: min(max(0, 2 - place.frame(in: .scrollView).minX), max(0, run.width - place.size.width)))
                }
                .frame(width: run.width, height: AssetTileLayout.Metrics.headings, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // VoiceOver goes from one group to the next by their headings.
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint("Selects the photos of this group.")
    }
}
