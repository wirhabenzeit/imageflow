import AppKit
import ImageFlowBookCore
import ImageFlowSyncSetup
import ImageFlowUI
import ImageFlowUpdates

/// Updates of the app: what the user chose (`NativeSettings`), whether this copy can be updated, and what does it.
@MainActor
final class AppUpdates {
    let state = UpdatesState()
    private let settings: NativeSettings
    private var updater: AppUpdater?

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
            let (problem, team) = await Task.detached { (UpdateLocation.problem(of: bundle, downloads: downloads), UpdateLocation.team()) }.value
            // Only an app of a check goes without.
            guard team != nil || !CheckMode.isRelease else { return state.phase = .unavailable(problem ?? UpdateLocation.unsigned) }
            begin(base, team, problem)
        }
    }
    private func begin(_ base: URL, _ team: String?, _ problem: String?) {
        let reader = FeedReader(base: base, installed: SettingsWindow.version)
        let sparkle = SparkleUpdater(base: base, team: team)
        let updater = AppUpdater(state: state, installer: sparkle, quit: DocumentAppDelegate.requestQuit(refused:), note: { Logs.app($0) }) { try await reader.choose($0) }
        self.updater = updater
        sparkle.onLost = { updater.lost() }
        state.onCommand = { command in switch command { case .check: updater.check(); case .restart: updater.restart() } }
        state.onSetAutomatic = { [weak self] isOn in self?.keep { try $0.set(automaticUpdates: isOn) } then: { updater.set(automatic: isOn) } }
        state.onSetChannel = { [weak self] channel in self?.keep { try $0.set(updateChannel: channel) } then: { updater.set(channel: channel) } }
        updater.settle(problem)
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
