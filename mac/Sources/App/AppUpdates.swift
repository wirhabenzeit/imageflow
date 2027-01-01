import AppKit
import ImageFlowBookCore
import ImageFlowConcurrency
import ImageFlowSyncSetup
import ImageFlowUI
import ImageFlowUpdates

/// Updates of the app: what the user chose (`NativeSettings`), whether this copy can be updated, and what does it.
@MainActor
final class AppUpdates {
    let state = UpdatesState()
    private let settings: NativeSettings
    private var updater: AppUpdater?
    /// nil while the import of what the app before this one left goes on.
    private var isImported: Bool?

    #if IMAGEFLOW_RELEASE
    /// There is no other for a release, whatever it is started with. A development build has none.
    private static let feed: URL? = URL(string: "https://imageflow.uk/updates/native")
    #else
    private static let feed: URL? = UpdateFixture.current?.base
    #endif

    init(_ settings: NativeSettings) {
        self.settings = settings
        (state.isAutomatic, state.channel) = (settings.automaticUpdates, settings.updateChannel ?? UpdateChannel(ofVersion: SettingsWindow.version) ?? .stable)
    }

    /// Looks whether this copy can be updated, and then for updates.
    func start() {
        #if !IMAGEFLOW_RELEASE
        UpdateFixture.current?.report(state)
        #endif
        // Also a release build that a check started asks for nothing.
        guard let base = Self.feed, !CheckMode.isRelease || !CheckMode.isAsked else { return state.phase = .unavailable(UpdateLocation.development) }
        Task {
            let bundle = Bundle.main.bundleURL, downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            let (problem, team) = await offMain { (UpdateLocation.problem(of: bundle, downloads: downloads), UpdateLocation.team()) }
            // Only an app of a check goes without.
            guard team != nil || !CheckMode.isRelease else { return state.phase = .unavailable(problem ?? UpdateLocation.unsigned) }
            begin(base, team, problem)
        }
    }
    private func begin(_ base: URL, _ team: String?, _ problem: String?) {
        let sparkle = SparkleUpdater(base: base, team: team)
        let updater = AppUpdater(state: state, engine: sparkle, quit: DocumentAppDelegate.requestQuit(refused:), note: { Logs.app($0) })
        self.updater = updater
        sparkle.owner = updater
        state.onCommand = { command in switch command { case .check: updater.check(); case .restart: updater.restart() } }
        state.onSetAutomatic = { [weak self] isOn in self?.keep { try $0.set(automaticUpdates: isOn) } then: { updater.set(automatic: isOn) } }
        state.onSetChannel = { [weak self] channel in self?.keep { try $0.set(updateChannel: channel) } then: { updater.set(channel: channel) } }
        if let isImported { updater.importEnded(isComplete: isImported) }
        updater.settle(problem)
    }
    /// How long the import of the books may hold the look for updates back. It reads a file of each book that is within reach, and a server that does not answer can keep it
    /// for as long as it likes.
    static let importLimit: Duration = .seconds(600)

    /// `failed`: what is still to be taken over although it did not wait for a book (`LegacyImport.leftOver`). `retried`: what of that the next start tries again; only that
    /// holds a release without the import back.
    func importEnded(_ failed: [String], retried: [String]) {
        if !failed.isEmpty { Logs.app("Not taken over from the other app, whose data is on this Mac: " + failed.joined(separator: ", ")) }
        isImported = retried.isEmpty
        updater?.importEnded(isComplete: retried.isEmpty)
    }
    /// The import of the books has begun. If it has not ended within the limit it counts as failed until it does: updates are looked for, and a release that still has the import
    /// is taken.
    func awaitImport(for limit: Duration = AppUpdates.importLimit) {
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard let self, self.isImported == nil else { return }
            Logs.app("The import from the other app has not ended after \(limit). Updates are looked for without it.")
            self.isImported = false
            self.updater?.importEnded(isComplete: false)
        }
    }
    private func keep(_ change: (NativeSettings) throws -> Void, then: () -> Void) {
        do { try change(settings) } catch { return Logs.failed("ImageFlow could not keep the choice about updates", error) }
        then()
    }

    func check() { if state.canCheck { state.onCommand?(.check) } }

    // MARK: Quitting

    /// Whether quitting waits for `finishQuit`.
    var holdsQuit: Bool { updater?.holdsQuit ?? false }
    /// The books are closed, and the app ends after this.
    func finishQuit() async { await updater?.finishQuit() }
    func quitWasCancelled() { updater?.cancelRestart() }
}
