/// `insert_page_pair`: adds a spread shown as two pages, each with a layout and first contents of its own. A page that is
/// left out is blank, and so is one without a layout; both may be.
struct InsertPagePair: BookCommand {
    static let name = "insert_page_pair"
    static let shape = OperationShape(SpreadInsertion.fields + [OperationShape.required("pages", pagesShape)])
    private static let pageShape = OperationShape([OperationShape.optional("definition", .id)] + InitialContent.fields).check
    private static let pagesShape = OperationShape([OperationShape.optional("left", pageShape), OperationShape.optional("right", pageShape)]) { pages in
        PageSide.allCases.contains { pages.has($0.rawValue) } ? nil : "Declare at least one page; use an empty object for a blank page."
    }.check

    private enum Page {
        case laidOut(InitialContent)
        /// Without a layout, which is only accepted when it has no contents either.
        case blank(hasContent: Bool)
    }
    private let pages: [(side: PageSide, page: Page)], insertion: SpreadInsertion

    init(_ fields: OperationFields) throws {
        insertion = SpreadInsertion(fields)
        let given = try fields.fields("pages")
        pages = try PageSide.allCases.filter { given.has($0.rawValue) }.map { side in (side, InsertPagePair.read(try given.fields(side.rawValue))) }
    }
    private static func read(_ page: OperationFields) -> Page {
        if let definition = page.optionalText("definition") { return .laidOut(InitialContent(definition: definition, page)) }
        let isEmpty = page.parameterValues("params").isEmpty && page.records("boxes") { $0 }.isEmpty && page.records("elements") { $0 }.isEmpty
        return .blank(hasContent: !isEmpty)
    }

    func run(in run: inout CommandRun) throws {
        if !run.format.hasFacingPages { throw CommandError("INCOMPATIBLE_LAYOUT", "Page pairs need a facing-pages format.") }
        let states = JObject()
        // The spread itself remembers the first page's layout, or of two blank ones the template's first: a later merge starts from it.
        var definition: String?
        for (side, page) in pages {
            switch page {
            case .blank(let hasContent):
                if hasContent { throw CommandError(invalid: "Initial content needs a page layout.") }
                states[side.rawValue] = .object(InsertPagePair.emptyState())
            case .laidOut(let content):
                let layout = try run.spreadLayout(content.definition)
                if layout.span != .page || layout.sides?.contains(side) == false {
                    throw CommandError("INCOMPATIBLE_LAYOUT", "Layout " + content.definition + " is not allowed on the " + side.rawValue + " page.")
                }
                _ = try content.check(in: run)
                states[side.rawValue] = .object(content.state)
                definition = definition ?? content.definition
            }
        }
        let position = try insertion.position(for: Sheet.Footprint(span: .spread, sides: nil), in: run)
        let spread = InsertPagePair.emptyState()
        spread["definition"] = (definition ?? run.template.layouts.keys.first).map { .string($0) }
        spread["pages"] = .object(states)
        spread["split"] = .bool(true)
        let id = try run.insertSpread(spread, at: position, named: insertion.name)
        run.changed("Inserted page pair " + id.text, [id], reflow: true)
    }
    private static func emptyState() -> JObject { JObject([("params", .record()), ("boxes", .record()), ("elements", .record())]) }
}
