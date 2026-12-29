import SwiftUI

/// The list of sheets in SwiftUI alone. Only the tiles in sight are made, each at the place that `SheetListLayout` has for it.
struct SheetListView: View {
    @Bindable var model: SheetListModel
    let pictures: Pictures
    @FocusState private var hasKeys: Bool
    @GestureState private var isDown = false

    var body: some View {
        ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(model.sheets[model.shown]) { sheet in
                    if let row = model.index(of: sheet.id).map({ model.layout.rows[$0] }) {
                        SheetTile(sheet: sheet, art: row.art.size, picture: pictures[sheet.id], isSelected: model.selection == sheet.id, hasKeys: hasKeys,
                                  isDragged: model.drag?.id == sheet.id, swap: model.drag?.id == sheet.id ? model.target?.half : nil)
                            .frame(width: model.layout.rows.isEmpty ? 0 : row.art.midX * 2, height: row.height)
                            .offset(y: row.y)
                            .transition(.identity)
                            .accessibilityAction { model.selection = sheet.id }
                    }
                }
                if case .move(_, let gap)? = model.target {
                    Capsule().fill(.tint).frame(height: 3).padding(.horizontal, 12).offset(y: model.layout.line(of: gap) - 1.5)
                        .shadow(color: .accentColor.opacity(0.4), radius: 3).allowsHitTesting(false)
                }
            }
            .frame(height: model.layout.height, alignment: .top)
            .frame(maxWidth: .infinity)
            .contentShape(.rect)
            // On the whole list and not on a tile: a tile that scrolls away is gone, and its drag with it.
            .gesture(drag)
            .simultaneousGesture(SpatialTapGesture().onEnded { hasKeys = true; model.click(at: $0.location) })
        }
        .scrollPosition($model.position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { model.scrolled(to: $1) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.resized(to: $0) }
        .background { TimelineView(.animation(paused: !model.isAtEdge)) { frame in Color.clear.onChange(of: frame.date) { model.tick($1) } } }
        .coordinateSpace(.named("list"))
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(DraggedPicture.space)).origin } action: { model.origin = $0 }
        .focusable().focusEffectDisabled().focused($hasKeys)
        .onKeyPress(.escape) { model.cancel() ? .handled : .ignored }
        .onKeyPress(.upArrow) { model.step(-1); return .handled }
        .onKeyPress(.downArrow) { model.step(1); return .handled }
        .onChange(of: isDown) { if !isDown { model.pointerLetGo() } }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("list"))
            .updating($isDown) { _, down, _ in down = true }
            .onChanged { hasKeys = true; model.dragged(from: $0.startLocation, to: $0.location) }
            .onEnded { _ in model.dropped() }
    }
}

extension SheetDrop {
    var half: PageHalf? { if case .swap(let half) = self { half } else { nil } }
}

private struct SheetTile: View {
    let sheet: Sheet, art: CGSize, picture: CGImage?
    let isSelected: Bool, hasKeys: Bool, isDragged: Bool
    let swap: PageHalf?

    var body: some View {
        VStack(spacing: 5) {
            SheetPicture(image: picture)
                .overlay { if sheet.swappable { Rectangle().fill(.black.opacity(0.12)).frame(width: 1) } }
                .opacity(isDragged ? 0.5 : 1)
                .overlay { if let swap { SwapMark().frame(width: art.width / 2).frame(maxWidth: .infinity, alignment: swap == .left ? .leading : .trailing) } }
                .frame(width: art.width, height: art.height)
                .shadow(color: .black.opacity(0.33), radius: 1.5, y: 0.5)
            Text(sheet.title).font(.subheadline.weight(.medium).monospacedDigit()).lineLimit(1).frame(height: 15)
                .foregroundStyle(isSelected && hasKeys ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        }
        .padding(.top, SheetListLayout.above).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { if isSelected { RoundedRectangle(cornerRadius: 8).fill(hasKeys ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)).padding(.horizontal, 10) } }
        .accessibilityElement(children: .ignore).accessibilityLabel(sheet.title).accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct SheetPicture: View {
    let image: CGImage?
    var body: some View {
        if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high).border(.separator, width: 0.5) } else { Rectangle().fill(.quaternary) }
    }
}

private struct SwapMark: View {
    var body: some View {
        Rectangle().fill(.tint.opacity(0.2)).strokeBorder(.tint, lineWidth: 2.5)
            .overlay { Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint).frame(width: 24, height: 24).background(.background, in: .circle) }
    }
}

/// What is under the pointer: over its own sheet the page that was grabbed, anywhere else the whole sheet.
/// It lies over the whole window, whose content is the coordinate space `space`: in the list, its pane would cut it off.
struct DraggedPicture: View {
    static let space = "window"
    let model: SheetListModel
    let pictures: Pictures

    var body: some View {
        if let drag = model.drag, let source = model.source {
            let art = model.layout.rows[source].art, home = CGPoint(x: art.minX, y: art.minY - model.offset)
            let at = drag.isReturning ? home : CGPoint(x: model.pointer.x - drag.grab.width, y: model.pointer.y - drag.grab.height)
            let half = art.offsetBy(dx: 0, dy: -model.offset).contains(model.pointer) ? drag.half : nil
            SheetPicture(image: pictures[drag.id]).frame(width: art.width, height: art.height)
                .mask(alignment: half == .right ? .trailing : .leading) { Rectangle().frame(width: half == nil ? art.width : art.width / 2) }
                .opacity(0.85).shadow(radius: 6, y: 2)
                .offset(x: model.origin.x + at.x, y: model.origin.y + at.y)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
