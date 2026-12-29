import CoreGraphics

/// Where every tile of the asset strip is, in one row. It follows from the height and the shapes of the photos alone, so that the strip makes only the tiles in sight, and knows where
/// it has to scroll before any of them is drawn.
public struct AssetTileLayout: Equatable, Sendable {
    public struct Tile: Equatable, Sendable {
        public let x: CGFloat, width: CGFloat
        public var span: ClosedRange<CGFloat> { x...(x + width) }
    }
    /// The tiles under one heading.
    public struct Run: Equatable, Sendable {
        public let section: Int
        public let label: String, count: String
        public let x: CGFloat, width: CGFloat
    }

    enum Metrics {
        /// Room for the scroller below the tiles, so that it never covers them.
        static let scroller: CGFloat = 13
        static let compactInset: CGFloat = 4
        /// The band above the tiles for the headings of groups.
        static let headings: CGFloat = 18
        /// The narrowest a photo gets, as a part of its height.
        static let narrowest: CGFloat = 0.8
        /// A text is as wide at every height: a taller card shows more of it.
        static let textWidth: CGFloat = 220
        static let fileWidth: CGFloat = 148
        /// The tiles begin where the first control of the header does.
        static let side: CGFloat = 12
        static let spacing: CGFloat = 10
        /// Between two groups.
        static let afterGroup: CGFloat = 8, beforeGroup: CGFloat = 24
    }

    /// In the order of the list, whatever their groups.
    public private(set) var tiles: [Tile] = []
    public private(set) var runs: [Run] = []
    /// Of all of it.
    public private(set) var width: CGFloat = 0
    /// Of a tile, and where the tiles begin below the header.
    public private(set) var tileHeight: CGFloat = 0, top: CGFloat = 0

    public init() {}

    /// `scroller`: the height of a scroller that is always shown, 0 where it only comes with a scroll.
    public init(_ sections: [AssetStripModel.Section], height: CGFloat, scroller: CGFloat = 0, isCompact: Bool, isGrouped: Bool) {
        let band = isGrouped ? Metrics.headings : 0
        top = band + (isCompact ? Metrics.compactInset : 0)
        tileHeight = max(36, height - top - max(scroller, isCompact ? Metrics.compactInset : Metrics.scroller)).rounded(.down)
        tiles.reserveCapacity(sections.reduce(0) { $0 + $1.assets.count })
        var x: CGFloat = 0
        for (index, section) in sections.enumerated() {
            x += index == 0 || section.label == nil ? Metrics.side : Metrics.beforeGroup
            let start = x
            for (n, asset) in section.assets.enumerated() {
                if n > 0 { x += Metrics.spacing }
                let width = width(of: asset)
                tiles.append(Tile(x: x, width: width))
                x += width
            }
            if isGrouped, let label = section.label { runs.append(Run(section: index, label: label, count: section.count ?? "", x: start, width: x - start)) }
            x += index == sections.count - 1 ? Metrics.side : Metrics.afterGroup
        }
        width = x
    }

    /// A photo has the shape of its picture, within bounds, and is filled by it.
    private func width(of asset: AssetStripModel.Asset) -> CGFloat {
        switch asset {
        case .text: Metrics.textWidth
        case .file: Metrics.fileWidth
        case .photo(let photo): max(tileHeight * Metrics.narrowest, (tileHeight * min(2.2, max(0.6, photo.aspectRatio ?? 1.4))).rounded())
        }
    }

    /// The tiles that have a part in `span`.
    public func tiles(in span: ClosedRange<CGFloat>) -> Range<Int> {
        let from = firstIndex { $0.x + $0.width > span.lowerBound }, to = firstIndex { $0.x >= span.upperBound }
        return from..<max(from, to)
    }
    /// `isPast`: false for the tiles up to some place, and true from there on.
    private func firstIndex(where isPast: (Tile) -> Bool) -> Int {
        var low = 0, high = tiles.count
        while low < high {
            let middle = (low + high) / 2
            if isPast(tiles[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    /// `point`: from the upper left corner of all of it.
    public func tile(at point: CGPoint) -> Int? {
        guard point.y >= top, point.y < top + tileHeight else { return nil }
        return tiles(in: point.x...point.x).first
    }

    /// The farthest that a strip as wide as this can be scrolled.
    public func farthest(in viewport: CGFloat) -> CGFloat { max(0, width - viewport) }
}
