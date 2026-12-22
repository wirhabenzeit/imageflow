/// `clear_page`: shows a blank page on one side of a facing sheet. What the page held stays in the spread. A spread that was
/// shown as a whole becomes two pages, so its other side shows what that page remembers, or is blank too.
///
/// The answer says that the page was cleared even if it was blank already.
struct ClearPage: BookCommand {
    static let name = "clear_page"
    static let shape = OperationShape([OperationShape.required("spread", .spread), OperationShape.required("page", .oneOf("left", "right"))])

    private let spread: String, page: PageSide
    init(_ fields: OperationFields) throws {
        spread = try fields.text("spread")
        guard let side = PageSide(rawValue: try fields.text("page")) else { throw CommandError(invalid: "The field page is no page.") }
        page = side
    }

    func run(in run: inout CommandRun) throws {
        let position = try run.position(of: spread), sheet = run.book.spreads[position]
        if run.format.position(position, of: run.book.spreads.count) != .spread {
            throw CommandError("INCOMPATIBLE_LAYOUT", "Blank pages require a full facing sheet.")
        }
        let change = try LayoutPlanner.plan(sheet.record.object, LayoutTarget(page: page), run.template.layouts, random: run.random)
        try run.save(change.spread, asSpreadAt: position)
        run.changed("Cleared " + page.rawValue + " page of " + sheet.id.text, [sheet.id], reflow: change.reflow)
    }
}
