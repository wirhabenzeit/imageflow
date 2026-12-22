/// A state of the book as a copy that can be changed in place, with the sheet it is part of. (`StatePair` holds two.)
struct StateCopy {
    let state: JObject
    /// The whole spread, or the cover.
    let sheet: JObject
    private let place: CommandRun.Located

    init(_ place: CommandRun.Located) {
        self.place = place
        sheet = place.sheet.record.object
        let location = place.address.page.map { StateLocation.page($0) } ?? .spread
        state = location.state(in: sheet) ?? sheet
    }
    var sheetID: ExactString { place.sheet.id }
    /// Puts the changed sheet back into the book.
    func save(in run: inout CommandRun) throws { try run.save(sheet, as: place) }
}
