/// `swap_pages`: exchanges the two pages of a spread shown as pages, with their layouts and all they hold.
struct SwapPages: BookCommand {
    static let name = "swap_pages"
    static let shape = OperationShape([OperationShape.required("spread", .spread)])

    private let spread: String
    init(_ fields: OperationFields) throws { spread = try fields.text("spread") }

    func run(in run: inout CommandRun) throws {
        let position = try run.position(of: spread), sheet = run.book.spreads[position]
        if !sheet.isSplit { throw CommandError(invalid: "Only split sheets have pages to swap.") }
        for side in PageSide.allCases {
            guard let definition = sheet.state(side)?["definition"]?.text else { continue }
            if try run.spreadLayout(definition.text).sides?.contains(side.opposite) == false {
                throw CommandError("INCOMPATIBLE_LAYOUT", "A page layout is restricted to its current side.")
            }
        }
        try run.save(SwapPages.swapped(sheet.record.object), asSpreadAt: position)
        run.changed("Swapped pages of " + sheet.id.text, [sheet.id], reflow: true)
    }

    /// `swapPages` of src/layouts.ts, which changes `spread` in place. As there, `pages` keeps nothing but the two pages, so
    /// a key of a newer version inside it is lost.
    private static func swapped(_ spread: JObject) -> JObject {
        let old = spread.object("pages"), pages = JObject()
        for side in PageSide.allCases { pages[side.rawValue] = old?[side.opposite.rawValue] }
        spread["pages"] = .object(pages)
        // Content set aside belongs to the page it came from, so it moves with that page.
        for item in spread.array("displaced")?.items ?? [] {
            guard let item = item.object, let side = item.string("from").flatMap(PageSide.init) else { continue }
            item["from"] = .string(side.opposite.rawValue)
        }
        return spread
    }
}
