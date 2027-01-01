import Foundation
import Synchronization

// The contract of a library that holds pictures of a book (docs/decisions/0011-lightroom-classic.md): a provider answers
// for the state, pixels and changes of its pictures and keeps nothing for the book. What the book stored is handed back
// with each reference. Files (in the book or linked) are not providers here: `BookFileSources` reads them.

struct PictureReference: Hashable, Sendable {
    /// The photo's ID in the book.
    var id: String
    var locator: PictureLocator
    /// The revisions the book holds, so that a provider can skip what has not moved.
    var known: PictureRevisions?
}

/// Why a picture cannot be read now. The names are the ones the book's sources use.
enum PictureUnavailable: String, Sendable {
    case missing, unreadable, denied, offline
    /// A file outside the book that the user has not chosen on this Mac.
    case unapproved
}

struct PictureProblem: Error, Equatable, Sendable {
    var state: PictureUnavailable
    var text: String
    /// A linked text or parameter file is there, or may be, and nobody can say what it holds. Otherwise it is away or not allowed here, and the book has its own copy of it.
    var isUnverified: Bool {
        switch state {
        case .unreadable, .denied: true
        case .missing, .offline, .unapproved: false
        }
    }
}

/// Whether a library can be read at all.
public enum PictureProviderStatus: Equatable, Sendable {
    case ready
    /// Access is the user's to give: `canAsk` while the system still shows its prompt, else in System Settings.
    case needsPermission(canAsk: Bool)
    /// Not reachable now, and may be later.
    case offline(String)
    /// Not on this system or in this build.
    case unsupported(String)
}

typealias PictureObservation = Result<PictureObserved, PictureProblem>
struct PictureObserved: Equatable, Sendable {
    var revisions: PictureRevisions
    var facts: PictureFacts
}

/// How a preview may be made by a library that keeps some of its own, as Lightroom does.
enum PreviewRendering: Sendable {
    /// The one it keeps, made from the picture where it keeps none.
    case fallback
    /// Only the one it keeps: otherwise `deferred`.
    case never
    /// Made from the picture.
    case always
}

/// A picture a provider wrote into the staging folder. The file is the caller's from then on.
struct PictureFile: Equatable, Sendable {
    var file: URL
    /// The revisions before and after: a file made while its picture changed is thrown away.
    var before: PictureRevisions
    var after: PictureRevisions
    /// Kept by the library rather than made now, which is checked a little more.
    var kept = false
    /// The provider checked a kept one's size itself.
    var sized = false
}

enum PictureMade: Equatable, Sendable {
    case file(PictureFile)
    case unavailable(PictureProblem)
    /// None now, maybe later: the older picture stays, and the provider's watch reports when to ask again.
    case deferred
}

enum PictureProviderEvent: Equatable, Sendable {
    case status(PictureProviderStatus)
    /// Pictures whose state or revision may differ now, by their ID in the book.
    case changed(Set<String>)
}

enum PictureRepair: Sendable { case allowAccess, launch }

/// Ends with `cancel()` or when it is dropped.
public final class PictureWatch: Sendable {
    private let end: Mutex<(@Sendable () -> Void)?>
    public init(_ end: @escaping @Sendable () -> Void) { self.end = Mutex(end) }
    public func cancel() { end.withLock { end in defer { end = nil }; return end }?() }
    deinit { cancel() }
}

protocol PictureProvider: AnyObject, Sendable {
    var kind: PictureProviderKind { get }
    var status: PictureProviderStatus { get }

    /// The state of each, in the order given, without reading pixels: cheap enough for a whole book at once.
    func observe(_ pictures: [PictureReference]) async -> [PictureObservation]

    /// Screen previews (1400 px or a little more) written into `staging`, each handed to `deliver` as it is made, some at
    /// once and in any order. The provider goes on only as fast as `deliver` returns. Cancelling the task stops it, and
    /// pictures not made by then are not delivered.
    func previews(of pictures: [PictureReference], rendering: PreviewRendering, staging: URL,
                  deliver: @escaping @Sendable (String, PictureMade) async -> Void) async

    /// Full-resolution originals, likewise: for print and for Copy into Book.
    func originals(of pictures: [PictureReference], staging: URL, deliver: @escaping @Sendable (String, PictureMade) async -> Void) async

    /// Reports, on any thread, status changes and pictures to look at again, also ones that came back.
    func watch(_ pictures: [PictureReference], report: @escaping @Sendable (PictureProviderEvent) -> Void) -> PictureWatch

    func repairs(for state: PictureUnavailable) -> [PictureRepair]
}

/// Runs `body` for every item, at most `atOnce` at a time. A cancelled task starts no more.
func forEachPicture<Item: Sendable>(_ items: [Item], atOnce: Int, _ body: @escaping @Sendable (Item) async -> Void) async {
    await withTaskGroup(of: Void.self) { group in
        var running = 0
        for item in items {
            if running >= atOnce { await group.next(); running -= 1 }
            if Task.isCancelled { break }
            group.addTask { await body(item) }
            running += 1
        }
    }
}

/// Blocking picture work (decoding, encoding), a few at a time and the most urgent first, off Swift's own threads.
final class PictureWorkQueue: Sendable {
    /// 0 what is on screen, 1 what someone waits for, 2 background work.
    typealias Priority = Int
    private struct Job { let id: UInt64; var priority: Priority; let start: @Sendable () -> Void; let cancel: @Sendable () -> Void }
    private struct State {
        var waiting: [Job] = []
        var running = 0
        var ids: UInt64 = 0
    }
    private let state = Mutex(State())
    private let atOnce: Int
    private let queue = DispatchQueue(label: "imageflow.pictures.work", qos: .userInitiated, attributes: .concurrent)

    init(atOnce: Int) { self.atOnce = max(1, atOnce) }

    /// How many jobs wait for their turn.
    var waitingCount: Int { state.withLock { $0.waiting.count } }

    func newID() -> UInt64 { state.withLock { $0.ids += 1; return $0.ids } }

    /// `id` names the job for `raise`. A job whose task is cancelled while it waits is never started.
    func run<T: Sendable>(id: UInt64? = nil, priority: Priority = 1, _ body: @escaping @Sendable () throws -> T) async throws -> T {
        let id = id ?? newID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                let job = Job(id: id, priority: priority, start: { [self] in
                    queue.async {
                        let result = autoreleasepool { Result { try body() } }
                        self.finished()
                        continuation.resume(with: result)
                    }
                }, cancel: { continuation.resume(throwing: CancellationError()) })
                state.withLock { $0.waiting.append(job) }
                // Cancelled before it was queued: the handler has run already and found nothing.
                if Task.isCancelled { cancel(id) }
                startNext()
            }
        } onCancel: { cancel(id) }
    }

    /// A job queued for the background moves up when its picture is shown.
    func raise(_ id: UInt64, to priority: Priority) {
        state.withLock { state in if let at = state.waiting.firstIndex(where: { $0.id == id }), priority < state.waiting[at].priority { state.waiting[at].priority = priority } }
    }

    private func cancel(_ id: UInt64) {
        state.withLock { state in state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0) } }?.cancel()
    }
    private func finished() { state.withLock { $0.running -= 1 }; startNext() }
    private func startNext() {
        while true {
            let job: Job? = state.withLock { state in
                guard state.running < atOnce, let at = state.waiting.indices.min(by: { (state.waiting[$0].priority, state.waiting[$0].id) < (state.waiting[$1].priority, state.waiting[$1].id) }) else { return nil }
                state.running += 1
                return state.waiting.remove(at: at)
            }
            guard let job else { return }
            job.start()
        }
    }
}
