/// A batch while it runs: the book as the operations have changed it so far, and what they report. Commands find things
/// and change them through this, so that all of them refuse in the same words and nothing is saved unchecked.
struct CommandRun {
    private let start: LiveBook
    private(set) var book: LiveBook
    /// The cover as the commands see it: the default one if the book saved none. It is saved only when a command changed it.
    private(set) var cover: Sheet?
    private let startCover: Sheet?
    let random: RandomBytes

    private var messages: [String] = [], affected: [ExactString] = []
    private var affectsAllSpreads = false, reflow = false
    private var written: [ParameterAddress] = []

    init(_ book: LiveBook, random: RandomBytes) {
        start = book; self.book = book; self.random = random
        startCover = book.context.completed(book.cover)
        cover = startCover
    }

    var template: Template { book.context.template }
    var format: PrintFormat { template.format }

    // MARK: Finding

    /// Where a spread is. No command there is gives a batch reference, so a `$reference` is always unknown.
    func position(of spread: String) throws -> Int {
        if spread.begins(with: "$") { throw CommandError("REFERENCE_NOT_FOUND", "Unknown batch reference " + spread + ".") }
        guard let position = book.position(of: ExactString(spread)) else { throw CommandError("SPREAD_NOT_FOUND", "Spread " + spread + " does not exist.") }
        return position
    }

    /// A state of the book with the sheet it is part of.
    struct Located {
        let address: StateAddress
        let sheet: Sheet
        let state: Record
        /// The position of the spread; nil for the cover.
        fileprivate let position: Int?
        var isCover: Bool { position == nil }
        var definition: String { state["definition"]?.text?.text ?? "" }
    }
    /// `commandState`
    func locate(_ address: StateAddress) throws -> Located {
        guard case .spread(let id, let page) = address else {
            let layouts = try coverLayouts()
            guard let cover, let definition = cover.record["definition"]?.text, layouts.has(definition.text) else { throw CommandError("COVER_LAYOUT_REQUIRED", "Choose a cover layout first.") }
            return Located(address: address, sheet: cover, state: cover.record, position: nil)
        }
        let position = try self.position(of: id), sheet = book.spreads[position]
        if page != nil && !sheet.isSplit { throw CommandError(invalid: "Page addressing requires a split sheet. Omit page for an unsplit unit.") }
        if page == nil && sheet.isSplit { throw CommandError("SPREAD_SHOWN_AS_PAGES", "Spread " + sheet.id.text + " is shown as pages. Specify page: left or right.") }
        guard let state = sheet.state(page) else { throw CommandError(invalid: "The requested page is blank. Choose its layout first.") }
        return Located(address: address, sheet: sheet, state: state, position: position)
    }

    /// The layouts of the cover in the book's format; refuses when it has none.
    func coverLayouts() throws -> OrderedMap<Layout> {
        let layouts = template.coverLayouts(in: template.formatID)
        if layouts.isEmpty { throw CommandError("COVER_UNAVAILABLE", "The active format has no exterior cover.") }
        return layouts
    }
    func coverLayout(_ id: String) throws -> Layout {
        let layouts = try coverLayouts()
        if let layout = layouts[id] { return layout }
        throw CommandError("LAYOUT_NOT_FOUND", "The active format has no cover layout " + id + "." + didYouMean(id, layouts))
    }
    func spreadLayout(_ id: String) throws -> Layout {
        if let layout = template.layouts[id] { return layout }
        throw CommandError("LAYOUT_NOT_FOUND", "The template has no layout " + id + "." + didYouMean(id, template.layouts))
    }
    func layout(of located: Located) throws -> Layout { located.isCover ? try coverLayout(located.definition) : try spreadLayout(located.definition) }

    /// The layouts most like one that does not exist, with their labels, which tell siblings such as two grids apart.
    private func didYouMean(_ id: String, _ layouts: OrderedMap<Layout>) -> String {
        let close = closestIDs(to: id, among: layouts.keys)
        if close.isEmpty { return " Layouts are listed in the template declarations (get_authoring_context)." }
        return " Did you mean " + close.map { $0 + " (" + (layouts[$0]?.label ?? "") + ")" }.joined(separator: ", ") + "?"
    }

    /// `findBox`: what the layout of a state declares for a box that holds content.
    func box(_ id: String, in located: Located) throws -> Box {
        let layout = try self.layout(of: located), sets = PhotoSets(of: located.state)
        if layout.boxes[id]?.kind == .photoSet {
            throw CommandError("BOX_TYPE_MISMATCH", "Box " + id + " is a photo set. Add photos to it with add_set_items, and address one of its items by its key (inspect_book photoSets).")
        }
        if let box = sets.declaration(of: id, in: layout, beyondMax: true) { return box }
        // The keys of items are random, so easily mistyped.
        let close = closestIDs(to: id, among: sets.allItems)
        throw CommandError("BOX_NOT_FOUND", "Layout " + located.definition + " has no box " + id + "." + (close.isEmpty ? "" : " Did you mean " + close.joined(separator: ", ") + "?"))
    }
    /// `requireSource`
    func requireSource(_ content: Content, _ id: String) throws {
        let isKnown = content == .photo ? book.photos[ExactString(id)] != nil : book.texts.value.record?[ExactString(id)] != nil
        if !isKnown { throw CommandError("SOURCE_NOT_FOUND", "Unknown " + (content == .photo ? "photo" : "text") + " source " + id + ".") }
    }

