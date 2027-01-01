import Foundation

/// What a release build does when an app with its bundle ID runs already. The Electron app has the same one, and does not see which books are open here (docs/development/native/book-store.md, State of this Mac),
/// so both must not run at once. macOS prevents that only for one bundle at one place.
public enum OtherInstance: Equatable, Sendable {
    /// None runs: start.
    case none
    /// This very app: show that process instead.
    case same(pid_t)
    /// Another app, at this path if it is known: refuse.
    case other(String?)

    /// `running`: the apps with the bundle ID, by process and bundle; this process may be among them. Another app counts before this one, whichever was first.
    public init(bundle: URL, process: pid_t, running: [(process: pid_t, bundle: URL?)]) {
        func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }
        let others = running.filter { $0.process != process }
        if let other = others.first(where: { $0.bundle.map(path) != path(bundle) }) { self = .other(other.bundle.map(path)) }
        else if let same = others.first { self = .same(same.process) }
        else { self = .none }
    }
}
