import Foundation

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

#if os(macOS)
import CoreServices

/// Says that something in a folder may have changed, whoever changed it. What changed is found by reading the folder and
/// comparing (`BookSession.look`), so a missed or doubled event does no harm, and the session's own saves show nothing.
///
/// FSEvents rather than a file presenter: a presenter hears reliably only of programs that use file coordination, which git, editors, agents and most sync clients do not.
///
/// `@unchecked`: an `FSEventStreamRef` is a bare pointer. It is set here once, and freed when nobody has this any more.
final class BookWatcher: @unchecked Sendable {
    let folder: URL
    private let changed: @Sendable () -> Void
    private let queue = DispatchQueue(label: "ImageFlow.BookWatcher")
    private let stream: FSEventStreamRef?

    init(_ folder: URL, latency: TimeInterval = 0.2, changed: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.changed = changed
        final class Callback { let run: () -> Void; init(_ run: @escaping () -> Void) { self.run = run } }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Callback(changed)).toOpaque(), retain: nil,
                                           release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            Unmanaged<Callback>.fromOpaque(info!).takeUnretainedValue().run()
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
#endif
