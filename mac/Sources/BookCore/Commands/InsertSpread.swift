/// `insert_spread`: adds a spread with a layout and, if given, its first contents.
struct InsertSpread: OperationCommand {
    static let shape = OperationShape([OperationShape.required("definition", .id)] + SpreadInsertion.fields + InitialContent.fields)

    private let content: InitialContent, insertion: SpreadInsertion
    init(_ layout: ExactString, _ content: NewContent, at place: NewSpreadPlace) throws {
        let definition = try Check.id.take(layout)
        insertion = try SpreadInsertion(place)
        self.content = try InitialContent(definition: definition, content)
    }

    func run(in run: inout CommandRun) throws {
        let layout = try content.check(in: run)
        if !run.format.fits(layout.span) {
            throw CommandError("INCOMPATIBLE_LAYOUT", "Layout " + content.definition + " does not fit the book's format " + run.format.label
                + (run.format.hasFacingPages ? ", which has facing pages. Insert a spread layout." : ", which has no facing pages. Insert a single-page layout."))
        }
        let position = try insertion.position(for: Sheet.Footprint(span: layout.span, sides: layout.sides), in: run)
        let id = try run.insertSpread(content.state, at: position, named: insertion.name)
        run.changed("Inserted spread " + id.text, [id], reflow: true)
    }
}
