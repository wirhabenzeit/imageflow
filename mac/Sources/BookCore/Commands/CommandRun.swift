/// A batch while it runs: the book as the operations have changed it so far, and what they report. Commands find things
/// and change them through this, so that all of them refuse in the same words and nothing is saved unchecked. What only
/// one group of commands needs is an extension of this in a file of that group.
struct CommandRun {
    private let start: LiveBook
    private(set) var book: LiveBook
    /// The cover as the commands see it: the default one if the book saved none. It is saved only when a command changed it.
    private(set) var cover: Sheet?
    private let startCover: Sheet?
    let random: RandomBytes
    /// What the caller knows of the photos' originals; a photo it does not know is not here.
    let originals: [ExactString: PhotoOriginal]

    private var messages: [String] = [], affected: [ExactString] = []
    private var unchanged: [String] = [], created: [ExactString] = []
    private var references = Record()
    private var reflow = false
    private var written: [ParameterAddress] = []
    /// Sheets that were saved with their keys in the order in which the commands wrote them (`checked`).
    private var unordered = Set<ExactString>()

    init(_ book: LiveBook, random: RandomBytes, originals: [ExactString: PhotoOriginal] = [:]) {
        start = book; self.book = book; self.random = random; self.originals = originals
        startCover = book.context.completed(book.cover)
        cover = startCover
    }

    var template: Template { book.context.template }
    /// The book's format as the batch has changed it so far.
    var format: PrintFormat { template.format }

    // MARK: Finding

    /// Where a spread is, by its ID or as `$name` by the name an earlier operation of the batch gave it (`findSpread`).
    func position(of spread: String) throws -> Int {
        let id = try resolved(spread)
        guard let position = book.position(of: id) else { throw CommandError("SPREAD_NOT_FOUND", "Spread " + id.text + " does not exist.") }
        return position
    }
    /// `resolveReference`
    private func resolved(_ spread: String) throws -> ExactString {
        if !spread.begins(with: "$") { return ExactString(spread) }
        guard let id = references[ExactString(spread.withoutFirstByte)]?.text else { throw CommandError("REFERENCE_NOT_FOUND", "Unknown batch reference " + spread + ".") }
        return id
    }

    /// A state of the book with the sheet it is part of.
    struct Located {
        let address: StateAddress
        let sheet: Sheet
        let state: Record
        /// The position of the spread; nil for the cover.
        let position: Int?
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
        try box(id, of: self.layout(of: located), located.definition, PhotoSets(of: located.state))
    }
    func box(_ id: String, of layout: Layout, _ definition: String, _ sets: PhotoSets = PhotoSets(of: Record())) throws -> Box {
        if layout.boxes[id]?.kind == .photoSet {
            throw CommandError("BOX_TYPE_MISMATCH", "Box " + id + " is a photo set. Add photos to it with add_set_items, and address one of its items by its key (inspect_book photoSets).")
        }
        if let box = sets.declaration(of: id, in: layout, beyondMax: true) { return box }
        // The keys of items are random, so easily mistyped.
        let close = closestIDs(to: id, among: sets.allItems)
        throw CommandError("BOX_NOT_FOUND", "Layout " + definition + " has no box " + id + "." + (close.isEmpty ? "" : " Did you mean " + close.joined(separator: ", ") + "?"))
    }
    /// `requireBoxKind`
    func require(_ box: Box, _ id: String, toAccept content: Content) throws {
        if box.kind != content.boxKind { throw CommandError("BOX_TYPE_MISMATCH", "Box " + id + " does not accept " + (content == .photo ? "photo" : "text") + " content.") }
    }
    /// `requireSource`
    func requireSource(_ content: Content, _ id: String) throws {
        let isKnown = content == .photo ? book.photos[ExactString(id)] != nil : book.texts.value.record?[ExactString(id)] != nil
        if !isKnown { throw CommandError("SOURCE_NOT_FOUND", "Unknown " + (content == .photo ? "photo" : "text") + " source " + id + ".") }
    }

    // MARK: Changing

