#if os(macOS)
import CoreServices
#endif
import Foundation
import Synchronization

/// Says that something in some folders may have changed, whoever changed it, with FSEvents: not what, which is found by looking there. So an event that comes twice, or for nothing, does no harm.
///
/// FSEvents rather than a file presenter: a presenter hears reliably only of programs that use file coordination, which git, editors, agents and most sync clients do not. There are none on an iPad.
public enum FolderChanges {
    private final class Callback {
        let change: AsyncStream<Void>.Continuation
        init(_ change: AsyncStream<Void>.Continuation) { self.change = change }
    }

    /// Listens from the call on, until whoever goes through it is cancelled or the stream is let go of. What changes within `latency` seconds is told once, and so is all that comes while nobody asks.
    /// It ends at once where nothing can be heard.
    public static func stream(in folders: some Collection<String>, latency: TimeInterval = 0.2) -> AsyncStream<Void> {
        let (changes, change) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        #if os(macOS)
        guard !folders.isEmpty else {
            change.finish()
            return changes
        }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Callback(change)).toOpaque(), retain: nil,
                                           release: { Unmanaged<Callback>.fromOpaque($0!).release() }, copyDescription: nil)
        // Folders, and not files: they survive that a file is replaced. Also when a folder itself is moved or goes.
        let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let events = FSEventStreamCreate(nil, { _, info, _, _, _, _ in Unmanaged<Callback>.fromOpaque(info!).takeUnretainedValue().change.yield() }, &context,
                                                                 folders.sorted() as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) else {
            change.finish()
            return changes
        }
        FSEventStreamSetDispatchQueue(events, DispatchQueue(label: "ImageFlow.FolderChanges"))
        FSEventStreamStart(events)
        // The stream is a bare pointer, which nobody else has.
        let running = Mutex(events)
        change.onTermination = { _ in
            running.withLock { events in
                FSEventStreamStop(events)
                FSEventStreamInvalidate(events)
                FSEventStreamRelease(events)
            }
        }
        #else
        change.finish()
        #endif
        return changes
    }

    /// Whether the system tells of every change there: not of one that another computer makes on a server. Blocks.
    public static func tells(of folder: String) -> Bool {
        #if os(macOS)
        var info = statfs()
        return statfs(folder, &info) == 0 && info.f_flags & UInt32(MNT_LOCAL) != 0
        #else
        return false
        #endif
    }
}
