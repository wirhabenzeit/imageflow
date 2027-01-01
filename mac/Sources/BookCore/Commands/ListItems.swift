// What the four commands for single items of a list parameter share, so that an agent need not send the whole list.

/// The items of a list parameter while a command changes them.
struct ListItems {
    private(set) var items: [JObject]
    /// How messages name the list.
    private let path: String
    init(_ items: [JObject], path: String) { self.items = items; self.path = path }

    private func firstIndex(of id: String) -> Int? { items.firstIndex { $0.string("id").map { sameBytes($0, id) } ?? false } }
    func has(_ id: String) -> Bool { firstIndex(of: id) != nil }
    func index(of id: String) throws -> Int {
        guard let index = firstIndex(of: id) else { throw CommandError("ITEM_NOT_FOUND", path + " has no item " + id + ".") }
        return index
    }
    func position(of place: ListPlace) throws -> Int {
        switch place {
        case .last: return items.count
        case .first: return 0
        case .after(let id): return try index(of: id.text) + 1
        }
    }
    /// `newItemId`: "i" and ten hexadecimal digits, which no other item has.
    func newID(_ random: RandomBytes) -> String {
        while true {
            let digits = random.uuid().filter { $0 != "-" }, id = "i" + String(digits.prefix(10))
            if !has(id) { return id }
        }
    }

    mutating func insert(_ item: JObject, at index: Int) { items.insert(item, at: index) }
    @discardableResult
    mutating func remove(at index: Int) -> JObject { items.remove(at: index) }
    /// The fields the item has keep their places, new ones follow.
    mutating func update(at index: Int, with values: JObject) {
        let item = items[index].shallowCopy()
        for (key, value) in values.entries { item[key] = value }
        items[index] = item
    }
}

extension ParameterTarget {
    /// Changes the items of this list: the saved ones, or those of the default if none are saved. `edit` answers what it
    /// did, as "Added item a to ".
    func editItems(in run: inout CommandRun, _ edit: (inout ListItems) throws -> String) throws {
        let (parameter, located) = try find(in: run)
        guard case .list = parameter.kind else { throw CommandError("NOT_A_LIST", "Parameter " + path + " is not a list. Use set_parameter.") }
        let saved = self.saved(in: run, located)
        // A saved list the template no longer allows is not rewritten item by item.
        if let problem = saved.flatMap({ parameter.listProblems(in: $0.json).first }) {
            throw CommandError("INVALID_PARAMETER_VALUE", "The saved " + path + " is not a valid list (" + problem + "). Replace it with set_parameter or reset_parameter first.")
        }
        var items = ListItems(saved.map { ($0.list ?? []).compactMap { $0.record?.object } } ?? parameter.defaultItems.map(\.object), path: path)
        let message = try edit(&items)

        let value = JSON.list(items.items.map { .object($0) })
        try run.check(value, against: parameter, key)
        let new = Value(value)
        if saved == new { return }
        run.setParameter(address(in: located), in: located, to: new)
        report(message, in: &run, located)
    }
}

extension Check {
    /// The fields of a list item: scalars by the ID of the field.
    static let itemValues = records(of: Check { value in
        switch value {
        case .string?, .bool?: return nil
        case .number(let number)? where number.isFinite: return nil
        default: return "Invalid input"
        }
    })
}
extension Check {
    /// Checks the fields of a list item, and returns them as the TypeScript rules get them from the schema.
    static func takeItemValues(_ values: Record) throws -> JObject {
        let values = Value.record(values).written
        try itemValues.take(values)
        return JObject((values.object?.entries ?? []).filter { !sameBytes($0.key, droppedKey) })
    }
}
