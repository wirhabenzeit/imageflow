import Foundation

/// The system's list of recent documents, for the Dock's menu. It is made from `RecentBooks` and never read: what the user removes, clears or locates there is so here, too. A start of the
/// app makes it anew, so one that was cut off in between leaves nothing behind.
public enum SystemRecents {
    /// What is to be done to it. The system can only take a document to its top, or forget all.
    public enum Step: Equatable, Sendable { case nothing, top(URL), anew([URL]) }

    /// `mirrored`: what it was last made to be, the latest first; nil before that. `books`: those of `RecentBooks`, and `places` where each of them is: one that is nowhere, as its disk is away,
    /// is only in the app's own list. `most`: as many as the user wants in such lists.
    public static func step(from mirrored: [URL]?, to books: [RecentBook], at places: [String: URL], most: Int) -> Step {
        let wanted = list(books, at: places, most: most)
        guard let mirrored else { return .anew(wanted) }
        if wanted == mirrored { return .nothing }
        guard let top = wanted.first, wanted == Array(([top] + mirrored.filter { $0 != top }).prefix(most)) else { return .anew(wanted) }
        return .top(top)
    }
    public static func list(_ books: [RecentBook], at places: [String: URL], most: Int) -> [URL] { Array(books.compactMap { places[$0.id] }.prefix(most)) }
}
