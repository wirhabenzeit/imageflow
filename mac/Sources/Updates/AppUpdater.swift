import Foundation
import ImageFlowUI

/// What installs a release: Sparkle (mac/Sources/App/SparkleUpdater.swift), or a stand-in for tests.
@MainActor public protocol UpdateInstaller: AnyObject {
    /// Downloads this release and nothing else, and returns when it is verified. From then on it takes the app's place as soon as the app has ended.
    func prepare(_ release: UpdateRelease, progress: @escaping @MainActor (Double?) -> Void) async throws
    /// It has the download, and it is not known yet whether it may be installed.
    var isVerifying: Bool { get }
    /// The app ends after this, and is to open again.
    func install() async
}

/// Looks for updates, by itself every four hours or when asked, and has them installed (desktop/updates.ts). Switching off automatic checks does not switch off the command.
@MainActor
public final class AppUpdater {
    public nonisolated static let interval: TimeInterval = 4 * 60 * 60
    public nonisolated static let failure = "Could not check for updates. Check your internet connection and try again."
    public nonisolated static let refusal = "The update could not be verified, so ImageFlow did not install it. If this happens again, download ImageFlow from imageflow.uk."

    public let state: UpdatesState
    private let choose: (UpdateChannel) async throws -> UpdateFeed.Choice
    private let installer: any UpdateInstaller
    private let quit: (@escaping @MainActor () -> Void) -> Void, interval: TimeInterval, note: (String) -> Void
    private var timer: Timer?, checking: Task<Void, Never>?
    private var isEligible = false, isRequested = false, isDisposed = false
    /// The user chose Restart to Update, and the app is on its way out.
    public private(set) var isRestarting = false

    /// `quit`: quits the app, and calls back if it goes on instead. `note`: for the log.
    public init(state: UpdatesState, installer: any UpdateInstaller, interval: TimeInterval = AppUpdater.interval, quit: @escaping (@escaping @MainActor () -> Void) -> Void, note: @escaping (String) -> Void = { _ in },
                choose: @escaping (UpdateChannel) async throws -> UpdateFeed.Choice) {
        (self.state, self.installer, self.interval, self.quit, self.note, self.choose) = (state, installer, interval, quit, note, choose)
        state.phase = .initializing
    }

    /// It is known whether this copy can be updated: `problem` says why not.
    public func settle(_ problem: String?) {
        state.phase = problem.map { .unavailable($0) } ?? .idle
        isEligible = problem == nil
        schedule()
        if isRequested { check() }
        isRequested = false
    }
    public func set(automatic: Bool) {
        guard automatic != state.isAutomatic else { return }
        state.isAutomatic = automatic
        schedule()
    }
    public func set(channel: UpdateChannel) {
        guard channel != state.channel, state.canCheck else { return }
        state.channel = channel
        if state.isAutomatic { check() }
    }
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard state.isAutomatic, isEligible, !isDisposed else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        timer?.tolerance = interval / 10
    }

    public func check() {
        guard !isDisposed else { return }
        guard state.phase != .initializing else { return isRequested = true }
        guard state.canCheck else { return }
        state.phase = .checking
        let channel = state.channel
        checking = Task {
            do {
                switch try await choose(channel) {
                case .current: state.phase = .current(later: nil)
                case .needsSystem(let version, let minimum): state.phase = .current(later: "ImageFlow \(version) needs macOS \(minimum). You have the last version for this Mac.")
                case .update(let release):
                    guard !isDisposed else { return state.phase = .idle }
                    state.phase = .downloading(nil)
                    try await installer.prepare(release) { [state] in if case .downloading = state.phase { state.phase = .downloading($0) } }
                    (state.isDismissed, state.phase) = (false, .ready(version: release.version))
                }
            } catch {
                note("the update check failed: \(error.localizedDescription)")
                let isRefused = if case UpdateError.refused = error { true } else { false }
                state.phase = .failed(isRefused ? Self.refusal : Self.failure)
            }
        }
    }

    public func restart() {
        guard state.isReady else { return }
        isRestarting = true
        // The ordinary way out, with its questions, comes first. AppKit may refuse it without asking anybody, while a sheet is open.
        quit { [weak self] in self?.cancelRestart() }
    }
    /// The installer does not have it any more.
    public func lost() { if state.isReady { state.phase = .failed(Self.failure) } }
    public func cancelRestart() { isRestarting = false }

    /// Before the app ends, when its books are closed: an update that is being verified is waited for, as it would be installed whatever comes of that, and one that the user
    /// asked for is started. A download that is under way ends with the app.
    public func finishQuit() async {
        dispose()
        if installer.isVerifying { await checking?.value }
        guard isRestarting, state.isReady else { return }
        await installer.install()
    }
    /// Whether quitting has to go by `finishQuit`.
    public var holdsQuit: Bool { isRestarting || installer.isVerifying }
    private func dispose() {
        isDisposed = true
        timer?.invalidate()
        timer = nil
    }
}
