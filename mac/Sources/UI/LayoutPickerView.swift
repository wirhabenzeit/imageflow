import SwiftUI

/// The layouts a sheet can switch to: each tile shows the sheet in that layout, and a click switches to it. A rail has one column without labels.
public struct LayoutPickerView: View {
    let model: LayoutPickerModel
    let isCompact: Bool
    let slide: PanelSlide?

    /// `slide`: while the Inspector turns into a rail or back.
    public init(model: LayoutPickerModel, isCompact: Bool = false, slide: PanelSlide? = nil) { (self.model, self.isCompact, self.slide) = (model, isCompact, slide) }

    // A label is as wide as its tile: larger still, no more than a letter of it would be left.
    public var body: some View { LayoutChoices(model: model, isCompact: isCompact, slide: slide).compactTextSize() }
}

private struct LayoutChoices: View {
    let model: LayoutPickerModel
    let isCompact: Bool
    let slide: PanelSlide?
    /// A line of a label as it is drawn here. It grows with the text size the reader chose, and it is taller at every size where one of the reader's languages has tall letters, as Thai
    /// and Arabic have, whatever the language of the label.
    @State private var labelHeight = LayoutGrid.labelHeight

    init(model: LayoutPickerModel, isCompact: Bool, slide: PanelSlide?) { (self.model, self.isCompact, self.slide) = (model, isCompact, slide) }

    var body: some View {
        let state = model.state
        if state.choices.isEmpty {
            Text(isCompact || state.spreadId.isEmpty ? "" : "No layouts for this page").font(.subheadline).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, minHeight: 40)
        } else {
            LayoutGrid(choices: state.choices, isCompact: isCompact, labelHeight: labelHeight, slide: slide) {
                ForEach(state.choices) { choice in
                    let (look, image) = model.look(of: choice.id)
                    LayoutTile(choice: choice, isCurrent: choice.id == state.current, look: look, image: image, opening: slide?.opening ?? (isCompact ? 0 : 1), labelHeight: labelHeight) { model.choose(choice) }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.width = $0 }
            .background { Text(" ").font(.caption).fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { labelHeight = $0 } }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Page layouts")
        }
    }
}

/// Four columns, of which a spread takes two, as it is twice as wide as a page; fewer in a narrow pane. A spread that no longer fits a row begins the next one, and all tiles of a row
/// are as tall as its tallest, so that their labels are in one line.
public struct LayoutGrid: Layout {
    public struct Tile: Equatable {
        public let span: Int, row: Int
        public let frame: CGRect
    }
    /// The room for the ring around the current layout.
    static let inset: CGFloat = 4
    static let labelSpacing: CGFloat = 4
    /// A line of the caption style at the default text size, in a language without tall letters: what the picker takes until it has measured its own.
    #if os(macOS)
    public static let labelHeight: CGFloat = 13
    #else
    public static let labelHeight: CGFloat = 16
    #endif
    private static let spacing: CGFloat = 4, minimumTileWidth: CGFloat = 64

    let choices: [LayoutChoice]
    let isCompact: Bool
    let labelHeight: CGFloat
    let slide: PanelSlide?
    /// `slide`: between the rail and the grid each tile goes from its place in the one to that in the other.
    public init(choices: [LayoutChoice], isCompact: Bool, labelHeight: CGFloat = LayoutGrid.labelHeight, slide: PanelSlide? = nil) {
        (self.choices, self.isCompact, self.labelHeight, self.slide) = (choices, isCompact, labelHeight, slide)
    }
    /// What the grid has beside it in the Inspector: the previews begin where the words do, with the ring of the current one around them.
    static let beside = PanelMetrics.inset - inset

    private var margin: CGFloat { isCompact ? 13 : 0 }

    public func columns(width: CGFloat) -> Int {
        let fitting = Int((max(0, width - 2 * margin) + Self.spacing) / (Self.minimumTileWidth + Self.spacing))
        return isCompact ? 1 : fitting >= 3 ? 4 : max(1, fitting)
    }