    /// Sets one parameter of a state, or of the document when `located` is nil. With nil for the value it goes back to the
    /// template's default; an element that then has none left has no entry in the state any more.
    ///
    /// The value was checked against its declaration, and the shape of the operation has seen to all that `BookSchema` asks
    /// of one but for its reserved keys, which `finished` looks for, so the sheet need not be checked again.
    mutating func setParameter(_ address: ParameterAddress, in located: Located?, to value: Value?) {
        if let located { replace(located, with: located.sheet.settingParameter(address, value)) } else {
            let parameters = value.map { book.parameters.setting([address.key], $0) } ?? book.parameters.removing([address.key])
            book.params = Section("params", .record(parameters))
        }
        noteWritten(address)
    }
    /// Puts back all parameters of the document. The change names those that are others now, as after `setParameter`. Like
    /// there, the values are not checked again: they are for taking values out, or for ones that were checked.
    mutating func save(parameters: JObject) {
        let before = book.parameters, after = Record(parameters)
        if before == after { return }
        book.params = Section("params", .record(after))
        for key in unique((before.entries + after.entries).map(\.key)) where before[key] != after[key] { noteWritten(ParameterAddress(sheet: nil, key: key)) }
    }
    private mutating func noteWritten(_ address: ParameterAddress) { if !written.contains(address) { written.append(address) } }
    /// Puts a changed sheet back in its place, once it is checked.
    mutating func save(_ sheet: JObject, as located: Located) throws {
        if located.isCover {
            unordered.insert(coverID)
            replace(located, with: Sheet(cover: ordered(try BookSchema.parseCover(sheet), as: sheet)))
        } else { replace(located, with: try checked(sheet)) }
    }
    mutating func save(_ sheet: JObject, asSpreadAt position: Int) throws { book.spreads[position] = try checked(sheet) }
    /// The spread, once it is checked. Until the batch ends its keys stay in the order they were written in, as in
    /// TypeScript: of several reserved keys the first one is named.
    private mutating func checked(_ spread: JObject) throws -> Sheet {
        let sheet = try Sheet(spread: ordered(try BookSchema.parseSpread(spread), as: spread), template)
        unordered.insert(sheet.id)
        return sheet
    }
    private func ordered(_ parsed: JObject, as written: JObject) -> Record {
        Record(BookSchema.inWrittenOrder(.object(parsed), .object(written)).object ?? parsed)
    }
    mutating func save(cover sheet: Sheet) { cover = sheet }
    /// Puts a sheet that is checked already in the place of another.
    mutating func replace(_ located: Located, with sheet: Sheet) {
        if let position = located.position { book.spreads[position] = sheet } else { cover = sheet }
    }
    mutating func set(title: ExactString) { book.set(title: title) }
    /// Whether imported files are copied into the book ("copy") or stay where they are ("link"); nil takes the choice away.
    mutating func set(importMode: ExactString?) { book.set("importMode", importMode.map { .text($0) }) }
    /// The cover then is what the new format makes of it: an empty one if it offers one and the book had none, and in its
    /// first cover layout if it lacks the one there was.
    mutating func choose(format: String) {
        book.choose(format: format)
        cover = book.context.completed(cover)
    }

    /// `registerSpread` and `insertAfter`: puts a new spread into the book. `state` is all of it but the ID, which it gets
    /// here; `name` is what later operations of the batch can call it by.
    mutating func insertSpread(_ state: JObject, at position: Int, named name: String?) throws -> ExactString {
        let name = name.map(ExactString.init)
        if let name, references[name] != nil { throw CommandError("DUPLICATE_REFERENCE", "Batch reference $" + name.text + " already exists.") }
        let id = ExactString(random.uuid())
        if book.position(of: id) != nil { throw CommandError("INVALID_SPREAD_ID", "The generated spread ID must be valid and unique.") }
        if let name { references.set(name, .text(id)) }
        let spread = state.shallowCopy()
        spread["id"] = .string(id.text)
        book.spreads.insert(try checked(spread), at: position)
        created.append(id)
        return id
    }
    mutating func removeSpread(at position: Int) -> Sheet { book.spreads.remove(at: position) }

    /// Puts back the list of photos, texts or files. Undo and Redo know by themselves which entries a batch took out. Texts
    /// and files are checked; the table of photos is made of the book's own, and its new entries are checked already.
    mutating func save(photos: PhotoTable) { book.photos = photos }
    mutating func save(texts: JObject) throws { book.texts = Section(book.texts.key, .record(Record(try BookSchema.parseTexts(texts)))) }
    mutating func save(files: JObject) throws { book.files = Section(book.files.key, .record(Record(try BookSchema.parseFiles(files)))) }

    /// Any order can be made of several of these: whether the format allows it is for the command to check.
    mutating func moveSpread(from: Int, to: Int) { book.spreads.insert(book.spreads.remove(at: from), at: to) }

    // MARK: Reporting

    /// Something changed on these spreads (or the cover), or on none in particular; `reflow` when texts may run differently.
    mutating func changed(_ message: String, _ sheets: [ExactString], reflow: Bool = false) {
        messages.append(message)
        affected += sheets
        self.reflow = self.reflow || reflow && (sheets.isEmpty || sheets.contains { $0 != coverID })
    }
    /// Something changed that every spread there is now may show.
    mutating func changedEverywhere(_ message: String, reflow: Bool) { changed(message, book.spreads.map(\.id), reflow: reflow) }
    /// The book was that way already, which the answer says.
    mutating func leftUnchanged(_ message: String) { unchanged.append(message) }

    // MARK: The end

