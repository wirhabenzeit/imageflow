import Foundation
import ImageFlowLibrary
import ImageFlowSyncSchedule

/// The sync of the template library in the app: `LibrarySync` with the storage of the books, and what the windows show of it. It is made with the first storage: without one the library is not
/// even read when the app starts.
@MainActor
final class TemplateSync {
    private let userData: URL, timing: SyncTiming, templates: () -> AppTemplates
    private var sync: LibrarySync?
    private(set) var status = LibrarySyncStatus()
    private var isChosen = false, isAutomatic = true, isOnline = true
    var onChange: () -> Void = {}

    init(_ userData: URL, _ timing: SyncTiming, _ templates: @escaping () -> AppTemplates) { (self.userData, self.timing, self.templates) = (userData, timing, templates) }

    /// The user has chosen a storage, which `use` then has.
    func chosen() { isChosen = true }
    func use(_ storage: SyncStorage) async {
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
    func set(automatic: Bool) async {
        isAutomatic = automatic
        await tell()
    }
    func networkIs(_ online: Bool) {
        isOnline = online
        Task { await tell() }
    }
    private func tell() async {
        await sync?.syncsAutomatically(isAutomatic)
        await sync?.networkIs(isOnline)
    }

    func woke() { Task { await sync?.woke() } }
    func focused() { Task { await sync?.focused() } }
    func remoteChanged() { Task { await sync?.remoteChanged() } }
    func syncNow() { Task { await sync?.syncNow() } }
    /// `storage`: the one the user saw.
    func answer(_ answer: LibrarySyncNotice.Answer, to question: LibrarySyncQuestion?, _ storage: SyncStorageID?) {
        Task {
            switch answer {
            case .syncHere: if let storage { await sync?.syncHere(storage) }
            case .ok: await sync?.told()
            case .keepMine, .takeOther: if let question { await sync?.answer(question, keepsMine: answer == .keepMine) }
            }
        }
    }
    func shutDown() async { await sync?.shutDown() }

    var names: [String: String] { Dictionary((status.isOn ? templates().templates ?? [] : []).map { ($0.id, $0.label) }) { one, _ in one } }
    var line: (text: String, isProblem: Bool)? { status.line(names: names) }
    var notices: [LibrarySyncNotice] { status.notices(names: names) }

    private func show(_ next: LibrarySyncStatus) {
        let before = status
        status = next
        if before.isSyncing, !next.isSyncing {
            let done = next.last, parts = [("sent", done.sent), ("taken", done.taken), ("removed", done.removed), ("lost", done.lost)].filter { !$0.1.isEmpty }
            if !parts.isEmpty { Logs.sync("templates", parts.map { $0 + " " + $1.joined(separator: ",") }.joined(separator: "; ")) }
        }
        if let problem = next.problem, problem != before.problem { Logs.sync("templates", problem) }
        for one in next.last.questions where !before.last.questions.contains(one) { Logs.sync("templates", "asks which " + one.template + " holds") }
        for one in next.failed where !before.failed.contains(one) { Logs.sync("templates", "not synced " + one.template + ": " + one.message) }
        onChange()
    }
}
