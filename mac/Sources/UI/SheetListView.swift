import ImageFlowBookCheck
import SwiftUI

/// The sheets in the sidebar, one below the other. Only the tiles in sight are made, each at the place that `SheetListLayout` has for it. On the Mac the view that hosts it has the
/// keys and the menus of the sheets.
struct SheetListView: View {
    @Bindable var model: SheetListModel
    @GestureState private var isDown = false
    @State private var size = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    private static let space = "sheets"

    var body: some View {
        ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(model.made) { tile in
                    let spot = model.spot(of: tile.index)
                    SheetTile(tile: tile, art: spot?.art ?? tile.row.art.size, model: model)
                        .frame(width: spot?.frame.width).frame(maxWidth: .infinity, alignment: .leading).frame(height: spot?.frame.height ?? tile.row.height)
                        // By where the list is drawn, which may not be scrolled to its new place yet.
                        .visualEffect { [y = spot?.frame.minY] tile, place in tile.offset(y: y.map { $0 - place.frame(in: .named(SidebarView.space)).minY } ?? 0) }
                        .offset(y: tile.row.y)
                        // One that comes into sight as the sheets are ordered anew comes from where it was.
                        .transition(.asymmetric(insertion: .offset(y: tile.slide), removal: .identity))
                }
                if case .move(_, let gap)? = model.target { InsertionLine(isCompact: model.isCompact).offset(y: model.layout.line(of: gap) - InsertionLine.height / 2) }
            }
            .frame(height: model.height, alignment: .top)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in later { model.resized(to: size, tiles: width) } }
            .contentShape(.rect)
            // On all the sheets and not on a tile: one that scrolls away is gone, and its drag with it.
            .gesture(drag)
            .simultaneousGesture(clicks)
        }
        .scrollClipDisabled(model.slide != nil)
        .scrollPosition($model.position)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { model.scrolled(to: $1) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarView.space)) } action: { frame in
            model.frame = frame
            size = frame.size
        }
        .overlay { if model.sheets.isEmpty { Text("No sheets").foregroundStyle(.secondary) } }
        .overlay(alignment: .topLeading) { DraggedSheet(model: model) }
        .background { TimelineView(.animation(paused: !model.isAtEdge)) { frame in Color.clear.onChange(of: frame.date) { _, now in later { model.tick(now) } } } }
        .coordinateSpace(.named(Self.space))
        // Between the list and the rail the tiles come from above the list, or go there.
        .clipShape(Rectangle().inset(by: model.slide == nil ? 0 : -1000))
        .onChange(of: isDown) { if !isDown { model.letGo() } }
        .onChange(of: reducesMotion, initial: true) { model.reducesMotion = reducesMotion }
        .onChange(of: hasVoiceOver, initial: true) { model.makesAll = hasVoiceOver }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sheets")
        .accessibilityHint("Use arrow keys to select a sheet. Option-Command-Up or Down moves it. Option-Command-Left, Right or S swaps its pages. Command-Z undoes; Shift-Command-Z redoes.")
    }

    /// Once the views are up to date: what scrolls the list must not run within their update (`SheetListModel.scroll`).
    private func later(_ work: @escaping @MainActor () -> Void) { Task { @MainActor in work() } }

    private var drag: some Gesture {
        #if os(macOS)
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($isDown) { _, down, _ in down = true }
            .onChanged { model.dragged(from: $0.startLocation, to: $0.location) }
            .onEnded { _ in model.dropped() }
        #else
        // A finger that moves at once scrolls.
        LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($isDown) { step, down, _ in if case .second = step { down = true } }
            .onChanged { if case .second(_, let drag?) = $0 { model.dragged(from: drag.startLocation, to: drag.location) } }
            .onEnded { _ in model.dropped() }
        #endif
    }

    private var clicks: some Gesture {
        func click(_ point: CGPoint, _ kind: SheetListModel.Click) { if let row = model.layout.row(at: point.y) { model.click(row, kind) } }
        let plain = SpatialTapGesture().onEnded { click($0.location, .only) }
        #if os(macOS)
        return SpatialTapGesture().modifiers(.shift).onEnded { click($0.location, .extends) }
            .exclusively(before: SpatialTapGesture().modifiers(.command).onEnded { click($0.location, .toggles) })
            .exclusively(before: plain)
        #else
        return plain
        #endif
    }
}

