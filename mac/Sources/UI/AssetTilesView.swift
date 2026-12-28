import SwiftUI

/// The tiles of the asset strip in one row that scrolls sideways, with the headings of their groups. Only the tiles in sight are made (`AssetTilesModel`), each at the place that
/// `AssetTileLayout` has for it.
public struct AssetTilesView: View {
    @Bindable var model: AssetTilesModel

    public init(model: AssetTilesModel) { self.model = model }

    public var body: some View {
        let layout = model.layout
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(.rect).frame(width: layout.width).frame(maxHeight: .infinity)
                    .onTapGesture { model.clickBeside() }
                    .accessibilityHidden(true)
                ForEach(model.shown) { tile in
                    AssetTileButton(tile: tile, model: model)
                        .frame(width: tile.place.width, height: layout.tileHeight)
                        .offset(x: tile.place.x, y: layout.top)
                }
                ForEach(layout.runs, id: \.section) { run in
                    AssetRunHeading(run: run) { model.selectSection(run.section) }.offset(x: run.x)
                }
            }
        }
        .scrollPosition($model.position)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { model.scrolled(to: $1) }
        .onChange(of: model.position.isPositionedByUser) { if $1 { model.isScrolled() } }
        .modifier(AssetTileDrags(model: model))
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
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { if !isPencil($0.location) { model.onOpen?() } })
            .modifier(AssetTileDrag(id: tile.id))
            .accessibilityIdentifier("assets.\(tile.id.kind.rawValue).\(tile.index)")
            .accessibilityAction { model.click(tile.id.id) }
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

    private func isPencil(_ place: CGPoint) -> Bool {
        if case .text(let card) = tile.content { card.parts.frames["edit"]?.contains(place) == true } else { false }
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
                .font(.system(size: 10)).lineLimit(1).fixedSize()
                .visualEffect { text, place in
                    text.offset(x: min(max(0, 2 - place.frame(in: .scrollView).minX), max(0, run.width - place.size.width)))
                }
                .frame(width: run.width, height: AssetTileLayout.Metrics.headings, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A tile of the selection takes all of it along, any other goes alone and leaves the selection as it is.
private struct AssetTileDrag: ViewModifier {
    let id: AssetTilesModel.Key

    func body(content: Content) -> some View {
        #if os(macOS)
        content.draggable(containerItemID: id)
        #else
        content.draggable(AssetDragItem(id))
        #endif
    }
}

private struct AssetTileDrags: ViewModifier {
    let model: AssetTilesModel

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .dragContainer(for: AssetDragItem.self) { ids in ids.map(AssetDragItem.init) }
            .dragContainerSelection(model.selectedKeys)
            .dragConfiguration(DragConfiguration(allowMove: false))
            .dragPreviewsFormation(.stack)
            .onDragSessionUpdated { session in
                switch session.phase {
                case .initial, .active: model.onDragging?(true)
                default: model.onDragging?(false)
                }
            }
        #else
        content
        #endif
    }
}
