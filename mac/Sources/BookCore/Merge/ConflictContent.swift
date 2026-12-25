import Foundation

extension MergeConflict {
    /// The same with `content` and `givesUpFile`, from the two versions that the conflict is between, and what they began with.
    ///
    /// Rather too much goes into it than too little: whoever has chosen is then only asked once more.
    public func between(_ local: BookVersion, _ remote: BookVersion, since base: BookVersion) -> MergeConflict {
        let sides = [local, remote]
        var place = path, found = sides.map { $0.value(at: place) }
        // The last names in a path may say what about the record it is, and are no key of it.
        while place.count > 1, found.allSatisfy({ $0 == nil }) {
            place.removeLast()
            found = sides.map { $0.value(at: place) }
        }
        if kind == .spreadOrder { found = found.map { $0.map { .list(($0.array?.items ?? []).compactMap { $0.object?["id"] }) } } }
        // Texts and files are named by their IDs or paths, which stay the same while what is in them does not.
        let files = filesNamed(in: found, sides)
        // A photo, text or file that goes is taken out of all places that use it, wherever they are.
        if ["photos", "texts", "files"].contains(path[0]), path.last == "referenced" || found.contains(where: { $0 == nil }) { found += sides.map { .object($0.project) } }
        found += files.map { path in .list([.string(path)] + sides.map { $0.content[path] ?? .null }) }
        var named = self
        // The other side has deleted it, or has another in its place.
        let isReference = kind == .textRef || kind == .fileRef
        named.givesUpFile = files.contains { local.content.has($0) && !remote.content.has($0) && (isReference || base.content.has($0)) }
        // What has no canonical form is never the same as anything.
        named.content = (try? CanonicalJSON.bytes(.list(found.map { .list($0.map { [$0] } ?? []) }))).map(ContentDigest.of) ?? UUID().uuidString
        return named
    }
}

/// The paths of the texts and files that these values name, by ID in a box or a parameter, or as the source of one.
private func filesNamed(in values: [JSON?], _ versions: [BookVersion]) -> [String] {
    var paths: [ExactString: Bool] = [:]
    func look(_ value: JSON) {
        if let name = value.string {
            for version in versions {
                if version.content.has(name) { paths[ExactString(name)] = true }
                for section in ["texts", "files"] {
                    guard let source = version.project.object(section)?[name], let path = source.string ?? source.object?.string("path") else { continue }
                    paths[ExactString(path)] = true
                }
            }
        }
        value.object?.allValues.forEach(look)
        value.array?.items.forEach(look)
    }
    for case let value? in values { look(value) }
    return paths.keys.map(\.text).sorted(by: precedes)
}

private extension BookVersion {
    /// What is at the path of a conflict; items of a list go by their `id`.
    func value(at path: [String]) -> JSON? {
        var value: JSON, rest = path[...]
        switch path[0] {
        case "content": (value, rest) = (.object(content), path.dropFirst())
        case "photos": (value, rest) = (.object(photos), path.dropFirst())
        default: value = .object(project)
        }
        for key in rest {
            guard let next = value.object?[key] ?? value.array?.items.first(where: { $0.object?.string("id").map { sameBytes($0, key) } ?? false }) else { return nil }
            value = next
        }
        return value
    }
}
