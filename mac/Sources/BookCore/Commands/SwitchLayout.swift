/// `switch_layout`: gives a spread, one of its pages or the cover another layout. Content the new layout has no place for
/// stays in the spread (`LayoutPlanner`).
struct SwitchLayout: OperationCommand {
    static let shape = OperationShape(OperationShape.addressFields + [OperationShape.required("definition", .id)], rule: OperationShape.addressProblem)

    private let state: StateAddress, definition: String
    init(_ sheet: ExactString, page: PageSide?, to layout: ExactString) throws {
        state = try StateAddress(sheet, page: page)
        definition = try Check.id.take(layout)
    }

    func run(in run: inout CommandRun) throws {
        guard case .spread(let id, let page) = state else { try switchCover(in: &run); return }
        let position = try run.position(of: id), sheet = run.book.spreads[position]
        let layout = try run.spreadLayout(definition)
        if page == nil {
            try checkFits(layout, sheet, at: position, run)
            if !sheet.isSplit, let current = sheet.record["definition"]?.text, current == ExactString(definition) { return }
        } else { try checkFits(layout, onPage: page, at: position, run) }

        let target = page.map { run.template.target(definition, layout, page: $0) } ?? LayoutTarget(definition: definition)
        let change = try LayoutPlanner.plan(sheet.record.object, target, run.template.layouts, random: run.random)
        try run.save(change.spread, asSpreadAt: position)
        run.changed("Changed layout of " + sheet.id.text + (page.map { " " + $0.rawValue } ?? "") + ". " + change.summary, [sheet.id], reflow: change.reflow)
    }

    private func switchCover(in run: inout CommandRun) throws {
        let layout = try run.coverLayout(definition), id = Value.string(definition)
        if run.cover?.record["definition"] == id { return }
        run.save(cover: run.cover.map { Sheet(cover: $0.record.setting(["definition"], id)) } ?? LiveContext.emptyCover(definition))
        run.changed("Selected cover layout " + layout.label, [coverID])
    }

    private func checkFits(_ layout: Layout, onPage page: PageSide?, at position: Int, _ run: CommandRun) throws {
        guard let page, run.format.position(position, of: run.book.spreads.count) == .spread else {
            throw CommandError("INCOMPATIBLE_LAYOUT", "Page layout changes require a full facing sheet. Omit page at book ends or in non-facing formats.")
        }
        if !run.template.isChoice(layout, forPage: page) { throw CommandError("INCOMPATIBLE_LAYOUT", "The layout is not allowed on the requested page.") }
    }

    private func checkFits(_ layout: Layout, _ sheet: Sheet, at index: Int, _ run: CommandRun) throws {
        let count = run.book.spreads.count, format = run.format, current = sheet.record["definition"]?.text?.text
        func refuse(_ message: String) -> CommandError { CommandError("INCOMPATIBLE_LAYOUT", message) }
        if sheet.isSplit {
            if format.allows(layout.span, sides: layout.sides, at: index, of: count) { return }
            throw refuse("Specify page to change an individual page, or choose a spread layout to merge the sheet.")
        }
        if run.template.isChoice(definition, from: current, at: index, of: count) { return }
        let position = format.position(index, of: count), currentSpan = current.flatMap { run.template.layouts[$0] }?.span
        if layout.span.rawValue != position.name && currentSpan?.rawValue != position.name {
            throw refuse(position.side == nil ? "This position requires a layout with span: '" + position.name + "' in " + format.label + "."
                : "This position requires a page layout that allows the " + position.name + " side in " + format.label + ".")
        }
        if format.fits(layout.span) { throw refuse("A layout switch must keep the same page footprint.") }
        throw refuse("Layout " + definition + " does not fit the book's format " + format.label
            + (format.hasFacingPages ? ", which has facing pages. Choose a spread layout." : ", which has no facing pages. Choose a single-page layout."))
    }
}
