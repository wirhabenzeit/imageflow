// The values a template draws with: the saved ones where the parameters allow them, else the defaults (src/parameters.ts).

extension Parameter {
    /// `resolveValue`. Nothing is written back.
    func resolved(_ saved: Value?) -> Value {
        guard case .list(_, let min, let max) = kind else { return saved.flatMap { accepts($0.json) ? $0 : nil } ?? defaultValue }
        if let items = saved?.list.map(resolvedItems), items.count >= min ?? 0, items.count <= max ?? .max { return .list(items.map(Value.record)) }
        return .list(defaultItems.map(Value.record))
    }
    /// The items of a list parameter's default, each with all its fields.
    var defaultItems: [Record] { resolvedItems(defaultValue.list ?? []) }

    /// Each item with all fields the list declares, in their order. Those without an ID of their own are left out.
    private func resolvedItems(_ items: [Value]) -> [Record] {
        guard case .list(let fields, _, _) = kind else { return [] }
        var seen = Set<ExactString>()
        return items.compactMap { value in
            guard let item = value.record, let id = item["id"]?.text, BookSchema.isIdentifier(id.text), seen.insert(id).inserted else { return nil }
            var resolved = Record()
            resolved.set("id", .text(id))
            for (key, field) in fields.entries { resolved.set(ExactString(key), field.resolved(item[ExactString(key)])) }
            return resolved
        }
    }
}

extension OrderedMap where Value == Parameter {
    /// `resolveParams`: a value for each parameter.
    func resolved(_ saved: Record?) -> Record {
        var values = Record()
        for (key, parameter) in entries { values.set(ExactString(key), parameter.resolved(saved?[ExactString(key)])) }
        return values
    }
}
