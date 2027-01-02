import Foundation
import ImageFlowSettings
import ImageFlowUI

/// What looks for updates, by a schedule of its own and when asked, and installs them: Sparkle (mac/Sources/App/SparkleUpdater.swift), or a stand-in for tests. It tells the `AppUpdater`
/// how each look goes, by `began` to `ended`.
@MainActor public protocol UpdateEngine: AnyObject {
    /// Nothing is looked for before this.
    func start(automatic: Bool) throws
    func set(automatic: Bool)
    /// Looks now. If a look is under way already, that one gives the answer.
    func look() async throws
    /// It has a download, and it is not known yet whether it may be installed.
    var isVerifying: Bool { get }
    /// Returns when that is known, and a refused one is called off.
    func verified() async
    /// The app ends after this, and is to open again.
    func install() async
}

/// Says what the user sees of updates (`UpdatesState`), and when the app may look for one and take it. Switching off automatic checks does not switch off the command.
///
/// **The import comes first.** This version takes over what the Electron app left (mac/Sources/LegacyImport), and a later one no longer will. So nothing is looked for while that runs. If
/// some of it failed, only a release that still takes it over is offered: that is how a repair or a security fix gets there. Books that wait for a disk that is away hold nothing back.
@MainActor
public final class AppUpdater {
    public nonisolated static let failure = "Could not check for updates. Check your internet connection and try again."
    public nonisolated static let refusal = "The update could not be verified, so ImageFlow did not install it. If this happens again, download ImageFlow from imageflow.uk."
    public nonisolated static let importing = "ImageFlow is still taking over your settings and books from the version before it. It looks for updates when that is done."
    public nonisolated static func unfinishedImport(_ version: String) -> String {
        "ImageFlow \(version) is available, but it no longer takes over what the version before this one left on this Mac, and some of that failed. Quit ImageFlow and open it again to repeat it. The update is offered when it has worked. If it fails each time, download ImageFlow \(version) from imageflow.uk: what was left stays on this Mac."
    }
    public nonisolated static func needsSystem(_ version: String, _ minimum: String) -> String { "ImageFlow \(version) needs macOS \(minimum). You have the last version for this Mac." }

    public let state: UpdatesState
    private let engine: any UpdateEngine
    private let quit: (@escaping @MainActor () -> Void) -> Void, note: (String) -> Void
    /// nil until it is known: whether this copy can be updated, and whether the import has left nothing that failed.
    private var isEligible: Bool?, isImported: Bool?
    private var isStarted = false, isRequested = false, isDisposed = false
    /// The user chose Restart to Update, and the app is on its way out.
    public private(set) var isRestarting = false

    /// `quit`: quits the app, and calls back if it goes on instead. `note`: for the log.
    public init(state: UpdatesState, engine: any UpdateEngine, quit: @escaping (@escaping @MainActor () -> Void) -> Void, note: @escaping (String) -> Void = { _ in }) {
        (self.state, self.engine, self.quit, self.note) = (state, engine, quit, note)
        state.phase = .initializing
    }

    // MARK: Before the first look

    /// It is known whether this copy can be updated: `problem` says why not.
    public func settle(_ problem: String?) {
        isEligible = problem == nil
        if let problem { state.phase = .unavailable(problem) } else { begin() }
    }
    /// The import has ended. `isComplete`: nothing of it failed.
    public func importEnded(isComplete: Bool) {
        isImported = isComplete
        begin()
    }
    private func begin() {
        guard isEligible == true, !isStarted, !isDisposed else { return }
        guard isImported != nil else { return state.phase = .held(Self.importing) }
        do { try engine.start(automatic: state.isAutomatic) } catch {
            note("updates cannot start: \(error.localizedDescription)")
            return state.phase = .unavailable(Self.failure)
        }
        (isStarted, state.phase) = (true, .idle)
        if isRequested { check() }
        isRequested = false
    }

    // MARK: What the user does

    public func set(automatic: Bool) {
        guard automatic != state.isAutomatic else { return }
        state.isAutomatic = automatic
        if isStarted { engine.set(automatic: automatic) }
    }
    public func set(channel: UpdateChannel) {
        guard channel != state.channel, state.canCheck else { return }
        state.channel = channel
        if state.isAutomatic { check() }
    }
    public func check() {
        guard !isDisposed else { return }
        guard isStarted else { return isRequested = true }
        guard state.canCheck else { return }
        state.phase = .checking
        Task { do { try await engine.look() } catch { ended(error) } }
    }
    public func restart() {
        guard state.isReady else { return }
        isRestarting = true
        // The ordinary way out, with its questions, comes first. AppKit may refuse it without asking anybody, while a sheet is open.
        quit { [weak self] in self?.cancelRestart() }
    }
    public func cancelRestart() { isRestarting = false }

    // MARK: What the engine says

    /// A look begins, also by the engine's own schedule. An error if there is to be none.
    public func began() throws {
        guard !isDisposed, isStarted, !state.isReady else { throw UpdateError.feed("No update is looked for now.") }
        state.phase = .checking
    }
    /// Before anything of a release is downloaded. `carriesImport`: it still takes over what the Electron app left.
    public func mayTake(_ version: String, carriesImport: Bool) throws {
        guard !isDisposed else { throw UpdateError.feed("The app ends.") }
        guard isImported == true || carriesImport else { throw UpdateError.withheld(Self.unfinishedImport(version)) }
    }
    /// How much of it there is; nil while that is not known, and while it is verified.
    public func downloading(_ done: Double?) { if !state.isReady { state.phase = .downloading(done) } }
    /// It takes the app's place as soon as the app has ended.
    public func ready(_ version: String) { (state.isDismissed, state.phase) = (false, .ready(version: version)) }
    /// The look is over without an update, or what was ready is gone. nil: there is none.
    public func ended(_ problem: (any Error)?) {
        guard let problem else { return state.phase = state.isReady ? .failed(Self.failure) : .current(later: nil) }
        if case UpdateError.withheld(let why) = problem { return state.phase = .current(later: why) }
        note("the update check failed: \(problem.localizedDescription)")
        let isRefused = if case UpdateError.refused = problem { true } else { false }
        state.phase = .failed(isRefused ? Self.refusal : Self.failure)
    }

    // MARK: Quitting

    /// Before the app ends, when its books are closed: an update that is being verified is waited for, as it would be installed whatever comes of that, and one that the user
    /// asked for is started. A download that is under way ends with the app.
    public func finishQuit() async {
        isDisposed = true
        if engine.isVerifying { await engine.verified() }
        guard isRestarting, state.isReady else { return }
        await engine.install()
    }
    /// Whether quitting has to go by `finishQuit`.
    public var holdsQuit: Bool { isRestarting || engine.isVerifying }
}
