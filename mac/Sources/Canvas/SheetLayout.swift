import CoreGraphics

/// Where the canvas puts its sheets: one below the other, or in a grid. Sheets of a row are top-aligned.
enum SheetLayout {
    static let padding: CGFloat = 24
    /// Above each sheet, and between two, is room for its caption.
    static let verticalPadding: CGFloat = 30, spacing: CGFloat = 30
    static let columnSpacing: CGFloat = 24

    /// `aspects`: width over height of each sheet. A hidden sheet has no place: an empty rectangle far off the canvas,
    /// since even an empty one meets what surrounds it.
    /// `integral`: whole heights, for an editor over the sheet. Returns the frames and the height of all.
    static func frames(aspects: [CGFloat], hidden: Set<Int> = [], columns: Int = 1, width: CGFloat, integral: Bool = false) -> (frames: [CGRect], height: CGFloat) {
        let columns = max(columns, 1)
        let exact = max((width - padding * 2 - CGFloat(columns - 1) * columnSpacing) / CGFloat(columns), 1)
        let cell = columns > 1 && integral ? exact.rounded(.down) : exact
        var frames: [CGRect] = []
        var y = verticalPadding, rowHeight: CGFloat = 0, column = 0
        for (index, aspect) in aspects.enumerated() {
            guard !hidden.contains(index) else {
                frames.append(CGRect(x: -100_000, y: y, width: 0, height: 0))
                continue
            }
            let natural = cell / aspect
            let height = integral ? natural.rounded() : natural
            frames.append(CGRect(x: padding + CGFloat(column) * (cell + columnSpacing), y: y, width: cell, height: height))
            rowHeight = max(rowHeight, height)
            column += 1
            if column == columns { (column, y, rowHeight) = (0, y + rowHeight + spacing, 0) }
        }
        if column > 0 { y += rowHeight } else if y > verticalPadding { y -= spacing }
        return (frames, max(y + verticalPadding, 1))
    }
}
