extension CommandRun {
    /// `validateValues`: values by the ID of their parameter.
    func check(_ values: JObject, against parameters: OrderedMap<Parameter>) throws {
        for (key, value) in values.entries {
            guard let parameter = parameters[key] else { throw CommandError("PARAMETER_NOT_FOUND", "Unknown parameter " + key + ".") }
            try check(value, against: parameter, key)
        }
    }

    /// `validateValue`: whether a parameter takes a value, which messages call `name`. A file has to be one the book lists.
    func check(_ value: JSON, against parameter: Parameter, _ name: String) throws {
        func reject(_ why: String = "") -> CommandError { CommandError("INVALID_PARAMETER_VALUE", "Parameter " + name + " rejects this value" + why + ".") }
        switch parameter.kind {
        case .list(let fields, _, _):
            let problems = parameter.listProblems(in: value)
            if !problems.isEmpty { throw reject(": it " + problems.prefix(3).joined(separator: "; ")) }
            for item in (value.array?.items ?? []).compactMap(\.object) {
                for (key, field) in fields.entries {
                    if let value = item[key] { try check(value, against: field, name + " item " + (item.string("id") ?? "") + " field " + key) }
                }
            }
        case .file(let accepted):
            if !parameter.accepts(value) { throw reject() }
            guard let id = value.string, !id.isEmpty else { return }
            guard let reference = book.files.value.record?[ExactString(id)] else { throw CommandError("SOURCE_NOT_FOUND", "Unknown file source " + id + ".") }
            // Of a linked file the book has only the name.
            let path = (reference.text?.text ?? SourceLocator.name(reference.record?["linked"]?.record?.object["name"]) ?? "").lowercased()
            if !accepted.contains(where: path.ends) { throw CommandError("INVALID_PARAMETER_VALUE", "File " + id + " has an unsupported extension for " + name + ".") }
        default: if !parameter.accepts(value) { throw reject() }
        }
    }
}
