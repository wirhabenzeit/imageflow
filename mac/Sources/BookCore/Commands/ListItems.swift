// What the four commands for single items of a list parameter share, so that an agent need not send the whole list.

/// The items of a list parameter while a command changes them.
struct ListItems {
    private(set) var items: [JObject]
    /// How messages name the list.
    private let path: String
    init(_ items: [JObject], path: String) { self.items = items; self.path = path }

    /// Where an item goes: `after` left out, null, or the ID of another item.
    enum Place {
        case end, start, after(String)
        init(_ fields: OperationFields) throws {
            if !fields.has("after") { self = .end } else { self = try fields.value("after").isNull ? .start : .after(fields.text("after")) }
        }
    }

    private func firstIndex(of id: String) -> Int? { items.firstIndex { $0.string("id").map { sameBytes($0, id) } ?? false } }
    func has(_ id: String) -> Bool { firstIndex(of: id) != nil }
    func index(of id: String) throws -> Int {
        guard let index = firstIndex(of: id) else { throw CommandError("ITEM_NOT_FOUND", path + " has no item " + id + ".") }
        return index
    }
    func position(of place: Place) throws -> Int {
        switch place {
        case .end: return items.count
        case .start: return 0
        case .after(let id): return try index(of: id) + 1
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
        var items = ListItems(saved.map { ($0.list ?? []).compactMap { $0.record?.object } } ?? parameter.defaultItems, path: path)
        let message = try edit(&items)

        let value = JSON.list(items.items.map { .object($0) })
        try run.check(value, against: parameter, key)
        try BookSchema.checkReservedKeys(value, at: ["project.json", path])
        let new = Value(value)
        if saved == new { return }
        run.setParameter(address(in: located), in: located, to: new)
        report(message, in: &run, located)
    }
}

extension Parameter {
    /// The default of a list as `resolveValue` gives it: each item with all its fields, in the order the list declares them.
    fileprivate var defaultItems: [JObject] {
        guard case .list(let fields, _, _) = kind else { return [] }
        var seen = Set<ExactString>()
        return (defaultValue.list ?? []).compactMap { value in
            guard let item = value.record, let id = item["id"]?.text, BookSchema.isIdentifier(id.text), seen.insert(id).inserted else { return nil }
            let resolved = JObject([("id", .string(id.text))])
            for (key, field) in fields.entries {
                let given = item[ExactString(key)]?.json
                resolved[key] = given.flatMap { field.accepts($0) ? $0 : nil } ?? field.defaultValue.json
            }
            return resolved
        }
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
extension OperationFields {
    /// The fields of a list item as the TypeScript rules get them from the schema.
    func itemValues(_ key: String) -> JObject { records(key) { $0 } }
}