    // MARK: Changing

    /// Sets one parameter of a state. It was checked against its declaration, and the shape of the operation has seen to
    /// all that `BookSchema` asks of a value, so the sheet need not be checked again.
    mutating func setParameter(_ address: ParameterAddress, in located: Located?, to value: Value) {
        if let located { replace(located, with: located.sheet.settingParameter(at: address.path, value)) } else {
            var parameters = book.parameters
            parameters.set(address.key, value)
            book.params = Section("params", .record(parameters))
        }
        if !written.contains(address) { written.append(address) }
    }
    /// Puts a changed sheet back in its place, once it is checked.
    mutating func save(_ sheet: JObject, as located: Located) throws {
        if located.isCover { replace(located, with: Sheet(cover: Record(try BookSchema.parseCover(sheet)))) }
        else { replace(located, with: try Sheet(spread: Record(try BookSchema.parseSpread(sheet)), template)) }
    }
    mutating func save(_ sheet: JObject, asSpreadAt position: Int) throws { book.spreads[position] = try Sheet(spread: Record(try BookSchema.parseSpread(sheet)), template) }
    mutating func save(cover sheet: Sheet) { cover = sheet }
    private mutating func replace(_ located: Located, with sheet: Sheet) {
        if let position = located.position { book.spreads[position] = sheet } else { cover = sheet }
    }
    mutating func moveSpread(from: Int, to: Int) { book.spreads.insert(book.spreads.remove(at: from), at: to) }

    // MARK: Reporting

    /// Something changed on these spreads (or the cover); `reflow` when texts may run differently.
    mutating func changed(_ message: String, _ sheets: [ExactString], reflow: Bool = false) {
        messages.append(message)
        affected += sheets
        self.reflow = self.reflow || reflow && sheets.contains { $0 != coverID }
    }
    /// Something changed that every spread may show.
    mutating func changedEverywhere(_ message: String) {
        messages.append(message)
        affectsAllSpreads = true
        reflow = true
    }

    // MARK: The end

    /// The edit as a whole. Sheets that ended as they began are the old ones again.
    fileprivate mutating func settle() {
        let former = Dictionary(start.spreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (position, sheet) in book.spreads.enumerated() {
            if let old = former[sheet.id], old !== sheet, old.record == sheet.record { book.spreads[position] = old }
        }
        // `storedCover`: a cover that is still as the book model completed it is not saved.
        if cover !== startCover, !JSON.equal((cover?.record.object).map { .object($0) }, (startCover?.record.object).map { .object($0) }) { book.cover = cover }
    }
    mutating func finished(makeID: () -> String) -> LiveEdit {
        settle()
        if book.id == nil && !book.hasSameProject(as: start) { book.id = ExactString(makeID()) }
        let change = LiveChange(from: start, to: book, written: written)
        let spreads = Set(affected)
        return LiveEdit(book: change.isEmpty ? start : book, change: change, messages: messages,
                        affectedSpreads: book.spreads.map(\.id).filter { affectsAllSpreads || spreads.contains($0) },
                        affectsCover: spreads.contains(coverID), reflow: reflow, renumbered: affectsAllSpreads ? nil : renumbered(except: spreads), written: written)
    }

    /// `renumberedSpreads`: the spreads that no operation was about but whose page numbers are others now.
    private func renumbered(except affected: Set<ExactString>) -> String? {
        let isSameSequence = start.spreads.count == book.spreads.count
            && zip(start.spreads, book.spreads).allSatisfy { $0 === $1 || $0.id == $1.id && $0.footprint == $1.footprint }
        if isSameSequence { return nil }
        let before = Dictionary(zip(start.spreads.map(\.id), pageNumbers(start.spreads)), uniquingKeysWith: { first, _ in first })
        let moved = zip(book.spreads, pageNumbers(book.spreads)).filter { sheet, pages in !affected.contains(sheet.id) && before[sheet.id].map { $0 != pages } ?? false }.map(\.1)
        if moved.isEmpty { return nil }
        // Runs of consecutive pages, so that spreads between two moved ones that kept their numbers are not counted in.
        let numbers = Set(moved.joined()).sorted()
        var runs: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = runs.last, number == last.upperBound + 1 { runs[runs.count - 1] = last.lowerBound...number } else { runs.append(number...number) }
        }
        let shown = runs.prefix(4).map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" } + (runs.count > 4 ? ["…"] : [])
        return "\(moved.count)" + (moved.count == 1 ? " spread" : " spreads") + ", now " + (numbers.count == 1 ? "page " : "pages ") + shown.joined(separator: ", ")
    }
    /// `pageSequence`: the page numbers of each spread.
    private func pageNumbers(_ sheets: [Sheet]) -> [[Int]] {
        var count = 0
        return sheets.enumerated().map { index, sheet in
            let side = sheet.footprint.span == .page ? format.position(index, of: sheets.count).side : nil
            let pages = format.hasFacingPages && side == nil ? 2 : 1
            count += pages
            return Array(count - pages + 1...count)
        }
    }
}