private struct InsertionLine: View {
    static let height: CGFloat = 3
    let isCompact: Bool
    var body: some View {
        Capsule().fill(.tint).frame(height: Self.height).padding(.horizontal, isCompact ? 6 : 12)
            .shadow(color: .accentColor.opacity(0.4), radius: 3).allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct SheetTile: View {
    let tile: SheetListModel.Made
    let art: CGSize
    let model: SheetListModel
    #if os(macOS)
    @Environment(\.controlActiveState) private var window
    #endif

    private typealias Metrics = SheetListLayout.Metrics
    private var sheet: SheetListModel.Sheet { tile.sheet }
    private var mark: BookCheckRow.Level? { model.marks[sheet.id] }
    private var isSelected: Bool { model.selection.contains(sheet.id) }
    /// The keys go to the list, of the window that has them.
    private var isEmphasized: Bool {
        #if os(macOS)
        isSelected && model.hasKeys && window == .key
        #else
        isSelected
        #endif
    }

    var body: some View {
        let isDragged = model.drag?.id == sheet.id, opening = model.slide?.opening ?? (model.isCompact ? 0 : 1)
        VStack(spacing: 5) {
            SheetPicture(item: sheet.item, isNear: tile.isNear, isFolded: sheet.isSwappable)
                .opacity(isDragged ? 0.5 : 1)
                .overlay { if isDragged, case .swap(let half)? = model.target { SwapMark().frame(width: art.width / 2).frame(maxWidth: .infinity, alignment: half == .left ? .leading : .trailing) } }
                .overlay(alignment: .topTrailing) { if opening < 1, let mark { MarkDot(level: mark).overlay { Circle().strokeBorder(.white.opacity(0.8)) }.padding(3).opacity(1 - opening) } }
                .frame(width: art.width, height: art.height)
                .shadow(color: .black.opacity(0.33), radius: 1.5, y: 0.5)
            if opening > 0 {
                words.frame(minHeight: 15).padding(.horizontal, Metrics.inset)
                    // As wide as they will be, so that they are not cut anew with each step.
                    .frame(width: model.slide?.width).frame(width: model.slide == nil ? nil : 0, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(PanelSlide.words(at: opening))
                    // On the way they take no room: the row of the rail has none for them, and would push the picture up.
                    .frame(height: model.slide == nil ? nil : 0, alignment: .top)
            }
        }
        .padding(.top, Metrics.above)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { if isSelected { RoundedRectangle(cornerRadius: 5).fill(Color.selectionGround(isEmphasized: isEmphasized)).padding(.horizontal, Metrics.highlight) } }
        // A rail has no words.
        .help(model.isCompact ? sheet.spoken : "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sheet.spoken + (mark.map { $0 == .error ? ", has errors" : ", has warnings" } ?? ""))
        .accessibilityHint(model.hint(for: sheet, at: tile.index))
        .accessibilityIdentifier("sidebar.sheet.\(tile.index)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.click(tile.index) }
        .accessibilityActions {
            ForEach(sheet.actions, id: \.title) { action in Button(action.title) { model.onAction(action.command, sheet.id) } }
            if model.selectsSeveral, !sheet.isCover, !isSelected || model.isGroup { Button(isSelected ? "Remove from Selection" : "Add to Selection") { model.click(tile.index, .toggles) } }
        }
    }

    private var words: some View {
        HStack(spacing: 5) {
            if let mark { MarkDot(level: mark) }
            Text(sheet.pages).fontWeight(.medium).monospacedDigit().foregroundStyle(isEmphasized ? AnyShapeStyle(.white) : AnyShapeStyle(.primary)).layoutPriority(1)
            if !sheet.name.isEmpty { Text(sheet.name).foregroundStyle(isEmphasized ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary)) }
            Spacer(minLength: 0)
        }
        .font(.subheadline).lineLimit(1)
    }
}

/// Something the Book check found.
private struct MarkDot: View {
    let level: BookCheckRow.Level
    var body: some View { Circle().fill(level == .error ? .red : .orange).frame(width: 7, height: 7) }
}

/// The preview of a sheet, or a sign while there is none. A new preview takes the place of the old one once it is decoded, so nothing flashes.
struct SheetPicture: View {
    let item: SheetItem
    var isNear = true, isFolded = false
    @State private var kept: (id: UUID, image: CGImage)?
    @State private var hasFailed = false

    private var image: CGImage? {
        if let kept, kept.id == item.id { return kept.image }
        return SidebarThumbnailStore.shared.cachedImage(for: item.id) ?? (item.isReadable ? kept?.image : nil)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                if isFolded { Rectangle().fill(.black.opacity(0.12)).frame(width: 1) }
            } else {
                Rectangle().fill(.background).overlay { Rectangle().fill(.quaternary) }
                Image(systemName: hasFailed ? "exclamationmark.triangle" : "photo.on.rectangle.angled").resizable().scaledToFit().frame(maxWidth: 24, maxHeight: 24).foregroundStyle(.tertiary)
            }
        }
        // A page may be as light, or as dark, as what is behind it.
        .overlay { Rectangle().strokeBorder(.separator, lineWidth: 0.5) }
        .task(id: Wanted(id: item.id, isNear: isNear)) {
            guard isNear else { return }
            let store = SidebarThumbnailStore.shared
            if image == nil { store.blankedTiles += 1 }
            await store.prepare(item)
            guard !Task.isCancelled else { return }
            hasFailed = store.hasFailed(item.id)
            if let image = store.cachedImage(for: item.id) { kept = (item.id, image) }
        }
    }
    private struct Wanted: Hashable { let id: UUID, isNear: Bool }
}

private struct SwapMark: View {
    var body: some View {
        Rectangle().fill(.tint.opacity(0.2)).strokeBorder(.tint, lineWidth: 2.5)
            .overlay { Image(systemName: "arrow.left.arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint).frame(width: 24, height: 24).background(.background, in: .circle) }
    }
}

/// The picture under the pointer. It stays whole within the list, and pales where letting go does nothing because it is outside.
private struct DraggedSheet: View {
    let model: SheetListModel

    var body: some View {
        if let dragged = model.dragged {
            let size = dragged.frame.size, half = dragged.half
            SheetPicture(item: dragged.sheet.item).frame(width: size.width, height: size.height)
                .mask(alignment: half == .right ? .trailing : .leading) { Rectangle().frame(width: half == nil ? size.width : size.width / 2) }
                .shadow(radius: 6, y: 2)
                .opacity(dragged.isInside ? 0.85 : 0.35)
                .offset(x: dragged.frame.minX, y: dragged.frame.minY)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
