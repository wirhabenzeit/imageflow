/// Who tells a `BookSession` that another program may have changed its folder. Whoever opens a book says so, and there is no default: a session that nobody tells shows an old book, and
/// finds out when it saves.
///
/// What changed is found by reading the folder and comparing, so a report that comes twice, or for nothing, does no harm.
public enum OutsideChanges: Sendable {
    #if os(macOS)
    /// The session watches the folder itself, with FSEvents, and follows it when it is moved. The host may report changes as well: a volume that reports none needs that.
    case watched
    #endif
    /// The session watches nothing. The host calls `BookSession.checkOutside()`: once when it has begun to listen, since the book was read before that, then for each change it hears of (from
    /// file coordination, say), and when the app comes back to the front. The only way where there are no FSEvents, as on iPadOS.
    case reportedByHost
}
