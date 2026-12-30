import Foundation

/// Where the sources are that were located, or renamed in the book's folder, while the book is open: by `kind:id`, the path that the book lists. Such a change is no step of Undo, and it
/// takes the file away from its old place, which the steps from before still name. So a step says what is listed, and this says where.
struct SourcePlaces: Sendable {
    private(set) var all: [String: String] = [:]

    /// The paths a book lists. That of a photo of a library is empty, and that of a linked source its name after a slash: with it `relocate_sources` gives the entry that name again.
    /// Where the file is, the book does not say, and no step of Undo changes.
    static func listed(_ documents: [String: Data]) -> [String: String] {
        let project = documents[BookPath.project].flatMap(JSONObject.init), photos = documents[BookPath.photos].flatMap(JSONObject.init)
        var paths: [String: String] = [:]
        for (kind, list) in [("text", project?.object("texts")), ("file", project?.object("files")), ("photo", photos)] {
            for member in list?.members ?? [] { 
                let entry = list?.object(member.key)
                paths[kind + ":" + member.key] = list?.string(member.key) ?? entry?.string("path") ?? entry?.object("linked")?.string("name").map { "/" + $0 } ?? ""
            }
        }
        return paths
    }

    /// What a book of format 8 calls the files of its linked sources, by their keys in `SourceLocations`.
    static func linkedNames(_ documents: [String: Data]) -> [String: String] {
        let project = documents[BookPath.project].flatMap(JSONObject.init), photos = documents[BookPath.photos].flatMap(JSONObject.init)
        var names: [String: String] = [:]
        for (kind, list) in [("markdown", project?.object("texts")), ("file", project?.object("files")), ("photo", photos)] {
            for member in list?.members ?? [] { names[kind + ":" + member.key] = list?.object(member.key)?.object("linked")?.string("name") }
        }
        return names
    }

    /// After a change of where sources are.
    mutating func moved(from old: [String: Data], to new: [String: Data]) {
        let before = Self.listed(old)
        for (source, path) in Self.listed(new) where before[source].map({ $0 != path }) == true { all[source] = path }
    }
    /// Whether `relocate_sources` can say it.
    private static func isPlace(_ path: String, _ source: String) -> Bool {
        path.hasPrefix("/") || source.hasPrefix("text:") && path.hasPrefix("texts/") || source.hasPrefix("file:") && path.hasPrefix("files/")
            || source.hasPrefix("photo:") && path.hasPrefix("photos/")
    }
    /// The book is another one now, by a step or by another program: what it lists is where it says. What it does not list is where it was last.
    mutating func follow(_ documents: [String: Data]) {
        guard !all.isEmpty else { return }
        for (source, path) in Self.listed(documents) where all[source] != nil { all[source] = Self.isPlace(path, source) ? path : nil }
    }

    /// The sources that `target` would look for where they are no more, and where they are. `left`: the other side of the step that leads to `target`. If the source is in
    /// another place there, it was this step that moved it, as taking the version on disk does; it goes back if its file `isThere`.
    func moves(in target: [String: Data], from left: [String: Data]?, isThere: (String) -> Bool) -> [String: String] {
        guard !all.isEmpty else { return [:] }
        let wanted = Self.listed(target), start = left.map(Self.listed) ?? [:]
        return all.filter { source, path in
            guard let place = wanted[source], place != path else { return false }
            return start[source] != path || !isThere(place)
        }
    }
}
