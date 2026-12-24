/// Where a spread can move in its book (`SpreadMoves` of src/spread-order.ts).
struct SheetMoves: Equatable {
    /// Whether any other place takes it.
    let isMovable: Bool
    let up: Bool, down: Bool
    /// To the first or last place, or the one next to it where a single page has to stay at that end.
    let start: Bool, end: Bool
}

extension PrintFormat {
    /// `spreadMoves`, for each spread. A spread that is where the format does not allow it may stay so, but no move may put
    /// another one there.
    ///
    /// Only the ends of a book have rules of their own, and a move shifts the spreads between its two places by one. So only
    /// the moved spread and the two at either end can come under another rule, and one place inside stands for all of them.
    func moves(of footprints: [Sheet.Footprint]) -> [SheetMoves] {
        let count = footprints.count
        func isAllowed(_ spread: Int, at place: Int) -> Bool { allows(footprints[spread].span, sides: footprints[spread].sides, at: place, of: count) }
        let isMisplaced = footprints.indices.map { !isAllowed($0, at: $0) }
        let ends = [0, 1, count - 2, count - 1].filter(footprints.indices.contains)
        func isValid(_ from: Int, _ to: Int) -> Bool {
            ([from] + ends).allSatisfy { spread in
                if isMisplaced[spread] { return true }
                if spread == from { return isAllowed(spread, at: to) }
                return isAllowed(spread, at: spread < from && spread >= to ? spread + 1 : spread > from && spread <= to ? spread - 1 : spread)
            }
        }
        return footprints.indices.map { from in
            func can(_ to: Int) -> Bool { footprints.indices.contains(to) && to != from && isValid(from, to) }
            /// Whether the nearest of these places that is allowed is another one than its own.
            func reaches(_ places: [Int]) -> Bool { places.first { $0 == from || isValid(from, $0) }.map { $0 != from } ?? false }
            return SheetMoves(isMovable: [0, 1, 2, count - 2, count - 1].contains(where: can), up: can(from - 1), down: can(from + 1),
                              start: reaches(count > 2 ? [0, 1] : [0]), end: reaches(count > 2 ? [count - 1, count - 2] : [count - 1]))
        }
    }
}
