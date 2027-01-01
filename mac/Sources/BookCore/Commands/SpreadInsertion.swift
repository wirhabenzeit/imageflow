/// Where a new spread goes, and the name later operations of the batch can call it by: the fields `ref` and `after` of the
/// commands that make one.
struct SpreadInsertion {
    static let fields = [OperationShape.optional("ref", .id), OperationShape.optional("after", .nullable(.spread))]

    enum Place: Equatable {
        case first, last
        /// By ID or batch reference.
        case after(String)
    }
    let name: String?
    let place: Place

    /// `last`: where it goes if the operation does not say.
    init(_ given: NewSpreadPlace, otherwise last: Place = .last) throws {
        name = try given.name.map(Check.id.take)
        switch given.place {
        case nil: place = last
        case .first: place = .first
        case .after(let spread): place = .after(try Check.spread.take(spread))
        }
    }

    /// `insertionPosition` and `checkInsertion`: the position, or why a spread of this kind cannot go there.
    func position(for footprint: Sheet.Footprint, in run: CommandRun) throws -> Int {
        let position: Int, count = run.book.spreads.count
        func problem(_ position: Int) -> String? { run.format.insertionProblem(footprint, at: position, in: run.book.spreads) }
        switch place {
        case .first: position = 0
        case .after(let spread): position = try run.position(of: spread) + 1
        // In a book that has to close on a single page, the end is before that page.
        case .last: position = count > 0 && problem(count) != nil && problem(count - 1) == nil ? count - 1 : count
        }
        if let problem = problem(position) { throw CommandError("INVALID_POSITION", problem) }
        return position
    }
}

extension PrintFormat {
    /// `insertionProblem` of src/spread-order.ts: why no spread of this kind can go to `position`, 0 being before the
    /// first. Only a format with single pages at the ends restricts it: nothing goes before the opening page or after the
    /// closing one, and a page layout only becomes one of these two, if it is missing.
    func insertionProblem(_ footprint: Sheet.Footprint, at position: Int, in spreads: [Sheet]) -> String? {
        if !hasSingleEnds { return nil }
        // The only page of a book is its opening page.
        let opens = spreads.first?.footprint.span == .page
        let closes = spreads.count > 1 && spreads.last?.footprint.span == .page
        let isAtStart = position == 0, isAtEnd = position == spreads.count
        if footprint.span == .page {
            func allows(_ side: PageSide) -> Bool { footprint.sides?.contains(side) ?? true }
            if isAtStart && !opens && allows(.right) || isAtEnd && !spreads.isEmpty && !closes && allows(.left) { return nil }
            return "A page layout can only open or close this book on a side it allows."
        }
        if isAtStart { return "The book must open on a single right page, so nothing can go before " + (opens ? "it." : "its first spread.") }
        return isAtEnd && closes ? "The book must close on a single left page, so nothing can go after it." : nil
    }
}
