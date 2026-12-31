import CoreGraphics

/// Where the canvas puts its sheets: one below the other, or in a grid. Sheets of a row are top-aligned.
public enum SheetLayout {
    public static let padding: CGFloat = 24
    /// Above each sheet, and between two, is room for its caption.
    public static let verticalPadding: CGFloat = 30, spacing: CGFloat = 30
    public static let columnSpacing: CGFloat = 24

    /// `aspects`: width over height of each sheet. A hidden sheet has no place: an empty rectangle far off the canvas,
    /// since even an empty one meets what surrounds it.
    /// Returns the frames and the height of all.
    public static func frames(aspects: [CGFloat], hidden: Set<Int> = [], columns: Int = 1, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let columns = max(columns, 1)
        let cell = max((width - padding * 2 - CGFloat(columns - 1) * columnSpacing) / CGFloat(columns), 1)
        var frames: [CGRect] = []
        var y = verticalPadding, rowHeight: CGFloat = 0, column = 0
        for (index, aspect) in aspects.enumerated() {
            guard !hidden.contains(index) else {
                frames.append(CGRect(x: -100_000, y: y, width: 0, height: 0))
                continue
            }
            let height = cell / aspect
            frames.append(CGRect(x: padding + CGFloat(column) * (cell + columnSpacing), y: y, width: cell, height: height))
            rowHeight = max(rowHeight, height)
            column += 1
            if column == columns { (column, y, rowHeight) = (0, y + rowHeight + spacing, 0) }
        }
        if column > 0 { y += rowHeight } else if y > verticalPadding { y -= spacing }
        return (frames, max(y + verticalPadding, 1))
    }
}
