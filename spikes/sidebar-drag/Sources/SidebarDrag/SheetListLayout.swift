import CoreGraphics

/// Where each sheet is in the list. All places are worked out from the shapes of the sheets and the width, so a drag can ask for any of them, also for one that is not drawn.
struct SheetListLayout: Equatable {
    struct Row: Equatable {
        let y: CGFloat, height: CGFloat
        /// The picture, in the coordinates of the list.
        let art: CGRect
        var middle: CGFloat { y + height / 2 }
    }
    static let inset: CGFloat = 16, above: CGFloat = 6, below: CGFloat = 28

    let rows: [Row]
    let height: CGFloat

    init(aspects: [CGFloat], width: CGFloat) {
        var y: CGFloat = 0
        let room = max(24, width - 2 * Self.inset)
        rows = aspects.map { given in
            let ratio = given.isFinite && given > 0 ? min(max(given, 0.45), 3.2) : 4 / 3
            let tall = min((room / ratio).rounded(), room), wide = ratio < 1 ? (tall * ratio).rounded() : room
            defer { y += tall + Self.above + Self.below }
            return Row(y: y, height: tall + Self.above + Self.below, art: CGRect(x: (width - wide) / 2, y: y + Self.above, width: wide, height: tall))
        }
        height = y
    }

    /// How many rows have their middle above `y`: the gap that a sheet let go there goes into.
    func gap(at y: CGFloat) -> Int { firstRow { y < $0.middle } }
    func row(at y: CGFloat) -> Int? {
        let next = firstRow { y < $0.y + $0.height }
        return y >= 0 && next < rows.count ? next : nil
    }
    func line(of gap: Int) -> CGFloat { gap < rows.count ? rows[gap].y : height }
    /// Those in sight and a few around them.
    func rows(from top: CGFloat, to bottom: CGFloat, margin: Int = 3) -> Range<Int> {
        let first = firstRow { $0.y + $0.height > top }, last = firstRow { $0.y >= bottom }
        return max(0, first - margin)..<max(max(0, first - margin), min(rows.count, last + margin))
    }

    private func firstRow(where holds: (Row) -> Bool) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let middle = (low + high) / 2
            if holds(rows[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

enum PageHalf: Equatable { case left, right }
enum SheetDrop: Equatable {
    case swap(PageHalf)
    case move(to: Int, gap: Int)
}

extension SheetListLayout {
    /// What a drag of `source` does at `point` of the list; nil for nothing. As `ThumbnailSidebar.dropTarget`: over the other page of its own picture the pages change places, anywhere
    /// else the sheet moves, unless a sheet that has to stay is in the way.
    func drop(of source: Int, grabbed: PageHalf?, at point: CGPoint, movable: [Bool]) -> SheetDrop? {
        if let grabbed, rows[source].art.contains(point) {
            let side: PageHalf = point.x < rows[source].art.midX ? .left : .right
            return side == grabbed ? nil : .swap(side)
        }
        let gap = gap(at: point.y), to = gap > source ? gap - 1 : gap
        guard to != source, movable[min(source, to)...max(source, to)].allSatisfy({ $0 }) else { return nil }
        return .move(to: to, gap: gap)
    }
}
