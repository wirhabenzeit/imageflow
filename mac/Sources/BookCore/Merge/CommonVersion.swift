/// What several versions agree on, for a merge that has all of them as the past of both sides.
///
/// It is no book, and is only good as the `base` of `mergeBooks`. Where the versions differ it holds something that equals nothing a book can have. So neither side of
/// the merge looks unchanged there, not even one that has removed the value: what they have now is the same, or a conflict. The one thing that is not in dispute
/// is the order of a list, for which there is no such value: it is the first version's.
public func agreement(of versions: [BookVersion]) -> BookVersion? {
    guard let first = versions.first else { return nil }
    return versions.dropFirst().reduce(first) { a, b in
        BookVersion(project: agreed(a.project, b.project), photos: agreed(a.photos, b.photos), content: agreed(a.content, b.content))
    }
}

/// A key and a text that no book has.
private let mark = "\u{0}disputed"
/// Whether a digest of such a version stands for contents, or for a dispute about them.
public func isDisputed(_ digest: String) -> Bool { sameBytes(digest, mark) }
/// Whether any part of a value of such a version is in dispute: then it is nothing to put into a book.
func hasDispute(_ value: JSON) -> Bool {
    if let object = value.object { return object.has(mark) || object.allValues.contains(where: hasDispute) }
    return value.array?.items.contains(where: hasDispute) ?? value.string.map(isDisputed) ?? false
}

private func agreed(_ a: JSON?, _ b: JSON?) -> JSON? {
    if same(a, b) { return a }
    if let a = a?.object, let b = b?.object { return .object(agreed(a, b)) }
    if let ours = idItems(a), let theirs = idItems(b) {
        var others = OrderedMap<JObject>()
        for (id, item) in theirs { others[id] = item }
        let known = Set(ours.map { ExactString($0.id) })
        return .list(ours.map { id, item in others[id].map { .object(agreed(item, $0)) } ?? disputed(.object(item)) }
                     + theirs.filter { !known.contains(ExactString($0.id)) }.map { disputed(.object($0.item)) })
    }
    // One of them has it, or both have different ones.
    return a == nil || b == nil ? (a ?? b).map(disputed) : .string(mark)
}
private func agreed(_ a: JObject, _ b: JObject) -> JObject {
    let result = JObject()
    for key in unionKeys(a, b) { result[key] = agreed(a[key], b[key]) }
    return result
}
/// A value that is in question with all that is in it. Records and lists stay what they are, for the merge to go into; an item keeps its ID.
private func disputed(_ value: JSON) -> JSON {
    if let items = idItems(value), !items.isEmpty { return .list(items.map { disputed(.object($0.item)) }) }
    guard let object = value.object else { return .string(mark) }
    let result = JObject([(mark, .string(mark))])
    for (key, value) in object.entries { result[key] = sameBytes(key, "id") ? value : disputed(value) }
    return .object(result)
}
