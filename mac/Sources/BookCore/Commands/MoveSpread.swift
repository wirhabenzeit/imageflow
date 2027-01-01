/// `move_spread`: puts a spread after another one, or first.
struct MoveSpread: OperationCommand {
    static let shape = OperationShape([OperationShape.required("spread", .spread), OperationShape.required("after", .nullable(.spread))])

    private let spread: String, after: String?
    init(_ spread: ExactString, after other: ExactString?) throws {
        self.spread = try Check.spread.take(spread)
        after = try other.map(Check.spread.take)
    }

    func run(in run: inout CommandRun) throws {
        let from = try run.position(of: spread), previous = try after.map(run.position)
        let to = previous.map { $0 < from ? $0 + 1 : $0 } ?? 0
        if to == from { return }
        // Only the positions between the two places get another spread. One that was misplaced already may stay so.
        let spreads = run.book.spreads, format = run.format
        func isAllowed(_ sheet: Sheet, at position: Int) -> Bool { format.allows(sheet.footprint.span, sides: sheet.footprint.sides, at: position, of: spreads.count) }
        for position in min(from, to)...max(from, to) {
            let old = position == to ? from : from < to ? position + 1 : position - 1
            if !isAllowed(spreads[old], at: position) && isAllowed(spreads[old], at: old) {
                throw CommandError("INVALID_POSITION", "This move would put a spread where " + format.label + " does not allow it: the book must open on a single "
                    + "right page and close on a single left page, with full spreads between them. Spreads cannot move into or out of those ends.")
            }
        }
        run.moveSpread(from: from, to: to)
        run.changed("Moved spread " + spreads[from].id.text, [spreads[from].id], reflow: true)
    }
}
