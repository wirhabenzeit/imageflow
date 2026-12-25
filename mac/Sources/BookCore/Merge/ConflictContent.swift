import Foundation

extension MergeConflict {
    /// The same with `content`, from the two versions that the conflict is between.
    ///
    /// Rather too much goes into it than too little: whoever has chosen is then only asked once more.
    public func between(_ local: BookVersion, _ remote: BookVersion) -> MergeConflict {
        let sides = [local, remote]
        var place = path, found = sides.map { $0.value(at: place) }
        // The last names in a path may say what about the record it is, and are no key of it.
        while place.count > 1, found.allSatisfy({ $0 == nil }) {
            place.removeLast()
            found = sides.map { $0.value(at: place) }
        }
        if kind == .spreadOrder { found = found.map { $0.map { .list(($0.array?.items ?? []).compactMap { $0.object?["id"] }) } } }
        // A photo, text or file that goes is taken out of all places that use it, wherever they are.
        if ["photos", "texts", "files"].contains(path[0]), path.last == "referenced" || found.contains(where: { $0 == nil }) { found += sides.map { .object($0.project) } }
        var named = self
        // What has no canonical form is never the same as anything.
        named.content = (try? CanonicalJSON.bytes(.list(found.map { .list($0.map { [$0] } ?? []) }))).map(ContentDigest.of) ?? UUID().uuidString
        return named
    }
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
