import CoreGraphics

/// Where each sheet is in the sidebar's list. It follows from the shapes of the sheets and the width alone, so a drag can ask for any place, also for one that is not drawn.
struct SheetListLayout: Equatable {
    struct Row: Equatable {
        let y: CGFloat, height: CGFloat
        /// The picture, in the coordinates of the list.
        let art: CGRect
        var middle: CGFloat { y + height / 2 }
        var bottom: CGFloat { y + height }
    }
    enum Metrics {
        /// Beside a picture, and beside the highlight of a selected sheet.
        static let inset: CGFloat = 16, highlight: CGFloat = 10
        /// Above the first sheet and below the last.
        static let end: CGFloat = 10
        /// Of a row, above its picture and below it: a line of words, which a rail does not have.
        static let above: CGFloat = 6, words: CGFloat = 28, noWords: CGFloat = 6
    }

    let rows: [Row]
    let height: CGFloat
    let isCompact: Bool

    init(aspects: [CGFloat] = [], width: CGFloat = 0, isCompact: Bool = false) {
        self.isCompact = isCompact
        var y = Metrics.end
        let room = max(24, width - 2 * Metrics.inset), around = Metrics.above + (isCompact ? Metrics.noWords : Metrics.words)
        rows = aspects.map { given in
            let ratio = given.isFinite && given > 0 ? min(max(given, 0.45), 3.2) : 4 / 3
            // A sheet that is taller than wide is no taller than another is wide.
            let tall = min((room / ratio).rounded(), room), wide = ratio < 1 ? (tall * ratio).rounded() : room
            defer { y += tall + around }
            return Row(y: y, height: tall + around, art: CGRect(x: ((width - wide) / 2).rounded(), y: y + Metrics.above, width: wide, height: tall))
        }
        height = rows.isEmpty ? 0 : y + Metrics.end
    }

    /// The row at `y`; nil above the first and below the last.
    func row(at y: CGFloat) -> Int? {
        let next = firstRow { y < $0.bottom }
        return next < rows.count && y >= rows[next].y ? next : nil
    }
    /// How many rows have their middle above `y`: the gap that a sheet let go there goes into.
    func gap(at y: CGFloat) -> Int { firstRow { y < $0.middle } }
    func line(of gap: Int) -> CGFloat { gap < rows.count ? rows[gap].y : rows.last?.bottom ?? 0 }
    /// Those with a part between `top` and `bottom`, and `margin` more at either side.
    func rows(from top: CGFloat, to bottom: CGFloat, margin: Int = 0) -> Range<Int> {
        let first = firstRow { $0.bottom > top }, last = firstRow { $0.y >= bottom }, from = max(0, first - margin)
        return from..<max(from, min(rows.count, last + margin))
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

/// What a sheet does where it is let go.
enum SheetDrop: Equatable {
    case swap(PageHalf)
    case move(to: Int, gap: Int)
}

extension SheetListLayout {
    /// nil for nothing. Over the other page of its own picture the pages change places; anywhere else the sheet moves, unless one that has to stay is in the way.
    func drop(of source: Int, grabbed: PageHalf?, at point: CGPoint, canMove: (_ to: Int) -> Bool) -> SheetDrop? {
        if let grabbed, rows[source].art.contains(point) {
            let half: PageHalf = point.x < rows[source].art.midX ? .left : .right
            return half == grabbed ? nil : .swap(half)
        }
        let gap = gap(at: point.y), to = gap > source ? gap - 1 : gap
        return canMove(to) ? .move(to: to, gap: gap) : nil
    }
}
