/// The pages of a book's sheets, one after the other, for the arrow keys on the canvas (src/page-selection.ts).
public struct PageSteps: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        /// Its index in the list of sheets.
        public let sheet: Int
        /// The page of it, on a sheet with halves.
        public let side: PageSide?
        public init(sheet: Int, side: PageSide? = nil) { (self.sheet, self.side) = (sheet, side) }
    }
    /// The halves of each sheet that are pages, from left to right: none for the cover and in a book of single pages.
    public let halves: [[PageSide]]
    public init(halves: [[PageSide]]) { self.halves = halves }

    /// `pageSelectionSide`: a sheet with one half has that one selected, however it was reached.
    public func side(of sheet: Int, selected: PageSide?) -> PageSide? {
        guard halves.indices.contains(sheet) else { return nil }
        return halves[sheet].count == 2 ? selected : halves[sheet].first
    }
    /// The next page (`forward`) or the one before; nil at the end of the book.
    public func page(from place: Place, forward: Bool) -> Place? {
        guard halves.indices.contains(place.sheet) else { return nil }
        let own = halves[place.sheet]
        guard let side = side(of: place.sheet, selected: place.side) else {
            // A whole sheet is selected: its near page comes first.
            return forward && own.count == 2 ? Place(sheet: place.sheet, side: .right) : next(place.sheet, forward)
        }
        if own.count == 2, side == (forward ? .left : .right) { return Place(sheet: place.sheet, side: side.opposite) }
        return next(place.sheet, forward)
    }
    private func next(_ sheet: Int, _ forward: Bool) -> Place? {
        let to = sheet + (forward ? 1 : -1)
        return halves.indices.contains(to) ? Place(sheet: to, side: forward ? halves[to].first : halves[to].last) : nil
    }
    /// The sheet above or below.
    public func sheet(from sheet: Int, down: Bool) -> Place? {
        let to = sheet + (down ? 1 : -1)
        return halves.indices.contains(sheet) && halves.indices.contains(to) ? Place(sheet: to) : nil
    }
}
