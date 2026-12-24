/// One page of a sheet, in millimetres from the left edge of the sheet's bleed (`SheetPage` of src/format.ts).
public struct SheetPage: Equatable, Sendable {
    /// nil for the only page of a format without facing pages.
    public let side: PageSide?
    /// Where the page as it is cut begins.
    public let trimX: Double
    public let safeLeft: Double, safeRight: Double
    /// The part of the sheet that its PDF page shows.
    public let bleedX: Double, bleedWidth: Double
}

extension PrintFormat {
    /// `sheetPages`, from left to right; none for a format that cannot be printed.
    public var sheetPages: [SheetPage] {
        guard let geometry else { return [] }
        let bleed = geometry.bleed, safe = geometry.safe
        let first = SheetPage(side: hasFacingPages ? .left : nil, trimX: bleed.left, safeLeft: safe.left, safeRight: safe.right, bleedX: 0, bleedWidth: geometry.pageWidth)
        if !hasFacingPages { return [first] }
        // The insets are those of the left page, so on the right page they change places.
        let fold = bleed.left + geometry.trimWidth
        return [first, SheetPage(side: .right, trimX: fold, safeLeft: safe.right, safeRight: safe.left, bleedX: fold - bleed.right, bleedWidth: geometry.pageWidth)]
    }
}

extension PageSequence.Entry {
    /// `pagesText`: "Pages 3–4" or "Page 3".
    var text: String { (pages.count > 1 ? "Pages " : "Page ") + label }
}
