import Foundation

/// What is in the middle of the asset strip, said by the asset and not by a distance: the tiles have other widths at another height,
/// and other places in the compact row, where no groups part them.
struct AssetStripCentre: Equatable {
    let id: String
    /// How far across the tile the middle is, from 0 to 1.
    let fraction: CGFloat
    /// The points from the tile's edge to the middle, where that is in a gap: gaps keep their width. Negative before the tile.
    let beyond: CGFloat

    /// The tile at `middle`, or the nearest one; nil without tiles.
    init?(at middle: CGFloat, of tiles: [(id: String, span: ClosedRange<CGFloat>)]) {
        func away(_ span: ClosedRange<CGFloat>) -> CGFloat { middle - min(max(middle, span.lowerBound), span.upperBound) }
        guard let nearest = tiles.min(by: { abs(away($0.span)) < abs(away($1.span)) }) else { return nil }
        let width = nearest.span.upperBound - nearest.span.lowerBound
        id = nearest.id
        beyond = away(nearest.span)
        fraction = width > 0 ? (middle - beyond - nearest.span.lowerBound) / width : 0.5
    }

    /// How far to scroll so that this is in the middle again, now that its tile has the place `tile`; as near as the ends of the list allow.
    func offset(tile: ClosedRange<CGFloat>, viewport: CGFloat, content: CGFloat) -> CGFloat {
        let middle = tile.lowerBound + fraction * (tile.upperBound - tile.lowerBound) + beyond
        return min(max(0, content - viewport), max(0, middle - viewport / 2))
    }
}
