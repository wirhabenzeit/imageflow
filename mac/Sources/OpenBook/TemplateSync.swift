import Foundation
import ImageFlowLibrary
import ImageFlowSyncSchedule
import Observation

/// The app's templates as the sync of the library needs them: the library itself, and what it has read of its templates. `AppTemplates` is this, in the app.
@MainActor
public protocol TemplateLibrarySource: AnyObject {
    /// The library, whose records the sync passes on to.
    var library: TemplateLibrary { get }
    /// nil until they have been read for the first time.
    var templates: [LibraryTemplate]? { get }
}

/// The sync of the template library in the app: `LibrarySync` with the storage of the books, and what the windows show of it. It is made with the first storage: without one the library is not
/// even read when the app starts.
@MainActor @Observable
public final class TemplateSync {
    private let userData: URL, timing: SyncTiming, templates: () -> any TemplateLibrarySource
    private var sync: LibrarySync?
    public private(set) var status = LibrarySyncStatus()
    @ObservationIgnored private var isChosen = false
    @ObservationIgnored private var isAutomatic = true
    @ObservationIgnored private var isOnline = true
    @ObservationIgnored public var onChange: () -> Void = {}
    /// Says what the templates' sync did, in the app's log of syncs; the app sets it (`Logs.sync`).
    @ObservationIgnored public var onNote: ((String) -> Void)?

    public init(_ userData: URL, _ timing: SyncTiming, _ templates: @escaping () -> any TemplateLibrarySource) { (self.userData, self.timing, self.templates) = (userData, timing, templates) }

    /// The user has chosen a storage, which `use` then has.
    public func chosen() { isChosen = true }
    public func use(_ storage: SyncStorage) async {
        if sync == nil, storage.id != nil {
            // Every change is seen, in the order they came.
            let made = LibrarySync(templates().library, record: userData.appendingPathComponent("template-library-sync.json"), timing: timing) { status in
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.show(status) } }
            }
            sync = made
            await templates().library.onChange { Task { await made.saved() } }
        }
        guard let sync else { return }
        if isChosen, storage.id != nil {
            isChosen = false
            await sync.chosen()
        }
        await tell()
        await sync.use(storage)
    }
    public func set(automatic: Bool) async {
        isAutomatic = automatic
        await tell()
    }
    public func networkIs(_ online: Bool) {
        isOnline = online
        Task { await tell() }
    }
    private func tell() async {
        await sync?.syncsAutomatically(isAutomatic)
        await sync?.networkIs(isOnline)
    }

    public func woke() { Task { await sync?.woke() } }
    public func focused() { Task { await sync?.focused() } }
    public func remoteChanged() { Task { await sync?.remoteChanged() } }
    public func syncNow() { Task { await sync?.syncNow() } }
    /// `storage`: the one the user saw.
    public func answer(_ answer: LibrarySyncNotice.Answer, to question: LibrarySyncQuestion?, _ storage: SyncStorageID?) {
        Task {
            switch answer {
            case .syncHere: if let storage { await sync?.syncHere(storage) }
            case .ok: await sync?.told()
            case .keepMine, .takeOther: if let question { await sync?.answer(question, keepsMine: answer == .keepMine) }
            }
        }
    }
    public func shutDown() async { await sync?.shutDown() }

    public var names: [String: String] { Dictionary((status.isOn ? templates().templates ?? [] : []).map { ($0.id, $0.label) }) { one, _ in one } }
    public var line: (text: String, isProblem: Bool)? { status.line(names: names) }
    public var notices: [LibrarySyncNotice] { status.notices(names: names) }

    private func show(_ next: LibrarySyncStatus) {
        let before = status
        status = next
        if before.isSyncing, !next.isSyncing {
            let done = next.last, parts = [("sent", done.sent), ("taken", done.taken), ("removed", done.removed), ("lost", done.lost)].filter { !$0.1.isEmpty }
            if !parts.isEmpty { onNote?(parts.map { $0 + " " + $1.joined(separator: ",") }.joined(separator: "; ")) }
        }
        if let problem = next.problem, problem != before.problem { onNote?(problem) }
        for one in next.last.questions where !before.last.questions.contains(one) { onNote?("asks which " + one.template + " holds") }
        for one in next.failed where !before.failed.contains(one) { onNote?("not synced " + one.template + ": " + one.message) }
        onChange()
    }
}
