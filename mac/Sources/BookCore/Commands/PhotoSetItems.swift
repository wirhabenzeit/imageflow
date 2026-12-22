// What the three commands for the items of a photo set share.

extension OperationShape {
    /// A photo set by the spread or page it is on and its ID; the cover has none.
    static let setFields = [required("spread", .spread), optional("page", .oneOf("left", "right")), required("box", .id)]
}

extension CommandRun {
    /// `findSet`: what the layout of a state declares for a photo set. With `orStored` also a set that the state keeps for
    /// another layout, which has no declaration: nil.
    @discardableResult
    func photoSet(_ id: String, in place: Located, orStored: Bool = false) throws -> Box? {
        // A stored set outlives its layout, so it is found on a page that is blank now as well.
        let shown = orStored ? template.layouts[place.definition] : try self.layout(of: place)
        if let declared = shown?.boxes[id] {
            if declared.kind == .photoSet { return declared }
            throw CommandError("BOX_TYPE_MISMATCH", "Box " + id + " is not a photo set. Use assign_source.")
        }
        if orStored && place.state["sets"]?.record?[ExactString(id)] != nil { return nil }
        let owner = shown == nil ? "This state" : "Layout " + place.definition
        throw CommandError("BOX_NOT_FOUND", owner + " has no photo set " + id + ".")
    }
    /// `findItem`: the place of an item in its set.
    func position(ofItem key: String, in set: String, of place: Located) throws -> Int {
        let items = PhotoSets(of: place.state).items(of: set)
        if let position = items.firstIndex(where: { sameBytes($0, key) }) { return position }
        let close = closestIDs(to: key, among: items)
        let hint = close.isEmpty ? "" : " Did you mean " + close.joined(separator: ", ") + "?"
        throw CommandError("ITEM_NOT_FOUND", "Photo set " + set + " has no item " + key + "." + hint)
    }
}

extension StateCopy {
    /// Removes an item, saves the sheet and reports it, as `remove_set_item` and `clear_box` do.
    func removeItem(_ key: String, of set: String, in run: inout CommandRun) throws {
        let photo = state.object("boxes")?.object(key)?.string("photo")
        PhotoSetEdit.remove(key, from: state)
        try save(in: &run)
        let held = photo.map { " (photo " + $0 + ")" } ?? ""
        run.changed("Removed item " + key + held + " from photo set " + set, [sheetID])
    }
}