    /// The edit as a whole, with the keys of its sheets in the order of the schema. Sheets that ended as they began are the
    /// old ones again.
    fileprivate mutating func settle() throws {
        if let sheet = book.cover, sheet !== start.cover, unordered.contains(coverID) { book.cover = Sheet(cover: Record(try BookSchema.parseCover(sheet.record.object))) }
        for (position, sheet) in book.spreads.enumerated() where unordered.contains(sheet.id) {
            book.spreads[position] = try Sheet(spread: Record(try BookSchema.parseSpread(sheet.record.object)), template)
        }
        let former = Dictionary(start.spreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (position, sheet) in book.spreads.enumerated() {
            if let old = former[sheet.id], old !== sheet, old.record == sheet.record { book.spreads[position] = old }
        }
    }
    private mutating func settleCover() {
        // `storedCover`: a cover that is as the saved one is completed, in the format there was or in the new one, is not saved.
        func isSame(_ a: Sheet?, _ b: Sheet?) -> Bool { a === b || JSON.equal((a?.record.object).map { .object($0) }, (b?.record.object).map { .object($0) }) }
        if !isSame(cover, startCover) && !isSame(cover, book.context.completed(start.cover)) { book.cover = cover }
    }
    /// Refuses a reserved key where `updateProject` of desktop/project.ts finds it: in the book the whole batch ends with, so
    /// one that a later operation took away again does not matter. A template can declare such a name (`prototype`). What
    /// the batch left as it was has been checked before.
    private func checkReservedKeys() throws {
        func check(_ record: Record?, at path: String...) throws {
            if let record { try BookSchema.checkReservedKeys(.object(record.object), at: ["project.json"] + path) }
        }
        func checkCover() throws { if book.cover !== start.cover { try check(book.cover?.record, at: "cover") } }
        if book.params !== start.params { try check(book.parameters, at: "params") }
        // The first one counts, and a cover the book did not have before comes last.
        if start.cover != nil { try checkCover() }
        let former = Dictionary(start.spreads.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (position, sheet) in book.spreads.enumerated() where former[sheet.id] !== sheet { try check(sheet.record, at: "spreads", String(position)) }
        if start.cover == nil { try checkCover() }
    }
    mutating func finished(relocates: Bool = false, makeID: () -> String) throws -> LiveEdit {
        settleCover()
        try checkReservedKeys()
        try settle()
        if book.id == nil && !book.hasSameProject(as: start) { book.id = ExactString(makeID()) }
        let change = LiveChange(from: start, to: book, written: written)
        let spreads = Set(affected), changesSources = SourceMembership(between: start, and: book) != SourceMembership()
        return LiveEdit(book: change.isEmpty ? start : book, change: change, messages: messages, unchanged: unchanged,
                        affectedSpreads: inBookOrder(unique(affected.filter { $0 != coverID })),
                        affectsCover: spreads.contains(coverID), reflow: reflow, renumbered: renumbered(except: spreads),
                        created: created.filter { book.position(of: $0) != nil }, references: references, changesSources: changesSources, relocates: relocates, written: written)
    }

    /// `inBookOrder`: a spread that was removed follows the nearest one before it that is still in the book, and removed
    /// neighbours keep their order; one that the batch both made and removed comes last.
    private func inBookOrder(_ ids: [ExactString]) -> [ExactString] {
        func positions(_ sheets: [Sheet]) -> [ExactString: Int] { Dictionary(sheets.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first }) }
        let now = positions(book.spreads), before = positions(start.spreads)
        /// The place in the book, then the former one among those that were removed behind it.
        func place(_ id: ExactString) -> (Int, Int) {
            if let position = now[id] { return (position, -1) }
            guard let former = before[id] else { return (.max, 0) }
            let kept = start.spreads[..<former].reversed().lazy.compactMap { now[$0.id] }.first
            return (kept ?? -1, former)
        }
        let places = ids.enumerated().map { (id: $0.element, place: place($0.element), order: $0.offset) }
        return places.sorted { a, b in a.place != b.place ? a.place < b.place : a.order < b.order }.map(\.id)
    }

    /// `renumberedSpreads`: the spreads that no operation was about but whose page numbers are others now.
    private func renumbered(except affected: Set<ExactString>) -> String? {
        let isSameSequence = start.context.template.format.structure == format.structure && start.spreads.count == book.spreads.count
            && zip(start.spreads, book.spreads).allSatisfy { $0 === $1 || $0.id == $1.id && $0.footprint == $1.footprint }
        if isSameSequence { return nil }
        let before = Dictionary(zip(start.spreads.map(\.id), start.context.template.format.pageNumbers(start.spreads)), uniquingKeysWith: { first, _ in first })
        let moved = zip(book.spreads, format.pageNumbers(book.spreads)).filter { sheet, pages in !affected.contains(sheet.id) && before[sheet.id].map { $0 != pages } ?? false }.map(\.1)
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
}

extension PrintFormat {
    /// `pageSequence`: the page numbers of each spread.
    func pageNumbers(_ sheets: [Sheet]) -> [[Int]] {
        var count = 0
        return sheets.enumerated().map { index, sheet in
            let side = sheet.footprint.span == .page ? position(index, of: sheets.count).side : nil
            let pages = hasFacingPages && side == nil ? 2 : 1
            count += pages
            return Array(count - pages + 1...count)
        }
    }
}