    /// Where each choice is, in their order.
    public func tiles(width: CGFloat) -> [Tile] { arranged(width: width).tiles }
    private func arranged(width: CGFloat) -> (tiles: [Tile], height: CGFloat) {
        guard let slide else {
            let tiles = tilesAtRest(width: width)
            return (tiles, (tiles.last?.frame.maxY ?? 0) + margin)
        }
        func look(_ isCompact: Bool, _ width: CGFloat) -> (tiles: [Tile], height: CGFloat) { Self(choices: choices, isCompact: isCompact, labelHeight: labelHeight).arranged(width: width) }
        let edge = slide.railEdge - Self.beside, rail = look(true, width + Self.beside - edge), full = look(false, width)
        let tiles = zip(rail.tiles, full.tiles).map { Tile(span: $1.span, row: $1.row, frame: $0.frame.offsetBy(dx: edge, dy: 0).blended(with: $1.frame, slide.opening)) }
        return (tiles, slide.between(rail.height, full.height))
    }
    private func tilesAtRest(width: CGFloat) -> [Tile] {
        let columns = columns(width: width)
        let unit = max(24, ((max(0, width - 2 * margin) - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down))
        var tiles: [Tile] = [], row: [Tile] = [], used = 0, top = margin
        func endRow() {
            let height = row.map(\.frame.height).max() ?? 0
            tiles += row.map { Tile(span: $0.span, row: $0.row, frame: CGRect(x: $0.frame.minX, y: top, width: $0.frame.width, height: height)) }
            top += height + Self.spacing
            (row, used) = ([], 0)
        }
        for choice in choices {
            let span = isCompact || choice.span != .spread ? 1 : min(2, columns)
            if used + span > columns { endRow() }
            let width = unit * CGFloat(span) + Self.spacing * CGFloat(span - 1)
            let ratio = choice.aspectRatio.isFinite && choice.aspectRatio > 0 ? choice.aspectRatio : 1
            let height = 2 * Self.inset + max(1, width - 2 * Self.inset) / ratio + (isCompact ? 0 : Self.labelSpacing + labelHeight)
            row.append(Tile(span: span, row: (tiles.last?.row ?? -1) + 1, frame: CGRect(x: margin + CGFloat(used) * (unit + Self.spacing), y: 0, width: width, height: height.rounded(.up))))
            used += span
        }
        endRow()
        return tiles
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 228
        return CGSize(width: width, height: arranged(width: width).height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, tile) in zip(subviews, tiles(width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + tile.frame.minX, y: bounds.minY + tile.frame.minY), proposal: ProposedViewSize(tile.frame.size))
        }
    }
}

private struct LayoutTile: View {
    let choice: LayoutChoice
    let isCurrent: Bool
    let look: LayoutPickerModel.Look
    let image: CGImage?
    /// 0 in a rail, without a label; 1 in the grid.
    let opening: CGFloat
    let labelHeight: CGFloat
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            if opening > 0 {
                Text(choice.label).font(.caption).lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(!choice.allowed ? .tertiary : isCurrent ? .primary : .secondary)
            }
        }
        .buttonStyle(LayoutTileStyle(isCurrent: isCurrent, isAllowed: choice.allowed, look: look, image: image, opening: opening, labelHeight: labelHeight))
        .disabled(!choice.allowed)
        // The label is cut to one line, and a rail has none.
        .help(choice.consequence.isEmpty ? choice.label : choice.label + "\n" + choice.consequence)
        .accessibilityLabel(choice.label + (isCurrent ? ", current layout" : choice.allowed ? "" : ", not available"))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// The preview above the label, with the ring of the current layout, and a shade while it is pressed.
private struct LayoutTileStyle: ButtonStyle {
    let isCurrent: Bool, isAllowed: Bool
    let look: LayoutPickerModel.Look
    let image: CGImage?
    let opening: CGFloat
    let labelHeight: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: LayoutGrid.labelSpacing * opening) {
            preview
                .background {
                    let ring = RoundedRectangle(cornerRadius: 5)
                    ring.fill(.quaternary).opacity(configuration.isPressed && !isCurrent ? 1 : 0).padding(-2.5)
                    if isCurrent { ring.stroke(Color.accentColor, lineWidth: 2).padding(-2.5) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if opening > 0 { configuration.label.frame(height: labelHeight * opening).padding(.horizontal, 1 - LayoutGrid.inset).opacity(PanelSlide.words(at: opening)) }
        }
        .padding(LayoutGrid.inset)
        .contentShape(.rect)
    }

    @ViewBuilder private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        if let image {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .clipShape(shape).overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
                .opacity(isAllowed ? 1 : 0.45)
        } else if look == .empty {
            Color.clear
        } else {
            shape.fill(.quaternary.opacity(0.6)).overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
                .overlay { Image(systemName: "square.grid.2x2").font(.title2).foregroundStyle(.tertiary) }
        }
    }
}
