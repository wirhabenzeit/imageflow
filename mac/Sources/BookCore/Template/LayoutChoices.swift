// src/layouts.ts: which layouts a spread or page can switch to.

/// What a layout switch asks the planner for.
struct LayoutTarget {
    /// nil for the blank page, which only a page can have.
    var definition: String?
    /// The page that takes the layout; nil to lay out the whole spread.
    var page: PageSide?
    /// When both pages merge into a spread layout: whose values win.
    var side = PageSide.left
}

extension Template {
    /// `layoutChoices`: the layouts a spread can switch to, those with the same page footprint, within what the format
    /// and the position allow. `current` is always one.
    func isChoice(_ id: String, from current: String?, at index: Int, of count: Int) -> Bool {
        if let current, sameBytes(id, current) { return true }
        guard let next = layouts[id], format.fits(next.span) else { return false }
        let end = format.position(index, of: count).side
        // On facing pages a page layout is a choice only at an end of the book, on a side it allows.
        if next.span == .page && format.hasFacingPages { return end.map { next.sides?.contains($0) ?? true } ?? false }
        guard let span = current.flatMap({ layouts[$0] })?.span else { return true }
        // A spread layout in a format without facing pages may choose a page layout.
        if !format.fits(span) { return next.span == .page }
        // A page layout on facing pages, not shown as pages, may choose a spread layout between the ends.
        if span == .page && format.hasFacingPages { return end == nil && next.span == .spread }
        return next.span == span
    }

    /// `editorLayoutChoices` for one page of a full spread: page layouts that allow the side, and spread layouts.
    func isChoice(_ layout: Layout, forPage page: PageSide) -> Bool { layout.span == .spread || layout.sides?.contains(page) ?? true }

    /// `editorLayoutTarget` for one page of a full spread: a page layout splits the spread, a spread layout merges it.
    func target(_ definition: String, _ layout: Layout, page: PageSide) -> LayoutTarget {
        LayoutTarget(definition: definition, page: layout.span == .page ? page : nil, side: page)
    }
}
