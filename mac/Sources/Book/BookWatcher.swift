#if os(macOS)
import CoreServices
#endif
import Foundation

/// Says that something in a folder may have changed, whoever changed it. What changed is found by reading the folder and
/// comparing (`BookSession.look`), so a missed or doubled event does no harm, and the session's own saves show nothing.
///
/// FSEvents rather than a file presenter on macOS: a presenter hears reliably only of programs that use file coordination, which
/// git, editors, agents and most sync clients do not. On iPadOS, outside changes come through file coordination and sync.
final class BookWatcher: @unchecked Sendable {
    let folder: URL
    private let changed: @Sendable () -> Void
    #if os(macOS)
    private let queue = DispatchQueue(label: "ImageFlow.BookWatcher")
    private var stream: FSEventStreamRef?
    #endif

    init(_ folder: URL, latency: TimeInterval = 0.2, changed: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.changed = changed
        #if os(macOS)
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
        #endif
    }

    deinit {
        #if os(macOS)
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        #endif
    }
}
